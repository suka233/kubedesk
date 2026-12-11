#!/bin/sh
# Prepare beside the installed bundle, then replace it after the desktop exits.
set -eu
umask 077

prepare() (
  artifact=$1 app=$2 identifier=$3 version=$4
  work=$(mktemp -d "$(dirname "$app")/.app-update.XXXXXXXX")
  mount=$work/mount
  mounted=0
  ready=0
  cleanup() {
    if [ "$mounted" = 1 ]; then /usr/bin/hdiutil detach "$mount" -quiet || true; fi
    if [ "$ready" = 0 ]; then rm -rf "$work"; fi
  }
  trap cleanup EXIT
  trap 'exit 1' INT TERM
  cp "$app/Contents/Helpers/update-bundle" "$work/update-bundle"
  case "$artifact" in
    *.zip)
      /usr/bin/ditto -x -k "$artifact" "$work/extracted"
      set -- "$work/extracted/"*.app
      ;;
    *.dmg)
      mkdir "$mount"
      /usr/bin/hdiutil attach "$artifact" -readonly -nobrowse -mountpoint "$mount" -quiet
      mounted=1
      set -- "$mount/"*.app
      ;;
    *) echo 'Expected a ZIP or disk image' >&2; exit 1;;
  esac
  [ "$#" = 1 ] && [ -d "$1/Contents" ] || { echo 'Expected one app bundle' >&2; exit 1; }
  /usr/bin/ditto "$1" "$work/next.app"
  plist="$work/next.app/Contents/Info.plist"
  [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" = "$identifier" ] ||
    { echo 'The update has a different bundle identifier' >&2; exit 1; }
  [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" = "$version" ] ||
    { echo 'The update version does not match the signed channel' >&2; exit 1; }
  "$work/update-bundle" verify "$app" "$work/next.app"
  if [ "$mounted" = 0 ]; then rm -rf "$work/extracted"; fi
  ready=1
  printf '%s\n' "$work"
)

apply() {
  artifact=$1 app=$2 work=$3 parent=$4 mode=$5 data=$6 version=$7
  marker="$work/ready"
  result="$(dirname "$(dirname "$artifact")")/install-outcome.json"
  next="$work/next.app"
  swapped=0
  succeeded=false
  child=''
  error='Application did not exit'
  restart_agent() {
    [ "$(/usr/bin/plutil -extract enabled raw "$data/agent/agent.json" 2>/dev/null || true)" = true ] || return 0
    name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$app/Contents/Info.plist")
    /usr/bin/open -g -a "$app/Contents/Library/LoginItems/$name Agent.app" --args --service --data-dir "$data"
  }
  launch() {
    executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist")
    ready_path=$1
    set --
    if [ "$mode" = tray ]; then set -- "$@" --update-start-in-tray; fi
    if [ -n "$ready_path" ]; then
      KD_UPDATE_READY_FILE="$ready_path" KD_UPDATE_LAUNCH_MODE="$mode" "$app/Contents/MacOS/$executable" "$@" &
    else
      KD_UPDATE_LAUNCH_MODE="$mode" "$app/Contents/MacOS/$executable" "$@" &
    fi
    child=$!
  }
  finish() {
    if [ "$succeeded" = false ]; then
      echo "$error" >&2
      if [ -n "$child" ] && kill -0 "$child" 2>/dev/null; then
        kill -KILL "$child" 2>/dev/null || true
        wait "$child" 2>/dev/null || true
      fi
      if [ "$swapped" = 1 ]; then
        if "$work/update-bundle" swap "$app" "$next"; then
          swapped=0
        else
          error='Could not restore the previous app. See the installation log.'
        fi
      fi
    fi
    printf '{"succeeded":%s,"cancelled":false,"error":"%s","exit_code":null,"version":"%s"}\n' \
      "$succeeded" "$error" "$version" > "$artifact.outcome"
    mv -f "$artifact.outcome" "$result"
    if [ "$succeeded" = false ] && [ "$swapped" = 0 ] && ! kill -0 "$parent" 2>/dev/null; then
      case "$mode" in
        window|tray) launch '' || true ;;
        quit) restart_agent || true ;;
      esac
    fi
    if [ "$succeeded" = true ] || [ "$swapped" = 0 ]; then rm -rf "$work"; fi
    rm -f "$artifact" "$0"
  }
  trap finish EXIT
  trap 'exit 1' INT TERM
  remaining=120
  while kill -0 "$parent" 2>/dev/null; do
    [ "$remaining" -gt 0 ] || exit 1
    remaining=$((remaining - 1))
    sleep 1
  done

  error='The new app did not pass signing verification before replacement'
  "$work/update-bundle" verify "$app" "$next"
  error='Could not exchange the app bundles atomically'
  "$work/update-bundle" swap "$app" "$next"
  swapped=1

  if [ "$mode" = quit ]; then
    restart_agent || echo 'Could not restart the login item' >&2
  else
    error='The updated app did not finish starting. The previous version was restored.'
    launch "$marker"
    remaining=60
    until [ "$(cat "$marker" 2>/dev/null || true)" = "$child" ]; do
      kill -0 "$child" 2>/dev/null && [ "$remaining" -gt 0 ] || exit 1
      remaining=$((remaining - 1))
      sleep 1
    done
    kill -0 "$child" 2>/dev/null || exit 1
  fi
  succeeded=true
  error=''
}

action=$1
shift
case "$action" in
  prepare) prepare "$@" ;;
  apply) apply "$@" ;;
  *) exit 2 ;;
esac

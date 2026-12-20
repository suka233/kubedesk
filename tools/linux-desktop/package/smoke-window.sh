#!/bin/sh
set -eu

id=$1
format=$2
arch=$3
expected_image=$4
shift 4
state=$(mktemp -d)
wm=
process=
cleanup() {
    if [ -n "$process" ]; then kill "$process" 2>/dev/null || true; fi
    if [ -n "$wm" ]; then kill "$wm" 2>/dev/null || true; fi
    rm -rf "$state"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

export KD_DATA_DIR="$state" GDK_BACKEND=x11 XDG_SESSION_TYPE=x11 LIBGL_ALWAYS_SOFTWARE=1
export OMP_THREAD_LIMIT=1
unset WAYLAND_DISPLAY APPIMAGE
clean_appimage=${KD_SMOKE_CLEAN_APPIMAGE:-0}
if [ "$clean_appimage" = 0 ]; then
    printf '%s\n' '{"settings":{"language":"en","theme":"light"}}' > "$state/desktop.json"
fi
openbox > "/tmp/evidence/$format-window-manager.log" 2>&1 &
wm=$!
for attempt in $(seq 1 100); do
    if xprop -root _NET_SUPPORTING_WM_CHECK | grep -q '(WINDOW)'; then break; fi
    sleep 0.1
done

app_log=/tmp/evidence/$format.log
"$@" > "$app_log" 2>&1 &
process=$!
native_log="$state/core/logs/kubedesk.log"
window=
for attempt in $(seq 1 240); do
    if ! kill -0 "$process" 2>/dev/null; then break; fi
    window=$(xdotool search --onlyvisible --class "$id" 2>/dev/null | head -n 1)
    if [ -n "$window" ] && grep -qs 'local client initialized' "$native_log"; then break; fi
    if [ "$clean_appimage" = 1 ] && grep -qs 'stage=dart_local_failed' "$app_log"; then break; fi
    sleep 0.25
done
if [ -z "$window" ] || ! grep -qs 'local client initialized' "$native_log"; then
    if [ "$clean_appimage" = 1 ]; then
        import -window root "/tmp/evidence/$format-startup-failure.png" || true
    fi
    cat "$app_log"
    if [ -f "$native_log" ]; then cat "$native_log"; fi
    echo "The $format did not initialize the SDK and open its window" >&2
    exit 1
fi
home=/tmp/evidence/$format-home.png
ocr=/tmp/evidence/$format-home.txt
rendered=
# The window manager can see the GTK shell before Flutter paints the home page.
for attempt in $(seq 1 60); do
    if ! kill -0 "$process" 2>/dev/null; then break; fi
    import -window root "$home"
    if tesseract "$home" stdout --psm 11 > "$ocr" 2>/dev/null &&
        grep -Fqi 'Connect to a remote device' "$ocr"; then
        rendered=1
        break
    fi
    sleep 0.5
done
if [ -z "$rendered" ]; then
    cat "$app_log" "$native_log"
    echo "The $format home page did not render" >&2
    exit 1
fi
kill -0 "$process"
if grep -Eiq 'native core panicked|error while loading shared libraries|failed to load.*(sdk|libkd_flutter)|unable to load asset|segmentation fault|failed to create.*(egl|gl context)' \
        "$app_log" "$native_log"; then
    cat "$app_log" "$native_log"
    exit 1
fi
if [ "$clean_appimage" = 1 ]; then
    if grep -q 'stage=dart_local_failed' "$app_log"; then
        cat "$app_log"
        exit 1
    fi
    grep -F 'local client initialized' "$native_log"
    grep -Fi 'Connect to a remote device' "$ocr"
fi
xprop -id "$window" WM_CLASS | grep -F "\"$id\", \"$id\""
pid=$(xdotool getwindowpid "$window")
environment="$state/environment"
tr '\000' '\n' < "/proc/$pid/environ" > "$environment"
if [ "$clean_appimage" = 1 ]; then
    grep -Fx 'LANG=C' "$environment"
    grep -Fx 'LC_ALL=C' "$environment"
fi
if [ "$format" = appimage ]; then
    grep -Fx "APPIMAGE=$expected_image" "$environment"
else
    if grep -q '^APPIMAGE=' "$environment"; then exit 1; fi
fi
grep -F "desktop update platform platform=\"linux-$arch-$format\"" "$native_log"

cp "$native_log" "/tmp/evidence/$format-sdk.log"
# Stop the GTK process before purging the package or leaving the AppImage sandbox.
kill "$pid"
for attempt in $(seq 1 80); do
    if ! kill -0 "$process" 2>/dev/null; then break; fi
    sleep 0.25
done
if kill -0 "$process" 2>/dev/null; then
    echo "The $format window did not shut down" >&2
    exit 1
fi
wait "$process" 2>/dev/null || true
process=
echo "PASS $format SDK initialization, home page, update key and process cleanup"

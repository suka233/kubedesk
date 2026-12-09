fetch_verified() (
  url=$1
  destination=$2
  digest=$3
  printf 'Downloading %s\n' "$url"
  wget --quiet --tries=3 --timeout=30 -O "$destination" "$url"
  printf '%s  %s\n' "$digest" "$destination" | sha256sum --check
)

checked_engine() {
  local folder=$1 key=$2 out=$3 archive
  [ "$(cat "$folder/engine-key")" = "$key" ] || { echo "the engine's key is $(cat "$folder/engine-key"), not $key"; return 1; }
  archive=$(find "$folder" -maxdepth 1 -name 'ArdiaCore-*.tar.xz' ! -name '*-symbols.*' ! -name '*-source.*')
  [ -f "$archive" ] && [ -f "$archive.sha256" ] || { echo "no single checked archive in $folder"; return 1; }
  (cd "$folder" && shasum -a 256 -c "$(basename "$archive").sha256") || return 1
  mkdir -p "$out" && tar -xf "$archive" -C "$out"
}

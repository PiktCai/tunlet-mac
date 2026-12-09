#!/bin/bash
# Build-time only: relocate the open-source packaging tools into the app bundle.
set -euo pipefail
[[ $# == 1 ]] || exit 2
dest="$1"
mkdir -p "$dest/bin" "$dest/lib" "$dest/licenses"
prefix="$(brew --prefix)"
for tool in mksquashfs zstd; do
  install -m 0755 "$(command -v "$tool")" "$dest/bin/$tool"
done
for spec in lzo:liblzo2.2.dylib lz4:liblz4.1.dylib xz:liblzma.5.dylib zstd:libzstd.1.dylib; do
  formula="${spec%%:*}"; lib="${spec#*:}"
  install -m 0755 "$(brew --prefix "$formula")/lib/$lib" "$dest/lib/$lib"
done
# Repoint all non-system load commands, including those specified with @rpath.
for binary in "$dest"/bin/* "$dest"/lib/*; do
  if [[ "$binary" == "$dest/lib/"* ]]; then
    install_name_tool -id "@loader_path/$(basename "$binary")" "$binary"
    rel='@loader_path'
  else
    rel='@loader_path/../lib'
  fi
  while IFS= read -r dependency; do
    case "$dependency" in
      /usr/lib/*|/System/Library/*) continue ;;
      *) name="$(basename "$dependency")" ;;
    esac
    [[ -f "$dest/lib/$name" ]] || { echo "Unbundled dependency: $dependency" >&2; exit 1; }
    install_name_tool -change "$dependency" "$rel/$name" "$binary"
  done < <(otool -L "$binary" | tail -n +2 | awk '{print $1}')
  codesign --force --sign - "$binary"
done
for formula in squashfs zstd lzo lz4 xz; do
  directory="$(brew --prefix "$formula")"
  mkdir -p "$dest/licenses/$formula"
  find -L "$directory" -maxdepth 1 -type f \( -iname 'license*' -o -iname 'copying*' -o -iname 'copyright*' \) -exec cp {} "$dest/licenses/$formula/" \;
  brew list --versions "$formula" >> "$dest/licenses/versions.txt"
done
# Confirm the relocated tools can run with no Homebrew binaries on PATH.
PATH=/usr/bin:/bin "$dest/bin/mksquashfs" -version >/dev/null
PATH=/usr/bin:/bin "$dest/bin/zstd" --version >/dev/null

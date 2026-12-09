#!/usr/bin/env bash
# Select between maintainer-controlled mirrors; authenticate every release file
# using a manifest digest embedded in the installer, never the mirror alone.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/setup-progress.sh"

tunlet_download_base_asset() {
  local file="$1" arch="$2" directory="$3" manifest="$4" candidates="$5" github="$6" gitee="$7"
  local source url actual expected kind total
  case "$arch:$file" in
    arm64:vmlinux-*) kind=kernel; total=24939008 ;;
    amd64:vmlinux-*) kind=kernel; total=10954240 ;;
    arm64:tunlet-base-*) kind=base; total=37391577 ;;
    amd64:tunlet-base-*) kind=base; total=38020838 ;;
    *) return 1 ;;
  esac
  tunlet_check_setup_cancel
  expected="$(awk -v name="$file" '$2 == name { print $1 }' "$directory/$manifest")"
  [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || return 1
  rm -f "$directory/$file" "$directory/$file.part"
  for source in $candidates; do
    case "$source" in github) url="$github";; gitee) url="$gitee";; esac
    tunlet_ui_step "正在下载运行文件（${source}）…" "Downloading runtime files ($source)..."
    if tunlet_progress_download "$kind" "$source" "$total" "$directory/$file.part" curl --fail --location --connect-timeout 8 --speed-limit 1024 --speed-time 20 --max-time 900 \
        --progress-bar --output "$directory/$file.part" "$url/$file"; then
      actual="$(shasum -a 256 "$directory/$file.part" | awk '{print $1}')"
      if [[ "$actual" == "$expected" ]]; then
        mv "$directory/$file.part" "$directory/$file"
        break
      fi
    fi
    rm -f "$directory/$file.part"
  done
  [[ -s "$directory/$file" ]] || { echo "Could not download verified asset: $file" >&2; return 1; }
  tunlet_setup_event "verified:$kind"
}

tunlet_download_verified_base() {
  local arch="$1" directory="$2" pinned="$3" github="$4" gitee="$5"
  local manifest="SHA256SUMS-${arch}.txt" source url elapsed actual expected file kind total
  local mode="${TUNLET_DOWNLOAD_SOURCE:-auto}" candidates="" ranked=""
  case "$mode" in
    auto) candidates=$'github\tgitee' ;;
    github|gitee) candidates="$mode" ;;
    *) echo 'Invalid TUNLET_DOWNLOAD_SOURCE (auto, github, or gitee).' >&2; return 1 ;;
  esac
  mkdir -p "$directory"
  rm -f "$directory"/.github.manifest "$directory"/.gitee.manifest \
        "$directory"/.github.probe "$directory"/.gitee.probe
  # Probe the small signed-by-digest manifest in parallel. No large duplicate downloads.
  for source in $candidates; do
    (
      case "$source" in github) url="$github";; gitee) url="$gitee";; esac
      if elapsed="$(curl --fail --silent --show-error --location --connect-timeout 5 --max-time 10 \
          --output "$directory/.$source.manifest" --write-out '%{time_total}' "$url/$manifest" 2>/dev/null)"; then
        actual="$(shasum -a 256 "$directory/.$source.manifest" | awk '{print $1}')"
        if [[ "$actual" == "$pinned" ]]; then
          printf '%s %s\n' "$elapsed" "$source" > "$directory/.$source.probe"
        fi
      fi
    ) &
  done
  wait
  tunlet_check_setup_cancel
  for source in $candidates; do
    if [[ -s "$directory/.$source.probe" ]]; then
      ranked+="$(cat "$directory/.$source.probe")"$'\n'
    fi
  done
  if [[ -z "$ranked" ]]; then
    echo 'Unable to retrieve a verified MicroVM release manifest from the selected download sources.' >&2
    return 1
  fi
  # POSIX shell word splitting intentionally selects only fixed source names.
  candidates="$(printf '%s' "$ranked" | sort -n | awk '{print $2}')"
  source="$(printf '%s\n' "$candidates" | head -1)"
  cp "$directory/.$source.manifest" "$directory/$manifest"
  # A source that missed the probe deadline may recover while downloading.
  # It can still be used as a fallback because each asset must match the pinned manifest.
  if [[ "$mode" == auto ]]; then
    for source in github gitee; do
      if [[ "$candidates" != *"$source"* ]]; then candidates="$candidates"$'\n'"$source"; fi
    done
  fi
  if [[ "${TUNLET_GUI_EVENTS:-0}" == 1 && -n "${TUNLET_SETUP_CANCEL_FILE:-}" ]]; then
    # Kernel and runtime base are independent; only the verified manifest is shared.
    local kernel_pid base_pid result=0
    tunlet_download_base_asset "vmlinux-$arch" "$arch" "$directory" "$manifest" "$candidates" "$github" "$gitee" &
    kernel_pid=$!
    tunlet_download_base_asset "tunlet-base-$arch.tar.zst" "$arch" "$directory" "$manifest" "$candidates" "$github" "$gitee" &
    base_pid=$!
    wait "$kernel_pid" || result=$?
    wait "$base_pid" || result=$?
    [[ "$result" == 0 ]] || return "$result"
  else
    for file in "vmlinux-$arch" "tunlet-base-$arch.tar.zst"; do
      tunlet_download_base_asset "$file" "$arch" "$directory" "$manifest" "$candidates" "$github" "$gitee" || return
    done
  fi
  rm -f "$directory"/.github.manifest "$directory"/.gitee.manifest \
        "$directory"/.github.probe "$directory"/.gitee.probe
}

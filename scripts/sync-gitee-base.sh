#!/bin/bash
# Maintainer-only mirror of a public, immutable GitHub base release.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tag="${1:-microvm-base-v3}"
[[ "$tag" =~ ^microvm-base-v[0-9]+$ ]] || { echo "Invalid base tag" >&2; exit 1; }
[[ -n "${GITEE_TOKEN:-}" ]] || { echo 'Set GITEE_TOKEN in your local terminal (never in chat or repository files).' >&2; exit 2; }
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# The token goes only to Gitee via stdin or the Git askpass environment.
cat > "$work/askpass" <<'ASKPASS'
#!/bin/sh
case "$1" in
  *Username*) printf '%s\n' pikt ;;
  *Password*) printf '%s\n' "$GITEE_TOKEN" ;;
  *) exit 1 ;;
esac
ASKPASS
chmod 700 "$work/askpass"
api="https://gitee.com/api/v5/repos/pikt/tunlet-mac"
request() {
  printf 'header = "Authorization: Bearer %s"\n' "$GITEE_TOKEN" |
    curl --config - --fail --silent --show-error "$@"
}
cd "$ROOT"
# Only the published source and release tag, never a development branch or workspace.
GIT_TERMINAL_PROMPT=0 GIT_ASKPASS="$work/askpass" git -c credential.helper= push \
  https://gitee.com/pikt/tunlet-mac.git main:main "refs/tags/$tag:refs/tags/$tag"
mkdir "$work/files"
gh release download "$tag" --repo PiktCai/tunlet-mac --dir "$work/files" \
  --pattern 'vmlinux-*' --pattern 'tunlet-base-*.tar.zst' --pattern 'kernel-config-*' --pattern 'SHA256SUMS-*.txt'
(cd "$work/files" && shasum -a 256 -c SHA256SUMS-arm64.txt && shasum -a 256 -c SHA256SUMS-amd64.txt)
# Query GitHub asset digests and cross-check the mirror input, including manifests.
gh release view "$tag" --repo PiktCai/tunlet-mac --json assets --jq '.assets[] | [.name, .digest] | @tsv' > "$work/assets.tsv"
for file in "$work/files/"*; do
  name="$(basename "$file")"
  expected="$(awk -F '\t' -v name="$name" '$1==name {sub(/^sha256:/,"",$2); print $2}' "$work/assets.tsv")"
  [[ "$expected" =~ ^[a-f0-9]{64}$ ]] && [[ "$(shasum -a 256 "$file" | awk '{print $1}')" == "$expected" ]] || {
    echo "Invalid GitHub asset digest: $name" >&2; exit 1;
  }
done
# A rerun skips existing attachments rather than overwriting immutable releases.
request "$api/releases" > "$work/releases.json"
release_id="$(python3 - "$work/releases.json" "$tag" <<'PY'
import json,sys
for release in json.load(open(sys.argv[1])):
    if release["tag_name"] == sys.argv[2]:
        print(release["id"]);break
PY
)"
if [[ -z "$release_id" ]]; then
  request --request POST "$api/releases" \
    --data-urlencode "tag_name=$tag" --data-urlencode "name=MicroVM open-source base ($tag)" \
    --data-urlencode "body=Official mirror of https://github.com/PiktCai/tunlet-mac/releases/tag/$tag. Open-source only; no aTrust software or user data." \
    --data-urlencode "target_commitish=main" > "$work/release.json"
  release_id="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])' < "$work/release.json")"
fi
[[ "$release_id" =~ ^[0-9]+$ ]] || exit 1
for file in "$work/files/"*; do
  name="$(basename "$file")"
  mirror="https://gitee.com/pikt/tunlet-mac/releases/download/$tag/$name"
  if curl --fail --silent --location --connect-timeout 5 --max-time 120 --output "$work/existing" "$mirror" 2>/dev/null; then
    cmp "$file" "$work/existing" || { echo "Existing mirror differs: $name" >&2; exit 1; }
    continue
  fi
  echo "Uploading $name"
  request --request POST "$api/releases/$release_id/attach_files" --form "file=@$file" > "$work/upload.json"
done
# Verify public download paths even when the authenticated upload succeeded.
for file in "$work/files/"*; do
  name="$(basename "$file")"
  curl --fail --silent --show-error --location --retry 2 --output "$work/readback" \
    "https://gitee.com/pikt/tunlet-mac/releases/download/$tag/$name"
  cmp "$file" "$work/readback"
done
echo "Verified mirror: https://gitee.com/pikt/tunlet-mac/releases/tag/$tag"

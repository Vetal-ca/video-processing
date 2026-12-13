#!/usr/bin/env bash
#
# Re-encode every *h265.mp4 under a folder tree to AV1 on the GPU, audio copied:
# x.h265.mp4 -> x.h265.av1.mp4. Files that already have the .av1.mp4 are skipped.
# One folder at a time through process-video.sh, waiting for each to finish.

set -euo pipefail

usage() {
  echo "Usage: ${0##*/} <root_dir> [extra process-video.sh options]" >&2
  exit 1
}

[ $# -ge 1 ] && [ -d "$1" ] || usage
root=$(cd "$1" && pwd)
shift

# A straight re-encode: no stabilization, whatever the extra options say
for arg in "$@"; do
  case "${arg}" in
    --deshake | --deshake=*)
      echo "Error: ${0##*/} does not deshake; drop --deshake" >&2
      exit 1
      ;;
  esac
done

this_dir=$(dirname "$(readlink -f "$0")")
process_video="${this_dir}/process-video.sh"

skipped=()
pending=()
failed=()
declare -A pending_dirs=()
total=0

while IFS= read -r -d '' src; do
  total=$((total + 1))
  dst="${src%.mp4}.av1.mp4"
  if [ -e "${dst}" ]; then
    skipped+=("${src}")
  else
    pending+=("${src}")
    pending_dirs["$(dirname "${src}")"]=1
  fi
done < <(find "${root}" -type f -name '*h265.mp4' -print0 | sort -z)

echo "Found ${total} *h265.mp4 files: ${#skipped[@]} already have AV1, $((total - ${#skipped[@]})) to encode in ${#pending_dirs[@]} folders"

while IFS= read -r -d '' dir; do
  [ -n "${dir}" ] || continue
  echo "== ${dir}"
  # a failure stops the rest of that folder; the files left without AV1 are listed at the end
  "${process_video}" --dir "${dir}" --select '*h265.mp4' --encoding av1 --gpu --audio copy --wait --resume "$@" || true
done < <(printf '%s\0' "${!pending_dirs[@]}" | sort -z)

echo
echo "Skipped, AV1 already there (${#skipped[@]}):"
for f in "${skipped[@]}"; do
  echo "  ${f#"${root}"/}"
done

for src in "${pending[@]}"; do
  [ -e "${src%.mp4}.av1.mp4" ] || failed+=("${src}")
done
echo
echo "Encoded: $((${#pending[@]} - ${#failed[@]})) of ${#pending[@]}"
if [ ${#failed[@]} -gt 0 ]; then
  echo "Not encoded (${#failed[@]}), see compression.log in the folder:"
  for f in "${failed[@]}"; do
    echo "  ${f#"${root}"/}"
  done
  exit 1
fi

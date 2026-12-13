#!/usr/bin/env bash
#
# After av1-tree.sh: keep one file of each pair x.h265.mp4 / x.h265.av1.mp4, in two phases.
#
#   av1-prune.sh --plan --dest <dir> [--src <dir>] [--min-gain <percent>] > plan.json
#   (review plan.json, change any "delete" to none if you like)
#   av1-prune.sh --apply plan.json
#
# --plan writes a JSON plan to stdout, and a summary to stderr. One item per pair:
#   delete: src   the AV1 file saves at least --min-gain percent (default 5): the source goes
#   delete: dst   smaller gain, or the AV1 file is bigger: the AV1 file goes
#   delete: none  durations differ by more than a second (the encode may be cut short), or
#                 the copy of the source in dest differs from the original: both stay
# and the files no pair covers, under "untouched", per folder.
#
# --dest holds the x.h265.av1.mp4 files. --src is the original tree when the encoding ran on
# a copy (another disk): the source of dest/a/x.h265.av1.mp4 is src/a/x.h265.mp4. Without
# --src both are the same folder. With two trees, the copy of the source in dest
# (dest/a/x.h265.mp4), if there is one, is a duplicate: it goes along with whichever file
# goes, so moving dest over src afterwards does not bring a deleted source back.
#
# --apply reads only source, destination, copy, delete and the sizes of each item. A file
# whose size is no longer the planned one is not deleted, nor is anything when the file
# to keep is gone.

set -euo pipefail

usage() {
  cat >&2 <<EOF
Usage: ${0##*/} --plan --dest <dest_dir> [--src <src_dir>] [--min-gain <percent>] > plan.json
       ${0##*/} --apply <plan.json>
EOF
  exit 1
}

mode="" dest="" src_root="" plan_file="" min_gain=5
while [ $# -gt 0 ]; do
  case "$1" in
  --plan) mode="plan" ;;
  --apply)
    [ $# -ge 2 ] && [ -f "$2" ] || usage
    mode="apply" plan_file="$2"
    shift
    ;;
  -d | --dest | --dst)
    [ $# -ge 2 ] && [ -d "$2" ] || usage
    dest=$(cd "$2" && pwd)
    shift
    ;;
  -s | --src)
    [ $# -ge 2 ] && [ -d "$2" ] || usage
    src_root=$(cd "$2" && pwd)
    shift
    ;;
  -g | --min-gain)
    [ $# -ge 2 ] && [[ "$2" =~ ^[0-9]+([.][0-9]+)?$ ]] || usage
    min_gain="$2"
    shift
    ;;
  *) usage ;;
  esac
  shift
done

human() { numfmt --to=iec --suffix=B --format='%.1f' "$1"; }
size_of() { stat -c %s -- "$1"; }

# JSON array of strings from arguments (NUL-safe)
json_array() {
  if [ $# -eq 0 ]; then
    echo '[]'
  else
    printf '%s\0' "$@" | jq -Rs 'split("\u0000")[:-1]'
  fi
}

# ---------------------------------------------------------------- apply

apply() {
  local plan_json n i item delete source destination copy src_size dst_size
  local victim victim_size keep keep_size deleted=0 skipped=0 kept=0 freed=0
  plan_json=$(jq -e '.' "${plan_file}") || { echo "Not a JSON plan: ${plan_file}" >&2; exit 1; }
  n=$(jq '.items | length' <<<"${plan_json}")
  echo "Applying ${plan_file}: ${n} items"

  for ((i = 0; i < n; i++)); do
    item=$(jq -c ".items[$i]" <<<"${plan_json}")
    delete=$(jq -r '.delete // "none"' <<<"${item}")
    source=$(jq -r '.source' <<<"${item}")
    destination=$(jq -r '.destination' <<<"${item}")
    copy=$(jq -r '.copy // empty' <<<"${item}")
    src_size=$(jq -r '.source_size' <<<"${item}")
    dst_size=$(jq -r '.destination_size' <<<"${item}")

    case "${delete}" in
    src) victim="${source}" victim_size="${src_size}" keep="${destination}" keep_size="${dst_size}" ;;
    dst) victim="${destination}" victim_size="${dst_size}" keep="${source}" keep_size="${src_size}" ;;
    none)
      kept=$((kept + 1))
      continue
      ;;
    *)
      echo "SKIP   unknown delete \"${delete}\": ${source}" >&2
      skipped=$((skipped + 1))
      continue
      ;;
    esac

    if [ ! -f "${keep}" ] || [ "$(size_of "${keep}")" != "${keep_size}" ]; then
      echo "SKIP   the file to keep is missing or changed: ${keep}" >&2
      skipped=$((skipped + 1))
      continue
    fi
    if [ ! -f "${victim}" ]; then
      echo "SKIP   already gone: ${victim}" >&2
      skipped=$((skipped + 1))
      continue
    fi
    if [ "$(size_of "${victim}")" != "${victim_size}" ]; then
      echo "SKIP   size changed since the plan: ${victim}" >&2
      skipped=$((skipped + 1))
      continue
    fi
    if [ -n "${copy}" ] && [ -f "${copy}" ] && [ "$(size_of "${copy}")" != "${src_size}" ]; then
      echo "SKIP   the copy in dest is not the planned duplicate: ${copy}" >&2
      skipped=$((skipped + 1))
      continue
    fi

    rm -- "${victim}"
    echo "delete ${delete}: ${victim}"
    freed=$((freed + victim_size))
    if [ -n "${copy}" ] && [ -f "${copy}" ]; then
      rm -- "${copy}"
      echo "delete copy: ${copy}"
      freed=$((freed + src_size))
    fi
    deleted=$((deleted + 1))
  done

  echo
  echo "Deleted: ${deleted}; kept whole (delete: none): ${kept}; skipped: ${skipped}; freed $(human "${freed}")"
  [ "${skipped}" -eq 0 ]
}

# ---------------------------------------------------------------- plan

image="vetalca/ffmpeg:9.1"

# Durations in one container, src mounted at /s and dest at /d.
# In: NUL-separated /s/... or /d/... paths. Out: "<seconds>\t<path>" per line
durations() {
  docker run --rm -i --volume "${src_root}":/s:ro --volume "${dest}":/d:ro \
    --entrypoint /bin/bash "${image}" -c '
    while IFS= read -r -d "" f; do
      d=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$f" 2>/dev/null || true)
      printf "%s\t%s\n" "${d:-none}" "$f"
    done'
}

# Files that can be a source: ending in .mp4 but not in .av1.mp4
is_video() {
  local name="${1,,}"
  [[ "${name}" == *.mp4 && "${name}" != *.av1.mp4 ]]
}

# Name to match on: without the extension (.av1.mp4 for AV1 files) and without a codec
# tag, so some-file.h265.av1.mp4, some-file.h265.mp4 and some-file.mp4 all give some-file
stem() {
  local name="$1"
  if [[ "${name,,}" == *.av1.mp4 ]]; then
    name="${name:0:${#name}-8}"
  else
    name="${name:0:${#name}-4}"
  fi
  if [[ "${name,,}" =~ \.(h265|h264|hevc|x265|x264|avc|h\.265|h\.264)$ ]]; then
    name="${name:0:${#name}-${#BASH_REMATCH[0]}}"
  fi
  printf '%s' "${name}"
}

# Index the video files of a tree by "<relative dir>/<stem>": $1 root, $2 array name.
# Values are relative paths separated by \x1f
index_videos() {
  local root="$1" f rel dir key
  local -n idx="$2"
  while IFS= read -r -d '' f; do
    rel="${f#"${root}"/}"
    is_video "${rel##*/}" || continue
    dir=""
    [[ "${rel}" == */* ]] && dir="${rel%/*}/"
    key="${dir}$(stem "${rel##*/}")"
    idx["${key}"]="${idx[${key}]:+${idx[${key}]}$'\x1f'}${rel}"
  done < <(find "${root}" -type f -print0 | sort -z)
}

# Files of one tree that no pair covers, as a JSON object of groups.
# $1: tree root, $2: name of the associative array of pair files in it (relative paths)
untouched_json() {
  local root="$1" f rel
  local -n covered="$2"
  local -a other=() no_av1=() lone_av1=() logs=()
  while IFS= read -r -d '' f; do
    rel="${f#"${root}"/}"
    [ -n "${covered[${rel}]:-}" ] && continue
    case "${rel}" in
    compression.log | */compression.log) logs+=("${rel}") ;;
    *) if [[ "${rel,,}" == *.av1.mp4 ]]; then
      lone_av1+=("${rel}")
    elif is_video "${rel##*/}"; then
      no_av1+=("${rel}")
    else
      other+=("${rel}")
    fi ;;
    esac
  done < <(find "${root}" -type f -print0 | sort -z)

  jq -n --arg root "${root}" \
    --argjson other "$(json_array "${other[@]}")" \
    --argjson no_av1 "$(json_array "${no_av1[@]}")" \
    --argjson lone_av1 "$(json_array "${lone_av1[@]}")" \
    --argjson logs "$(json_array "${logs[@]}")" \
    '{root: $root, not_mp4: $other, mp4_without_av1: $no_av1, av1_without_source: $lone_av1,
      compression_logs: $logs}'
}

plan() {
  [ -n "${dest}" ] || usage
  src_root="${src_root:-${dest}}"
  local two_trees=""
  [ "$(readlink -f "${src_root}")" != "$(readlink -f "${dest}")" ] && two_trees=1

  local -a pairs=() # AV1 files, relative to dest
  local -A pair_src=() pair_copy=() pair_match=() pair_note=()
  local -A in_pair_dest=() in_pair_src=()
  local -A src_idx=() dest_idx=()
  index_videos "${src_root}" src_idx
  [ -n "${two_trees}" ] && index_videos "${dest}" dest_idx
  local ambiguous_file
  ambiguous_file=$(mktemp)

  local av1 rel dir key exact cands src_rel match note
  local -a list
  while IFS= read -r -d '' av1; do
    rel="${av1#"${dest}"/}"
    [[ "${rel,,}" == *.av1.mp4 ]] || continue
    dir=""
    [[ "${rel}" == */* ]] && dir="${rel%/*}/"
    key="${dir}$(stem "${rel##*/}")"
    exact="${rel:0:${#rel}-8}.mp4"
    cands="${src_idx[${key}]:-}"
    [ -n "${cands}" ] || continue
    IFS=$'\x1f' read -r -a list <<<"${cands}"
    src_rel="" match=""
    if [ -f "${src_root}/${exact}" ] && [[ $'\x1f'"${cands}"$'\x1f' == *$'\x1f'"${exact}"$'\x1f'* ]]; then
      src_rel="${exact}" match="exact"
    elif [ ${#list[@]} -eq 1 ]; then
      src_rel="${list[0]}" match="stem"
    else
      jq -cn --arg d "${dest}/${rel}" --argjson c "$(json_array "${list[@]/#/${src_root}/}")" \
        '{destination: $d, candidates: $c}' >>"${ambiguous_file}"
      continue
    fi
    pairs+=("${rel}")
    pair_src["${rel}"]="${src_rel}" pair_match["${rel}"]="${match}" pair_copy["${rel}"]="" pair_note["${rel}"]=""
    in_pair_dest["${rel}"]=1 in_pair_src["${src_rel}"]=1
    if [ -n "${two_trees}" ]; then
      # the copy of the source in dest: the same name as in src, or else the one video with the stem
      note=""
      if [ -f "${dest}/${src_rel}" ]; then
        pair_copy["${rel}"]="${src_rel}"
      elif [ -n "${dest_idx[${key}]:-}" ]; then
        IFS=$'\x1f' read -r -a list <<<"${dest_idx[${key}]}"
        if [ ${#list[@]} -eq 1 ]; then
          pair_copy["${rel}"]="${list[0]}"
        else
          note="several videos in dest share the name: ${list[*]}"
        fi
      fi
      pair_note["${rel}"]="${note}"
      [ -n "${pair_copy[${rel}]}" ] && in_pair_dest["${pair_copy[${rel}]}"]=1
    fi
  done < <(find "${dest}" -type f -iname '*.av1.mp4' -print0 | sort -z)

  local -A dur=()
  local d f
  if [ ${#pairs[@]} -gt 0 ]; then
    echo "Checking durations of ${#pairs[@]} pairs ..." >&2
    while IFS=$'\t' read -r d f; do
      dur["${f}"]="${d}"
    done < <(for p in "${pairs[@]}"; do printf '/s/%s\0/d/%s\0' "${pair_src[${p}]}" "${p}"; done | durations)
  fi

  local items_file
  items_file=$(mktemp)
  trap 'rm -f "${items_file}" "${ambiguous_file}"' RETURN

  local src dst copy s a ds da gain delete reason
  local n_src=0 n_dst=0 n_none=0 total_src=0 total_av1=0 freed=0
  for rel in "${pairs[@]}"; do
    src_rel="${pair_src[${rel}]}"
    src="${src_root}/${src_rel}" dst="${dest}/${rel}"
    copy=""
    [ -n "${pair_copy[${rel}]}" ] && copy="${dest}/${pair_copy[${rel}]}"
    s=$(size_of "${src}") a=$(size_of "${dst}")
    total_src=$((total_src + s)) total_av1=$((total_av1 + a))
    gain=$(awk -v a="$a" -v s="$s" 'BEGIN { printf "%.1f", (s > 0 ? (1 - a / s) * 100 : 0) }')
    ds="${dur[/s/${src_rel}]:-none}" da="${dur[/d/${rel}]:-none}"

    if [ "${ds}" = "none" ] || [ "${da}" = "none" ] ||
      ! awk -v x="${ds}" -v y="${da}" 'BEGIN { d = x - y; exit !(d < 1 && d > -1) }'; then
      delete="none" reason="durations differ or unreadable"
    elif [ -n "${pair_note[${rel}]}" ]; then
      delete="none" reason="${pair_note[${rel}]}"
    elif [ -n "${copy}" ] && [ "$(size_of "${copy}")" != "$s" ]; then
      delete="none" reason="the copy of the source in dest differs in size from the original"
    elif awk -v g="${gain}" -v m="${min_gain}" 'BEGIN { exit !(g >= m) }'; then
      delete="src" reason="gain ${gain} % >= ${min_gain} %"
    else
      delete="dst" reason="gain ${gain} % < ${min_gain} %"
    fi
    case "${delete}" in
    src) n_src=$((n_src + 1)) freed=$((freed + s)) ;;
    dst) n_dst=$((n_dst + 1)) freed=$((freed + a)) ;;
    none) n_none=$((n_none + 1)) ;;
    esac
    [ "${delete}" != "none" ] && [ -n "${copy}" ] && freed=$((freed + s))

    jq -cn --arg source "${src}" --arg destination "${dst}" --arg copy "${copy}" \
      --argjson s "$s" --argjson a "$a" --arg ds "${ds}" --arg da "${da}" \
      --arg delete "${delete}" --arg reason "${reason}" --arg match "${pair_match[${rel}]}" \
      '{source: $source, destination: $destination, delete: $delete, reason: $reason, match: $match,
        source_size: $s, destination_size: $a,
        ratio: (if $s > 0 then ($a / $s * 1000 | round / 1000) else null end),
        gain_percent: (if $s > 0 then ((1 - $a / $s) * 1000 | round / 10) else null end),
        source_duration: ($ds | tonumber? // null), destination_duration: ($da | tonumber? // null)}
       + (if $copy != "" then {copy: $copy} else {} end)' >>"${items_file}"
  done

  local untouched
  if [ -n "${two_trees}" ]; then
    untouched=$(jq -n --argjson d "$(untouched_json "${dest}" in_pair_dest)" \
      --argjson s "$(untouched_json "${src_root}" in_pair_src)" '{dest: $d, src: $s}')
  else
    local -A in_pair=()
    local k
    for k in "${!in_pair_dest[@]}" "${!in_pair_src[@]}"; do in_pair["${k}"]=1; done
    untouched=$(jq -n --argjson d "$(untouched_json "${dest}" in_pair)" '{dest: $d}')
  fi

  jq -s --arg created "$(date -Iseconds)" --arg src "${src_root}" --arg dest "${dest}" \
    --argjson min_gain "${min_gain}" --argjson untouched "${untouched}" \
    --argjson ambiguous "$(jq -s '.' "${ambiguous_file}")" \
    --argjson n_src "${n_src}" --argjson n_dst "${n_dst}" --argjson n_none "${n_none}" \
    --argjson total_src "${total_src}" --argjson total_av1 "${total_av1}" --argjson freed "${freed}" \
    '{created: $created, src: $src, dest: $dest, min_gain_percent: $min_gain,
      summary: {pairs: length, delete_src: $n_src, delete_dst: $n_dst, delete_none: $n_none,
        source_bytes: $total_src, av1_bytes: $total_av1,
        ratio: (if $total_src > 0 then ($total_av1 / $total_src * 1000 | round / 1000) else null end),
        bytes_freed: $freed},
      items: .,
      ambiguous: $ambiguous,
      untouched: $untouched}' "${items_file}"

  {
    echo "Pairs: ${#pairs[@]} (sources $(human "${total_src}"), AV1 $(human "${total_av1}"))"
    echo "delete src: ${n_src}; delete dst: ${n_dst}; delete none: ${n_none}; would free $(human "${freed}")"
    local n
    n=$(wc -l <"${ambiguous_file}")
    [ "${n}" -gt 0 ] && echo "Ambiguous (several sources share the name, not paired): ${n}"
    jq -r 'to_entries[] | "Untouched in \(.key): " +
      ([.value | to_entries[] | select(.value | type == "array") | "\(.key) \(.value | length)"] | join(", "))' \
      <<<"${untouched}"
  } >&2
}

case "${mode}" in
plan) plan ;;
apply) apply ;;
*) usage ;;
esac

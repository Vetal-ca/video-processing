#!/usr/bin/env sh
#
# NOTE: This is a template, not meant to be run directly.
# It is filled with values (%%...%%) and written to a real batch script.

set -eu

logfile="./compression.log"
touch "${logfile}"
echo "touch ${logfile}"

# deshake profile with flash_threshold: flash frames get the motion of the nearest dark frame
flash_threshold="%%flash_threshold%%"
flashfill_awk="./flashfill.$$.awk"
if [ -n "${flash_threshold}" ]; then
  cat > "${flashfill_awk}" <<'FLASHFILL_AWK'
%%flashfill_awk%%
FLASHFILL_AWK
fi

failed=0
for src_file in %%select%%; do
  [ -e "${src_file}" ] || continue # the pattern matched nothing

  name="${src_file%.*}"
  dst_file="${name}.%%codec_ext%%"

  if [ -e "${dst_file}" ]; then
    echo "Skipped: \"${src_file}\", \"${dst_file}\" exists" | tee -a "${logfile}"
    continue
  fi

  echo "${src_file}"
  echo "Compressing ${src_file} ..." >> "${logfile}"

  # Some sources tag YUV video with the RGB (gbr) matrix, often with reserved primaries
  # and transfer: the NVENC encoders refuse that ("invalid color configuration").
  # Rewrite the tags to BT.709 in the bitstream, before decoding; the pixels are not touched.
  color_fix=""
  probe=$(ffprobe -v error -select_streams v:0 -of default=nw=1 \
    -show_entries stream=codec_name,pix_fmt,color_space,color_primaries,color_transfer "${src_file}" || true)
  probe_get() { printf '%s\n' "${probe}" | sed -n "s/^$1=//p"; }
  if [ "$(probe_get color_space)" = "gbr" ] && probe_get pix_fmt | grep -q '^yuv'; then
    case "$(probe_get codec_name)" in
    hevc | h264)
      color_fix="$(probe_get codec_name)_metadata=matrix_coefficients=1"
      [ "$(probe_get color_primaries)" = "unknown" ] && color_fix="${color_fix}:colour_primaries=1"
      [ "$(probe_get color_transfer)" = "unknown" ] && color_fix="${color_fix}:transfer_characteristics=1"
      color_fix="-bsf:v ${color_fix}"
      echo "Color tags: YUV marked as RGB (gbr), retagged as BT.709" | tee -a "${logfile}"
      ;;
    esac
  fi

  echo "Processing \"${src_file}\" => \"${dst_file}\""

  # named by a hash of the source path, so same-named sources never share transforms
  deshake_transforms="$(printf '%s' "${src_file}" | sha256sum | cut -d' ' -f1 | cut -c1-16).trf"

  if [ "%%deshake%%" = "1" ]; then
    echo "Performing deshake, phase 1" >> "${logfile}"
    luma="${deshake_transforms%.trf}.yavg"
    stats=""
    if [ -n "${flash_threshold}" ]; then
      stats="signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=${luma},"
    fi
    ffmpeg \
      -i "${src_file}" \
      -vf "${stats}vidstabdetect=%%deshake_detection_opts%%:result=${deshake_transforms}" \
      -f null -
    if [ -n "${flash_threshold}" ]; then
      awk -v thr="${flash_threshold}" -f "${flashfill_awk}" "${luma}" "${deshake_transforms}" > "${deshake_transforms}.new"
      mv "${deshake_transforms}.new" "${deshake_transforms}"
      rm -f "${luma}"
    fi
  fi

  if [ "%%deshake%%" = "1" ]; then
    echo "Performing deshake, phase 2" >> "${logfile}"
  else
    echo "Encoding" >> "${logfile}"
  fi

  # written under a temporary name: a stopped run leaves no output that looks finished
  # shellcheck disable=SC2086 # color_fix is empty or two words
  if ! ffmpeg \
    -y \
    -stats \
    %%input_opts%% \
    ${color_fix} \
    -i "${src_file}" \
    -c:v %%codec_v%% %%codec_extra%% \
    %%audio_opts%% \
    -max_muxing_queue_size 9999 \
    -movflags +faststart \
    %%deinterlace_opts%% \
    %%deshake_processing_opts%% \
    %%rescale%% \
    %%vf_opts%% \
    -f mp4 "${dst_file}.part"; then
    # one bad file does not stop the rest of the folder
    rm -f "${dst_file}.part" "${deshake_transforms}"
    echo "Failed: \"${src_file}\"" | tee -a "${logfile}"
    failed=$((failed + 1))
    continue
  fi
  mv "${dst_file}.part" "${dst_file}"

  if [ -f "${deshake_transforms}" ]; then
    rm -f "${deshake_transforms}"
  fi

  echo "Processed: \"${src_file}\" => \"${dst_file}\"" >> "${logfile}"
done

rm -f "${flashfill_awk}"

# Self-delete when run as the generated batch
rm -- "$0"

if [ "${failed}" -gt 0 ]; then
  echo "${failed} file(s) failed, see ${logfile}"
  exit 1
fi

#!/usr/bin/env bash

set -euo pipefail

  usage() {
    echo "Usage: ${0##*/} -d|dir <dir_with_video_files> -s|--select *.ext -r|--rescale 1920 -i|--deinterlace -v|--vf --deshake <profile> -e|--encoding h265|av1 -g|--gpu -a|--audio aac|copy --wait --resume"
    exit 1
  }

function process_video() {
  local this_script
  local this_dir
  local deshake_profiles
  local batch_template
  local flashfill_awk

  this_script=$(readlink -f "${0}")
  this_dir=$(dirname "${this_script}")

  deshake_profiles="${this_dir}/deshake.yaml"
  batch_template="${this_dir}/batch_template.sh"
  flashfill_awk="${this_dir}/flashfill.awk"


  opts=$(getopt -o s:d:r:ive:ga: --long select:,dir:,rescale:,deinterlace,vf,deshake:,encoding:,gpu,audio:,wait,resume -n 'parse-options' -- "$@")
  if [ $? != 0 ]; then
    echo "Failed parsing options." >&2
    usage
  fi

  eval set -- "${opts}"

  local select
  local dir
  local new_width
  local deinterlace
  local vf
  local deshake
  local deshake_profile
  local encoding="h265"
  local gpu=""
  local audio="aac"
  local wait=""
  local resume=""

  while true; do
    case "$1" in
    -s | --select)
      select="$2"
      shift 2
      ;;
    -d | --dir)
      dir="$2"
      shift 2
      ;;
    -r | --rescale)
      new_width="$2"
      shift 2
      ;;
    -i | --deinterlace)
      deinterlace="1"
      shift
      ;;
    -v | --vf) # VR undo
      vf="1"
      shift
      ;;
    --deshake)
      deshake="1"
      deshake_profile="$2"
      shift 2
      ;;
    -e | --encoding)
      encoding="$2"
      shift 2
      ;;
    -g | --gpu) # NVIDIA NVENC
      gpu="1"
      shift
      ;;
    -a | --audio) # aac: re-encode at 128k; copy: keep the source audio
      audio="$2"
      shift 2
      ;;
    --wait) # run in the foreground, exit with the batch's status
      wait="1"
      shift
      ;;
    --resume) # allow an existing compression.log (outputs that exist are always skipped)
      resume="1"
      shift
      ;;
    --)
      shift
      break
      ;;
    *) break ;;
    esac
  done

  if [ -z ${select+set} ]; then
    select="*.mp4"
  fi

  if [ -z ${dir+set} ]; then
    usage
  fi

  local codec_v codec_extra codec_ext
  # NVENC: constant quality, slowest preset. The -cq values give about the size and quality
  # of the CPU encoders, see tests/2026-11-28-gpu-cpu
  local nvenc_opts="-preset p7 -tune hq -rc vbr -b:v 0 -multipass fullres -spatial-aq 1 -temporal-aq 1"
  case "${encoding}${gpu:+-gpu}" in
  h265) # pools: in WSL x265 finds no NUMA nodes and creates no thread pool without a count
    codec_v="libx265" codec_extra="-crf 22 -x265-params pools=$(nproc)" codec_ext="h265.mp4"
    ;;
  h265-gpu)
    codec_v="hevc_nvenc" codec_extra="${nvenc_opts} -cq 28" codec_ext="h265.mp4"
    ;;
  av1)
    codec_v="libsvtav1" codec_extra="-crf 30 -preset 6" codec_ext="av1.mp4"
    ;;
  av1-gpu)
    codec_v="av1_nvenc" codec_extra="${nvenc_opts} -cq 36" codec_ext="av1.mp4"
    ;;
  *)
    echo "Unknown encoding '${encoding}', expected h265 or av1" >&2
    usage
    ;;
  esac

  local audio_opts
  case "${audio}" in
  aac) audio_opts="-c:a aac -b:a 128k" ;;
  copy) audio_opts="-c:a copy" ;;
  *)
    echo "Unknown audio '${audio}', expected aac or copy" >&2
    usage
    ;;
  esac

  # WSL: the Windows NVIDIA driver, no NVIDIA Container Toolkit needed
  local gpu_opts=()
  if [ -n "${gpu}" ]; then
    gpu_opts=(--device /dev/dxg --volume /usr/lib/wsl:/usr/lib/wsl:ro)
  fi

  local rescale
  local deinterlace_opts
  local vf_opts

  if [ -z ${new_width+set} ]; then
    rescale=""
  else
    # https://trac.ffmpeg.org/wiki/Scaling
    rescale="-vf \"scale='min(${new_width},iw)':-1\" -sws_flags lanczos"
  fi

  if [ -z ${deinterlace+set} ]; then
    deinterlace_opts=""
  else
    echo "Performing deinterlace"

    deinterlace_opts="-vf \"nnedi=weights=/data/nnedi3_weights.bin\""
  fi

  if [ -z ${vf+set} ]; then
    vf_opts=""
  else
    echo "Performing VF to normal convert"
    vf_opts="-vf \"crop=iw/2:ih:0:0,lenscorrection=k1=0.18:k2=0.03:i=bilinear,scale=1920:1080\""
  fi

  local deshake_opts deshake_detection_phase deshake_processing_phase flash_threshold=""
  if [ -z "${deshake_profile+set}" ]; then
    deshake_processing_opts=""
    deshake_detection_phase=""
    deshake_processing_phase=""
  else
    echo "Performing deshake"

    if ! deshake_data=$(yq -o=json "${deshake_profiles}" | jq -e --arg profile "${deshake_profile}" '.profiles[$profile]' 2>/dev/null); then
        echo "Error: Profile '${deshake_profile}' not found" >&2
        exit 1
    fi 
    deshake_detection_phase=$(echo "${deshake_data}" | jq -r ".detection_phase")
    deshake_processing_phase=$(echo "${deshake_data}" | jq -r ".processing_phase")
    flash_threshold=$(echo "${deshake_data}" | jq -r ".flash_threshold // empty")
    deshake_processing_opts="-vf \"vidstabtransform=input=\${deshake_transforms}:${deshake_processing_phase}\""
  fi

  # GPU: decode on the GPU too, 10-bit output. Frames stay in GPU memory unless a CPU filter needs them
  local input_opts=""
  if [ -n "${gpu}" ]; then
    if [ -n "${new_width+set}${deinterlace+set}${vf+set}${deshake_profile+set}" ]; then
      input_opts="-hwaccel cuda"
      codec_extra="${codec_extra} -pix_fmt p010le"
    else
      input_opts="-hwaccel cuda -hwaccel_output_format cuda"
      codec_extra="${codec_extra} -highbitdepth 1"
    fi
  fi

  batch_temp="batch.sh" && \
  image="vetalca/ffmpeg:9.1" && \

  uid=$(id -u "$(whoami)") && \
  gid=$(id -g "$(whoami)") && \

  dest_log="${dir}/compression.log"
  if [ -z "${resume}" ] && test -f "${dest_log}"; then
    echo "\"${dest_log}\" file exists, executed by accident ?"
    exit 1
  fi


  batch_file=$(<"${batch_template}")

  batch_file="${batch_file//%%select%%/${select}}"
  batch_file="${batch_file//%%rescale%%/${rescale}}"
  batch_file="${batch_file//%%deinterlace_opts%%/${deinterlace_opts}}"
  batch_file="${batch_file//%%vf_opts%%/${vf_opts}}"
  batch_file="${batch_file//%%deshake%%/${deshake:-0}}"
  batch_file="${batch_file//%%deshake_processing_opts%%/${deshake_processing_opts}}"
  batch_file="${batch_file//%%deshake_detection_opts%%/${deshake_detection_phase}}"
  batch_file="${batch_file//%%flash_threshold%%/${flash_threshold}}"
  # quoted: the awk text has & and backslashes
  batch_file="${batch_file//%%flashfill_awk%%/"$(<"${flashfill_awk}")"}"
  batch_file="${batch_file//%%input_opts%%/${input_opts}}"
  batch_file="${batch_file//%%codec_v%%/${codec_v}}"
  batch_file="${batch_file//%%codec_extra%%/${codec_extra}}"
  batch_file="${batch_file//%%audio_opts%%/${audio_opts}}"
  batch_file="${batch_file//%%codec_ext%%/${codec_ext}}"
  batch_temp_full="${dir}/${batch_temp}"
  echo "${batch_file}" >"${batch_temp_full}"
  

  chmod +x "${batch_temp_full}"
  local detach=(-d)
  if [ -n "${wait}" ]; then
    detach=()
  fi
  # the batch deletes itself when it succeeds; with --wait a failed one is removed here
  if ! docker run "${detach[@]}" --volume "${dir}":/tmp -w="/tmp" --rm \
    --user "${uid}":"${gid}" \
    "${gpu_opts[@]}" \
    --entrypoint /bin/sh "${image}" "./${batch_temp}"; then
    rm -f "${batch_temp_full}"
    return 1
  fi
}

process_video "$@"

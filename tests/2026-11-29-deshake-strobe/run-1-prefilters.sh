#!/usr/bin/env bash
# Flash-robust deshake test on C0172.mp4 1:10-1:25. Work dir on the Docker host: /mnt/e/03/deshake-test1
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
OUT="$HERE/out"; mkdir -p "$OUT"
IMG=vetalca/ffmpeg:9.1
DET="shakiness=9:accuracy=15"                                   # shaky1 detection
TR="smoothing=30:zoom=0,unsharp=5:5:0.8:3:3:0.4"                # shaky1 transform
MEASURE="deflicker=size=9,vidstabdetect=shakiness=8:accuracy=15:stepsize=6:mincontrast=0.2"
NV="-preset p7 -tune hq -rc vbr -b:v 0 -multipass fullres -spatial-aq 1 -temporal-aq 1"
THR=8

c() {
  docker run --rm -i --volume /mnt/e/03:/w -w /w/deshake-test1 --user 1000:1000 \
    --device /dev/dxg --volume /usr/lib/wsl:/usr/lib/wsl:ro --entrypoint /bin/sh "$IMG" -c "$1"
}
pull() { c "cat $1" > "$OUT/$1"; }
push() { c "cat > $2" < "$1"; }
measure() {  # $1 video, $2 name
  c "ffmpeg -v error -i $1 -vf $MEASURE:result=$2_m.trf -f null - \
     && ffmpeg -v error -i $1 -vf vidstabtransform=input=$2_m.trf:debug=1 -f null - \
     && mv global_motions.trf $2_gm.trf && rm $2_m.trf"
  pull "$2_gm.trf"
}
encode() {  # $1 name (uses $1.trf)
  c "ffmpeg -v error -y -hwaccel cuda -i excerpt.mp4 -vf \"vidstabtransform=input=$1.trf:$TR\" \
     -c:v av1_nvenc $NV -cq 36 -pix_fmt p010le -c:a aac -b:a 128k -movflags +faststart $1.mp4"
}

docker run --rm --volume /mnt/e/03:/w -w /w --entrypoint mkdir "$IMG" -p deshake-test1
echo "== excerpt $(date +%T)"
c "ffmpeg -v error -y -ss 70 -i ../C0172.mp4 -t 15 -map 0:v:0 -map 0:a:0 -c copy excerpt.mp4 \
   && ffprobe -v error -show_entries format=start_time:stream=start_time -of csv=p=0 excerpt.mp4 | head -1 \
   && ffmpeg -v error -i excerpt.mp4 -vf signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=yavg.txt -f null -"
pull yavg.txt
measure excerpt.mp4 original

run() {  # name, detection filter prefix ("" or "filter,"), flashfix yes/no
  local name=$1 pre=$2 fix=$3
  echo "== $name $(date +%T)"
  local t0; t0=$(date +%s)
  c "ffmpeg -v error -i excerpt.mp4 -vf ${pre}vidstabdetect=$DET:result=$name.trf -f null -"
  if [ "$fix" = yes ]; then
    pull "$name.trf"
    echo "flash frames blanked: $(python3 -I "$HERE/flashfix.py" "$OUT/$name.trf" "$OUT/yavg.txt" "$OUT/$name.fixed.trf" $THR)"
    push "$OUT/$name.fixed.trf" "$name.trf"
    rm -f "$OUT/$name.trf" "$OUT/$name.fixed.trf"
  fi
  encode "$name"
  c "rm $name.trf"
  echo "$name $(( $(date +%s) - t0 ))" >> "$OUT/times.txt"
  measure "$name.mp4" "$name"
}
: > "$OUT/times.txt"
run v0-shaky1          ""                      no
run v1-deflicker5      "deflicker=size=5,"     no
run v2-deflicker15     "deflicker=size=15,"    no
run v3-flashblank      ""                      yes
run v4-deflicker5-blank "deflicker=size=5,"    yes
run v5-normalize       "normalize=smoothing=0:independence=0," no
echo "== done $(date +%T)"

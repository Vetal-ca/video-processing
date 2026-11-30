#!/usr/bin/env bash
# vidstab through the strobes: lit frames get the motion of the nearest unlit frame. Output: /mnt/e/03/deshake-test2
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); OUT="$HERE/out"
IMG=vetalca/ffmpeg:9.1
NV="-preset p7 -tune hq -rc vbr -b:v 0 -multipass fullres -spatial-aq 1 -temporal-aq 1"
c() {
  docker run --rm -i --volume /mnt/e/03:/w -w /w/deshake-test2 --user 1000:1000 \
    --device /dev/dxg --volume /usr/lib/wsl:/usr/lib/wsl:ro --entrypoint /bin/sh "$IMG" -c "$1"
}
run() {  # name, trf, smoothing
  echo "== $1"
  c "cat > $1.trf" < "$OUT/$2"
  c "ffmpeg -v error -i excerpt.mp4 -vf vidstabtransform=input=$1.trf:debug=1 -f null - && cat global_motions.trf && rm global_motions.trf" > "$OUT/$1_gm.trf"
  c "ffmpeg -v error -y -hwaccel cuda -i excerpt.mp4 -vf \"vidstabtransform=input=$1.trf:smoothing=$3:zoom=0,unsharp=5:5:0.8:3:3:0.4\" \
     -c:v av1_nvenc $NV -cq 36 -pix_fmt p010le -c:a aac -b:a 128k -movflags +faststart $1.mp4 && rm $1.trf"
}
run f1-copy-smooth30  f-copy3.trf  30
run f2-copy-smooth15  f-copy3.trf  15
run f3-blank-smooth30 f-blank3.trf 30
echo "== 4-up"
c "ffmpeg -v error -y -i excerpt.mp4 -i f1-copy-smooth30.mp4 -i f2-copy-smooth15.mp4 -i f3-blank-smooth30.mp4 -filter_complex \
   \"[0:v]scale=1920:-2[a];[1:v]scale=1920:-2[b];[2:v]scale=1920:-2[c];[3:v]scale=1920:-2[d];[a][b][c][d]xstack=inputs=4:layout=0_0|w0_0|0_h0|w0_h0[v]\" \
   -map [v] -map 0:a -c:v av1_nvenc $NV -cq 36 -pix_fmt p010le -c:a aac -b:a 128k -movflags +faststart compare-4up-f.mp4"
echo "== done"

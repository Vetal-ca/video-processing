#!/usr/bin/env bash
# vidstab with strobe sections left as filmed, C0172.mp4 1:10-1:25. Output: /mnt/e/03/deshake-test2
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
OUT="$HERE/out"; mkdir -p "$OUT"
IMG=vetalca/ffmpeg:9.1
DET="shakiness=9:accuracy=15"                                   # shaky1 detection
NV="-preset p7 -tune hq -rc vbr -b:v 0 -multipass fullres -spatial-aq 1 -temporal-aq 1"

c() {
  docker run --rm -i --volume /mnt/e/03:/w -w /w/deshake-test2 --user 1000:1000 \
    --device /dev/dxg --volume /usr/lib/wsl:/usr/lib/wsl:ro --entrypoint /bin/sh "$IMG" -c "$1"
}
docker run --rm --volume /mnt/e/03:/w -w /w --user 1000:1000 --entrypoint mkdir "$IMG" -p deshake-test2
c "cp ../deshake-test1/excerpt.mp4 . && ffmpeg -v error -i excerpt.mp4 -vf vidstabdetect=$DET:result=raw.trf -f null -"
c "cat raw.trf" > "$OUT/raw.trf"

run() {  # name, threshold, pad seconds, smoothing, singles yes|no
  local name=$1
  echo "== $name: strobe sections $(python3 -I "$HERE/sectionfix.py" "$OUT/raw.trf" "$HERE/../ds1/out/yavg.txt" "$OUT/$name.trf" "$2" "$3" "$5") s of the excerpt"
  c "cat > $name.trf" < "$OUT/$name.trf"
  c "ffmpeg -v error -y -hwaccel cuda -i excerpt.mp4 -vf \"vidstabtransform=input=$name.trf:smoothing=$4:zoom=0,unsharp=5:5:0.8:3:3:0.4\" \
     -c:v av1_nvenc $NV -cq 36 -pix_fmt p010le -c:a aac -b:a 128k -movflags +faststart $name.mp4 && rm $name.trf"
}
run s1-pad05        6 0.5 30 no
run s2-pad10        6 1.0 30 no
run s3-pad05-smooth15 6 0.5 15 no
run s4-pad05-singles 6 0.5 30 yes
c "rm raw.trf"

echo "== 4-up"
c "ffmpeg -v error -y -i excerpt.mp4 -i s1-pad05.mp4 -i s4-pad05-singles.mp4 -i s3-pad05-smooth15.mp4 -filter_complex \
   \"[0:v]scale=1920:-2[a];[1:v]scale=1920:-2[b];[2:v]scale=1920:-2[c];[3:v]scale=1920:-2[d];[a][b][c][d]xstack=inputs=4:layout=0_0|w0_0|0_h0|w0_h0[v]\" \
   -map [v] -map 0:a -c:v av1_nvenc $NV -cq 36 -pix_fmt p010le -c:a aac -b:a 128k -movflags +faststart compare-4up.mp4"
echo "== done"

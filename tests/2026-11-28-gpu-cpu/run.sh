#!/usr/bin/env bash
set -euo pipefail
TESTS=$1 OUT=$2
IMG=vetalca/ffmpeg:9.1
G=(--device /dev/dxg --volume /usr/lib/wsl:/usr/lib/wsl:ro)
V=(--volume /mnt/e/03:/tmp -w /tmp)
docker run --rm "${V[@]}" --entrypoint mkdir $IMG -p compare
while IFS='|' read -r k inopts opts dst; do
  echo "== $k $(date +%T)"
  docker run -d --name "nvsmi-$k" "${G[@]}" --entrypoint /usr/lib/wsl/lib/nvidia-smi $IMG \
    --query-gpu=utilization.gpu,utilization.encoder,utilization.decoder,memory.used --format=csv,noheader,nounits -lms 1000 >/dev/null
  docker run -d --name "enc-$k" "${V[@]}" --user 1000:1000 "${G[@]}" --entrypoint ffmpeg $IMG \
    -hide_banner -nostats -benchmark -y $inopts -i test-file.mp4 $opts -b:a 128k -max_muxing_queue_size 9999 "compare/$dst" >/dev/null
  : > "$OUT/cpu-$k.txt"
  while [ "$(docker inspect -f '{{.State.Running}}' enc-$k)" = true ]; do
    docker stats --no-stream --format '{{.CPUPerc}}' enc-$k >> "$OUT/cpu-$k.txt" 2>/dev/null || true
  done
  docker logs enc-$k > "$OUT/log-$k.txt" 2>&1
  echo "exit $(docker inspect -f '{{.State.ExitCode}}' enc-$k)"; grep 'bench: utime' "$OUT/log-$k.txt" || tail -3 "$OUT/log-$k.txt"
  docker rm enc-$k >/dev/null
  docker logs nvsmi-$k > "$OUT/gpu-$k.txt" 2>&1; docker rm -f nvsmi-$k >/dev/null
done < "$TESTS"
echo "== quality $(date +%T)"
while IFS='|' read -r k inopts opts dst; do
  docker run --rm "${V[@]}" --entrypoint ffmpeg $IMG -hide_banner -nostats -i "compare/$dst" -i test-file.mp4 -lavfi \
    "[0:v]format=yuv420p,split=3[d1][d2][d3];[1:v]split=3[r1][r2][r3];[d1][r1]ssim;[d2][r2]psnr;[d3][r3]xpsnr" -f null - \
    > "$OUT/q-$k.txt" 2>&1
  echo "$k: $(grep -oE 'SSIM Y:[0-9.]+|PSNR y:[0-9.]+|XPSNR  y: [0-9.]+' "$OUT/q-$k.txt" | tr '\n' ' ')"
done < "$TESTS"
docker run --rm "${V[@]}" --entrypoint /bin/sh $IMG -c 'ls -l compare/' > "$OUT/sizes.txt"
echo "== done $(date +%T)"

# GPU and CPU encodes, 2026-11-28

Size, quality, time and load of h265 and AV1 encodes of one clip, on the CPU and on the
GPU (NVENC). The result is the `--gpu` defaults in `process-video.sh`: AV1 `-cq 36`, h265 `-cq 28`, decode on
the GPU.

Open `report.html` in a browser for the chart and the ranked table. Raw numbers are in
`results.csv`.

## Setup

- Source: `E:\03\test-file.mp4`, H.264 1920x1080 25 fps, 5:17, 7.8 Mbit/s, 314 MB.
- Image `vetalca/ffmpeg:9.1`, WSL2, RTX 5060 Ti, Ryzen 7 3700X (8 cores, 16 threads).
- Every encode ran alone, with the audio as in `process-video.sh` (128 kbit/s).
- CPU load: `docker stats` of the encode container, in threads (16 = the whole CPU).
- GPU load: `nvidia-smi` once a second (GPU, NVENC and NVDEC utilization).
- Quality: ffmpeg `ssim`, `psnr` and `xpsnr` filters, encode against source, Y channel.
  The image has no libvmaf.

## Results

Sorted by XPSNR.

| Test | Size, MB | Time, s | CPU threads | XPSNR | SSIM | PSNR |
|---|---|---|---|---|---|---|
| h265 GPU cq 24 (old `h265 --gpu`) | 265.9 | 51 | 2.3 | 34.75 | 0.9676 | 35.48 |
| AV1 GPU cq 30 (old `av1 --gpu`) | 188.1 | 35 | 3.6 | 34.38 | 0.9663 | 35.43 |
| h265 GPU cq 28 (`h265 --gpu` decodes on the GPU) | 148.3 | 50 | 2.4 | 33.96 | 0.9640 | 35.31 |
| AV1 GPU cq 34 | 123.3 | 36 | 3.6 | 33.82 | 0.9637 | 35.31 |
| x265 crf 22, `pools=16` (`h265`) | 162.4 | 258 | 11.9 | 33.72 | 0.9652 | 35.36 |
| AV1 GPU full pipeline, lookahead, cq 36 | 112.1 | 62 | 0.5 | 33.69 | 0.9637 | 35.32 |
| **AV1 GPU full pipeline cq 36 (`av1 --gpu`)** | **100.3** | **31** | **0.6** | **33.52** | **0.9620** | **35.23** |
| AV1 GPU cq 36 | 100.3 | 33 | 3.7 | 33.52 | 0.9620 | 35.23 |
| h265 GPU cq 30 | 109.4 | 50 | 2.3 | 33.50 | 0.9615 | 35.19 |
| SVT-AV1 crf 30 preset 6 (`av1`) | 109.3 | 215 | 12.6 | 33.25 | 0.9646 | 35.34 |
| AV1 GPU cq 38 | 81.9 | 34 | 3.7 | 33.20 | 0.9601 | 35.14 |

"GPU" decodes on the CPU, as the old `--gpu` did. "Full pipeline" decodes on the GPU and keeps
the frames in GPU memory: `-hwaccel cuda -hwaccel_output_format cuda`, and `-highbitdepth 1`
in place of `-pix_fmt p010le`.

## Findings

- `av1 --gpu` gives about the size and quality of SVT-AV1, 7 times faster, and leaves the CPU free.
  SSIM and PSNR are a little lower than SVT-AV1, XPSNR is higher.
- The old `--gpu` defaults kept more data than needed: `-cq 24` gave 85% of the source size
  for h265, `-cq 30` gave 60% for AV1.
- Full pipeline against GPU encode with CPU decode, same cq: the same file size and
  quality, CPU 0.6 threads instead of 3.7.
- Lookahead (`-rc-lookahead 32 -lookahead_level 3`) at cq 36: SSIM 0.964 instead of 0.962,
  a 12% larger file, twice the time.
- GPU decode with SVT-AV1 gives a byte-identical file in the same time. Decoding is a small
  part of the cost, and one encoder cannot be split between CPU and GPU.
- x265 in WSL: WSL has no NUMA nodes in `/sys/devices/system/node`, so x265 creates no
  thread pool and uses under 2 threads (1042 s). `-x265-params pools=16` fixes it: 258 s,
  the same size and quality. `pools=+` and `pools=*` do not help. `process-video.sh` passes
  `pools=$(nproc)`.
- SVT-AV1 is high on SSIM and PSNR and low on XPSNR. Its default tuning targets PSNR, which
  is the likely reason.

## Second clip: C0172.mp4, 2026-11-29

Sony camera file, H.264 1920x1080 50 fps, 50 Mbit/s, 2:15, 872 MB, PCM audio. The same
tests except `h265-cpu` without `pools` and `av1-cpu-hwdec`, which gave nothing new on the
first clip. Rows in `results.csv` with `clip=C0172`; `report.html` switches between the clips.

| Test | Size, MB | Time, s | CPU threads | XPSNR | SSIM | PSNR |
|---|---|---|---|---|---|---|
| h265 GPU cq 24 (old `h265 --gpu`) | 229.7 | 43 | 3.4 | 39.04 | 0.9834 | 45.27 |
| AV1 GPU cq 30 (old `av1 --gpu`) | 155.7 | 31 | 5.1 | 38.57 | 0.9824 | 45.03 |
| AV1 GPU cq 34 | 99.5 | 31 | 5.4 | 38.08 | 0.9812 | 44.19 |
| h265 GPU cq 28 (`h265 --gpu`) | 121.0 | 43 | 3.5 | 38.08 | 0.9813 | 44.05 |
| AV1 GPU cq 36 | 81.0 | 31 | 5.1 | 37.84 | 0.9806 | 43.74 |
| **AV1 GPU full pipeline cq 36 (`av1 --gpu`)** | **80.9** | **26** | **0.7** | **37.84** | **0.9806** | **43.74** |
| AV1 GPU full pipeline, lookahead, cq 36 | 88.3 | 49 | 0.5 | 37.82 | 0.9808 | 44.31 |
| h265 GPU cq 30 | 88.3 | 43 | 3.4 | 37.68 | 0.9804 | 43.37 |
| AV1 GPU cq 38 | 66.5 | 31 | 5.2 | 37.58 | 0.9799 | 43.26 |
| SVT-AV1 crf 30 preset 6 (`av1`) | 77.2 | 190 | 11.2 | 36.66 | 0.9821 | 44.32 |
| x265 crf 22, `pools=16` (`h265`) | 77.5 | 196 | 11.7 | 36.42 | 0.9803 | 43.46 |

- `av1 --gpu` matches the first clip: within 5% of SVT-AV1's size, 7 times faster, CPU almost
  idle, XPSNR higher, SSIM and PSNR slightly lower.
- h265 GPU cq 28 is larger than x265 here (121 MB against 78 MB); on the first clip it was
  smaller. On a high-bitrate source, cq 30 is the closer match.
- Lookahead again costs twice the time for SSIM +0.0002.

## Quality metrics

Each metric compares every frame of the encode with the same source frame, on brightness
(Y), averaged over the video. Higher is better.

- PSNR (Peak Signal-to-Noise Ratio, dB): the average pixel difference from the source. An
  error in a flat sky counts the same as one in busy foliage, where nobody sees it. Each
  +1 dB is about 20% less error.
- SSIM (Structural Similarity, 0 to 1): compares local brightness, contrast and structure
  (edges, texture) in small blocks. It is closer to what the eye notices than PSNR. 1.0 is
  identical. 0.95 to 0.97 is good quality with differences seen only in a close comparison.
- XPSNR (extended perceptually weighted PSNR, dB): PSNR where each error is weighted by how
  visible it is. Errors in detail and motion count less, errors in flat, still areas
  (banding, blocking) count more. It matches viewer ratings better than PSNR. Compare it
  only with other XPSNR values.

For these files, 0.5 dB XPSNR or 0.003 SSIM is hard to see in normal viewing.

## Run again

`run.sh` runs each line of `tests.txt` (`name|input options|output options|file`), then the
quality filters. Run it in WSL, with the source in `/mnt/e/03/test-file.mp4`:

```bash
mkdir -p out
./run.sh tests.txt out
```

Output files go to `/mnt/e/03/compare`; logs, CPU and GPU samples to `out`. All 13 tests and
the quality step take about 50 minutes, most of it x265 and SVT-AV1.

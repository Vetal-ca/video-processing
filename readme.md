# Video Batch Compressor

This is a small Bash helper that generates and runs a per-directory batch script (inside a Docker `ffmpeg` container) to:

- Re-encode videos to **H.265 (HEVC)** or **AV1**, on the CPU or on an NVIDIA GPU (NVENC)
- Optionally **rescale**, **deinterlace**, **VR-to-normal** convert, and **deshake**
- Log work into `compression.log` in the target directory
- Re-encode a whole folder tree of H.265 files to AV1 with `av1-tree.sh`

The main entrypoint is the Bash script (e.g. `process-video.sh`), which builds a `batch.sh` in the target directory from `batch_template.sh` and runs it inside Docker.

## Requirements

- Bash
- Docker
- `yq` and `jq` (for deshake profiles)
- `vetalca/ffmpeg:9.1` image (pulled automatically on first run, built from `dockerfiles/ffmpeg`)
- For `--gpu`: WSL2 with the Windows NVIDIA driver, NVENC with AV1 needs an RTX 40 series or newer. No NVIDIA Container Toolkit is needed
- `deshake.yaml` next to the main script if you use `--deshake`

## CLI Options

Short and long options are equivalent.

- `-d, --dir <path>`  
  Directory containing the video files to process.  
  **Required.**

- `-s, --select '<pattern>'`  
  Glob pattern of files to process within the directory.  
  Default: `*.mp4`  
  Examples: `"*.mp4"`, `"*.mkv"`.

- `-r, --rescale <width>`  
  Rescale using FFmpeg `scale=min(width,iw):-1` with `lanczos` filter.  
  Example: `-r 1920` (rescale to max width 1920, keep aspect ratio).

- `-i, --deinterlace`  
  Enable deinterlacing using `nnedi=weights=/data/nnedi3_weights.bin`.

- `-v, --vf`  
  Apply VR-to-normal "lens fix" filter chain:  
  `crop=iw/2:ih:0:0,lenscorrection=k1=0.18:k2=0.03:i=bilinear,scale=1920:1080`.

- `--deshake <profile>`  
  Enable two-pass deshake using vidstab.  
  The `<profile>` name is looked up in `deshake.yaml` in the same directory as the script.  
  `deshake.yaml` must define:

  ```yaml
  profiles:
    handheld:
      detection_phase: "shakiness=10:accuracy=15"
      processing_phase: "smoothing=30:zoom=0"
      flash_threshold: 3   # optional
  ```

  With `flash_threshold`, phase 1 also records each frame's mean luma (`signalstats`).
  `flashfill.awk` then gives every frame lit by a flash the motion of the nearest dark
  frame. A frame is lit when it is more than the threshold (0-255) brighter than the
  darkest frame within 10 frames on each side, or than the previous frame. A flash
  changes every contrast point at once, and vidstab reads it as a jump or a rotation.
  `flashfill.awk` must be next to the main script; it is copied into `batch.sh`.

  Profiles:

  - `shaky1`: handheld, general use.
  - `concert-strobe`: `shaky1` plus `flash_threshold: 3`, for handheld concert footage
    with strobes and flashing lights. On footage without flashes it gives the same result
    as `shaky1`. See `tests/2026-11-29-deshake-strobe`.

- `-e, --encoding <h265|av1>`
  Select output codec and container.
  Default: h265.

    - h265
      - Video: libx265 -crf 22 -x265-params pools=<CPU count>
        (in WSL x265 finds no NUMA nodes and creates no thread pool without a count)
      - Audio: aac -b:a 128k
      - Extension: .h265.mp4

    - av1
      - Video: libsvtav1 -crf 30 -preset 6
      - Audio: aac -b:a 128k
      - Extension: .av1.mp4

- `-g, --gpu`
  Encode on the NVIDIA GPU: `hevc_nvenc -cq 28` or `av1_nvenc -cq 36`, preset p7, 10-bit.
  About the size and quality of libx265 and libsvtav1, see `tests/2026-11-28-gpu-cpu`.
  Same audio and extensions. Decoding runs on the GPU too (`-hwaccel cuda`). Without
  rescale, deinterlace, VR or deshake the frames stay in GPU memory; with them, the
  filters run on the CPU.
  On an RTX 5060 Ti (1080p): AV1 7x faster than libsvtav1, h265 5x faster than libx265.
  The container gets `--device /dev/dxg --volume /usr/lib/wsl:/usr/lib/wsl:ro`.

  Check the GPU is visible:

  ```bash
  docker run --rm --device /dev/dxg --volume /usr/lib/wsl:/usr/lib/wsl:ro --entrypoint /usr/lib/wsl/lib/nvidia-smi vetalca/ffmpeg:9.1
  ```


- `-a, --audio <aac|copy>`
  Default `aac`: re-encode the audio at 128k. `copy`: keep the source audio as it is.

- `--wait`
  Run the container in the foreground and exit with the batch's status. Without it the
  container runs detached and the script returns at once.

- `--resume`
  Allow an existing `compression.log` in the directory, and append to it.

## Output Files

For each `input.ext` the script produces:

- H.265: `input.h265.mp4`
- AV1: `input.av1.mp4`

Both are mp4 with the index at the start (`-movflags +faststart`), so playback starts before the whole file loads.

A log file is created in the target directory:

- `compression.log`, each processed file is logged there.

If `compression.log` already exists in the directory **before** you run the tool, it will exit to avoid accidental re-runs on the same folder, unless you pass `--resume`.

A file whose output already exists is skipped and logged as `Skipped`. ffmpeg writes to `<output>.part` and renames it when done, so a stopped run leaves no output that looks finished.

## Basic Usage Examples

### 1. Default H.265 re-encode of all `.mp4` in a directory

```bash
./process-video.sh --dir /path/to/videos
```


### 2. Explicit H.265, custom selection

Process only `.mkv` files:

```bash
./process-video.sh --dir /path/to/videos --select "*.mkv" --encoding h265
```

### 3. AV1 high-quality re-encode (time no issue)

```bash
./process-video.sh --dir /path/to/videos --encoding av1
```


### 4. Rescale to 1920 width and encode to H.265

```bash
./process-video.sh --dir /path/to/videos --rescale 1920 --encoding h265
```

### 5. Deinterlace, deshake with profile `handheld`, AV1

```bash
./process-video.sh --dir /path/to/videos --deinterlace --deshake handheld --encoding av1
```

### 6. Handheld concert with strobes, AV1 on the GPU

```bash
./process-video.sh --dir /path/to/videos --deshake concert-strobe --encoding av1 --gpu
```

### 7. AV1 on the GPU

```bash
./process-video.sh --dir /path/to/videos --encoding av1 --gpu
```

### 8. VR video to normal perspective, H.265

```bash
./process-video.sh --dir /path/to/vr_videos --vf --encoding h265
```

### 9. A folder tree of H.265 files to AV1

```bash
./av1-tree.sh /path/to/videos
```

`av1-tree.sh` finds every file ending in `h265.mp4` under the folder, at any depth, and
re-encodes it to AV1 on the GPU with the audio copied: `x.h265.mp4` becomes
`x.h265.av1.mp4`, with no deshake or other filtering (it refuses `--deshake`). A file that already has its `.av1.mp4` is skipped. It runs
`process-video.sh --select '*h265.mp4' --encoding av1 --gpu --audio copy --wait --resume`
in one folder at a time, so the GPU encodes one file at a time. Extra options after the
folder go to `process-video.sh`, for example `--rescale 1920`.

At the end it lists the skipped files, and the files it could not encode. The batch stops at
the first error in a folder, so the files after it in that folder are also listed. Their
folder's `compression.log` has the details. The exit status is 1 when a file was not
encoded. Running it again encodes only what is still missing.

Sources that tag YUV video with the RGB (`gbr`) color matrix, which ffmpeg shows as
`yuv420p(tv, gbr/reserved/reserved)`, are refused by NVENC with "invalid color
configuration". The batch retags those as BT.709 in the bitstream before decoding and
logs `Color tags: ... retagged as BT.709`. A file that fails is logged as `Failed:` and the
batch goes on with the next one.

### How It Works (Short Overview)

1. The main script parses CLI options and validates required parameters.
2. It reads batch_template.sh, replaces %%...%% placeholders with the chosen options (codec, filters, etc.), and writes a generated batch.sh into the target directory.
3. It runs batch.sh inside a Docker container (vetalca/ffmpeg:9.1) with the directory mounted.

`--dir` must be a path the Docker daemon sees. Run the script in WSL itself. Inside build-env, `/projects` is a different host path.
4. batch.sh loops over the selected files, runs ffmpeg, logs progress to compression.log, and deletes itself when done.

batch_template.sh is intentionally kept non-executable; it is a template to copy.

### 10. Keep the smaller file of each pair: plan, review, apply

```bash
./av1-prune.sh --plan --dest /path/to/videos > plan.json                    # one folder
./av1-prune.sh --plan --dest /mnt/e/copy --src /mnt/d/videos > plan.json   # encoded on a copy
# review plan.json; set "delete" to "none" for anything to keep as is
./av1-prune.sh --apply plan.json
```

After `av1-tree.sh`: `--plan` pairs every `*.av1.mp4` under `--dest` (`--dst` works too)
with its source in the same relative folder under `--src` (default: the same folder), and
writes a JSON plan to stdout, with a short summary on stderr. Nothing is deleted.

A source is a file ending in `.mp4` but not `.av1.mp4`. Names are compared without the
extension and without a codec tag (`.h265`, `.h264`, `.hevc`, `.x265`, `.x264`, `.avc`), so
a file renamed along the way still pairs: `some-file.mp4` with `some-file.h265.av1.mp4`.
The exact name (`x.av1.mp4` with `x.mp4`) wins; otherwise there must be exactly one such
file, or the AV1 file goes to `ambiguous` with its candidates and is not paired. `match`
in each item says which rule paired it.

Each item has `source`, `destination` (the AV1 file), `delete` and, for review, `reason`,
`match`, both sizes, `ratio` (AV1 / source), `gain_percent` and both durations:

- `"delete": "src"`: the AV1 file is at least 5 % smaller (`--min-gain <percent>`)
- `"delete": "dst"`: a smaller gain, or the AV1 file is bigger
- `"delete": "none"`: durations differ by more than a second (the encode may be cut short),
  or the copy of the source in dest differs from the original; both stay

With `--src`, a copy of the source in dest (`copy` in the item: the same name as in src, or
else the one mp4 sharing the name) is a duplicate
and goes along with whichever file goes, so moving the copy over the originals afterwards
does not bring a deleted source back. A copy already pruned on its own works too.

`untouched` lists, per folder, the files no pair covers: `not_mp4`, `mp4_without_av1`,
`av1_without_source` and `compression_logs`.

`--apply` reads only `source`, `destination`, `copy`, `delete` and the sizes. It skips an
item when the file to delete is gone or no longer has the planned size, or the file to keep
is missing or changed, and exits 1 if it skipped any.

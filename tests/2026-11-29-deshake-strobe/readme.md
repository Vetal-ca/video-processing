# Deshake with strobes: C0172.mp4, 2026-11-29

Handheld 1080p 50 fps concert clip (Sony HDR camera), strobes at about 7 Hz from 1:17.
Excerpt 1:10-1:25 (`-ss 70 -t 15`, stream copy). Encode: `av1_nvenc` cq 36, AAC.
The variants were judged by eye on 4-up comparisons. Shake measured with vidstab is
wrong on strobe frames for the same reason the stabilization is.

## Cause

Each flash lights 2-3 frames. vidstab finds false motion on those frames, up to 40 px and
1.4 degrees, because every contrast point changes at once. The dark frames between
flashes have clean motion, mostly under 1 px a frame. A single flash at 1:10.7 gave a
false 1.2 degree rotation.

## Variants

| Variant | Script | Result |
|---|---|---|
| `shaky1` | `run-1-prefilters.sh` | Jumps on every flash |
| `deflicker` (size 5, 15) or `normalize` before `vidstabdetect` | `run-1-prefilters.sh` | Jumps on every flash |
| Flash frames (luma step > 8) set to no motion | `run-1-prefilters.sh`, `flashfix.py` | Smaller jumps, still there |
| Whole strobe sections set to no motion, pad 0.5 s or 1 s, smoothing 30 or 15 | `run-2-sections.sh`, `sectionfix.py` | Strobes as filmed; single flashes outside sections still jerk (1:10.7) |
| Lit frames get the motion of the nearest dark frame (threshold 3), smoothing 30 | `run-3-flashfill.sh`, `flashfill.py` | No jumps, no jerk, strobes stabilized. Chosen: profile `concert-strobe` |
| Same, smoothing 15 | `run-3-flashfill.sh` | Also good |
| Lit frames set to no motion, threshold 3 | `run-3-flashfill.sh` | Also good |

With threshold 3, 268 of 751 excerpt frames count as lit. vidstab's motion data had 84
frames with a false jump (more than 3 px or 0.23 degrees); none are left after the fill.

`flashfill.awk` in the repository root is the same logic as `flashfill.py` and gives an
identical `.trf` on the excerpt. The scripts are kept as run: the clip in `/mnt/e/03` on the
Docker host, intermediate files in `out/` and `../ds1/out/` next to them.

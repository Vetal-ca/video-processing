"""Blank the local motions of flash frames in a vidstabdetect .trf file.

Usage: flashfix.py <in.trf> <yavg.txt> <out.trf> <threshold>
A frame is a flash frame when its mean luma differs from the previous frame by more than
<threshold> (0-255 scale). Its line becomes "Frame N (List 0 [])", which vidstabtransform
reads as no motion for that frame. Prints the number of frames blanked.
"""
import re
import sys

src, yavg_path, dst, thr = sys.argv[1], sys.argv[2], sys.argv[3], float(sys.argv[4])
y = [float(l.split("=", 1)[1]) for l in open(yavg_path) if l.startswith("lavfi.signalstats.YAVG=")]
flash = {i + 1 for i in range(1, len(y)) if abs(y[i] - y[i - 1]) > thr}  # trf frames start at 1

pat = re.compile(r"^Frame (\d+) \(")
n = 0
with open(src) as fi, open(dst, "w") as fo:
    for line in fi:
        m = pat.match(line)
        if m and int(m.group(1)) in flash:
            fo.write(f"Frame {m.group(1)} (List 0 [])\n")
            n += 1
        else:
            fo.write(line)
print(n)

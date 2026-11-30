"""Replace the motion of strobe-lit frames in a vidstabdetect .trf file.

Usage: flashfill.py <in.trf> <yavg.txt> <out.trf> <threshold> <copy|blank>
A frame is lit when its mean luma is more than <threshold> (0-255) above the darkest frame
within +-10 frames, or differs from the previous frame by more than <threshold>.
copy: a lit frame takes the local motions of the nearest unlit frame (real motion kept).
blank: a lit frame gets "List 0 []" (no motion).
Prints the number of lit frames and the total number of frames.
"""
import re
import sys

src, yavg_path, dst, mode = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[5]
thr = float(sys.argv[4])
y = [float(l.split("=", 1)[1]) for l in open(yavg_path) if l.startswith("lavfi.signalstats.YAVG=")]
lit = set()
for i in range(len(y)):
    base = min(y[max(0, i - 10):i + 11])
    if y[i] - base > thr or (i and abs(y[i] - y[i - 1]) > thr):
        lit.add(i + 1)  # trf frames start at 1

pat = re.compile(r"^Frame (\d+) (\(.*)$")
lines = open(src).read().splitlines()
body = {int(m.group(1)): m.group(2) for m in map(pat.match, lines) if m}
clean = sorted(set(body) - lit)


def nearest(n):
    return min(clean, key=lambda c: (abs(c - n), c))


with open(dst, "w") as fo:
    for line in lines:
        m = pat.match(line)
        if m and int(m.group(1)) in lit:
            n = int(m.group(1))
            line = f"Frame {n} " + (body[nearest(n)] if mode == "copy" else "(List 0 [])")
        fo.write(line + "\n")
print(len(lit), len(body))

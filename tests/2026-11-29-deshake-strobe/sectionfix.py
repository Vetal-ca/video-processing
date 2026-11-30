"""Blank whole strobe sections in a vidstabdetect .trf file.

Usage: sectionfix.py <in.trf> <yavg.txt> <out.trf> <threshold> <pad_s> <singles yes|no> [fps]
A flash frame changes mean luma by more than <threshold> (0-255) from the previous frame.
Flash frames less than 1 s apart form a section; sections with fewer than 3 flashes are
dropped. Each section grows by <pad_s> on both sides, and its frames become
"Frame N (List 0 [])" (no motion), so vidstabtransform leaves them as filmed.
With <singles> yes, single flash frames outside sections are blanked too.
Prints the sections in seconds and the number of single flash frames blanked.
"""
import re
import sys

src, yavg_path, dst = sys.argv[1:4]
thr, pad, singles = float(sys.argv[4]), float(sys.argv[5]), sys.argv[6] == "yes"
fps = float(sys.argv[7]) if len(sys.argv) > 7 else 50.0
y = [float(l.split("=", 1)[1]) for l in open(yavg_path) if l.startswith("lavfi.signalstats.YAVG=")]
flashes = [i for i in range(1, len(y)) if abs(y[i] - y[i - 1]) > thr]

sections = []
for f in flashes:
    if sections and f - sections[-1][1] <= fps:
        sections[-1][1] = f
        sections[-1][2] += 1
    else:
        sections.append([f, f, 1])
p = round(pad * fps)
blank = set()
for a, b, n in sections:
    if n >= 3:
        blank.update(range(max(0, a - p) + 1, b + p + 2))  # trf frames start at 1
in_sections = len(blank)
if singles:
    blank.update(f + 1 for f in flashes)

pat = re.compile(r"^Frame (\d+) \(")
with open(src) as fi, open(dst, "w") as fo:
    for line in fi:
        m = pat.match(line)
        fo.write(f"Frame {m.group(1)} (List 0 [])\n" if m and int(m.group(1)) in blank else line)
print(" ".join(f"{max(0, a - p) / fps:.1f}-{(b + p) / fps:.1f}" for a, b, n in sections if n >= 3), f"+{len(blank) - in_sections} single")

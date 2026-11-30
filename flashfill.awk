# Replace the motion of strobe-lit frames in a vidstabdetect .trf file.
# Usage: awk -v thr=3 -f flashfill.awk <yavg file> <trf file> > <new trf file>
# yavg file: signalstats YAVG lines ("lavfi.signalstats.YAVG=43.7"), one per frame.
# A frame is lit when its mean luma is more than thr (0-255) above the darkest frame within
# +-10 frames, or differs from the previous frame by more than thr. A lit frame takes the
# local motions of the nearest unlit frame (the earlier one on a tie): flashes move every
# contrast point at once and vidstab reads that as a jump or a rotation.
FNR == NR {
  if (sub(/^lavfi\.signalstats\.YAVG=/, "")) y[n++] = $0 + 0
  next
}
FNR == 1 {
  for (i = 0; i < n; i++) {
    base = y[i]
    for (j = (i > 10 ? i - 10 : 0); j <= i + 10 && j < n; j++) if (y[j] < base) base = y[j]
    if (y[i] - base > thr || (i > 0 && (y[i] - y[i - 1] > thr || y[i - 1] - y[i] > thr))) lit[i + 1] = 1
  }
}
{ line[FNR] = $0; last = FNR }
/^Frame [0-9]+ \(/ { f = $2 + 0; frame[FNR] = f; body[f] = substr($0, index($0, "(")) }
END {
  for (k = 1; k <= last; k++) {
    if (!(k in frame) || !(frame[k] in lit)) { print line[k]; continue }
    f = frame[k]
    for (d = 1; ; d++) {
      if ((f - d) in body && !((f - d) in lit)) { src = f - d; break }
      if ((f + d) in body && !((f + d) in lit)) { src = f + d; break }
      if (d > 100000) { src = -1; break }
    }
    print (src < 0 ? line[k] : "Frame " f " " body[src])
  }
}

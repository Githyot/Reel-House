#!/usr/bin/env python3
# Converts KanjiVG (a clone of https://github.com/KanjiVG/kanjivg) into assets/strokes/kanjivg.txt.gz for the
# writing practice (src/strokes.rs): python3 tools/kanjivg-convert.py <kanjivg>/kanji assets/strokes/kanjivg.txt.gz
import os, re, sys, gzip
src, out = sys.argv[1], sys.argv[2]
rows = []
for f in sorted(os.listdir(src)):
    if '-' in f or not f.endswith('.svg'): continue
    cp = int(f[:-4], 16)
    t = open(os.path.join(src, f), encoding='utf-8').read()
    ps = re.findall(r'<path[^>]*id="kvg:[0-9a-f]+-s(\d+)"[^>]*\sd="([^"]+)"', t)
    if not ps:
        ps = [(m[1], m[0]) for m in re.findall(r'<path[^>]*\sd="([^"]+)"[^>]*id="kvg:[0-9a-f]+-s(\d+)"', t)]
    if not ps: continue
    ps.sort(key=lambda p: int(p[0]))
    rows.append(chr(cp) + '\t' + '|'.join(re.sub(r'\s+', ' ', d.strip()) for _, d in ps))
data = ('\n'.join(rows) + '\n').encode('utf-8')
open(out, 'wb').write(gzip.compress(data, 9, mtime=0))
print(len(rows), len(data), os.path.getsize(out))

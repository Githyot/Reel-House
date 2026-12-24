# Stroke data of the writing practice

`kanjivg.txt.gz` is converted from **KanjiVG** (https://kanjivg.tagaini.net, https://github.com/KanjiVG/kanjivg),
Copyright (C) 2009-2026 Ulrich Apel and the KanjiVG contributors.

KanjiVG is released under the Creative Commons Attribution-Share Alike 3.0 licence
(https://creativecommons.org/licenses/by-sa/3.0/). The converted file is a derivative work and is distributed under
the same licence, CC BY-SA 3.0; the rest of ReelHouse keeps its own licence (GPL-3.0).

What changed from KanjiVG: only the main files (no variants such as Kaisho), and of each file only the `d` path of
every stroke in stroke order, one line per character: `<character>\t<path>|<path>|…`, gzip-compressed. Source:
KanjiVG commit 9b39713b8901dbd8ac7fc69d27935168e3e44553 (2026-11-28). Made by `tools/kanjivg-convert.py`.

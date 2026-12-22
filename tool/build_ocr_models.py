#!/usr/bin/env python3
# Copyright (c) 2026 Cave. See AUTHORS.md.
# SPDX-License-Identifier: MIT

"""Makes the text recognition models in assets/ocr from Tesseract's own.

Takes the unmodified `ara.traineddata` and `eng.traineddata` files of
https://github.com/tesseract-ocr/tessdata_fast and keeps only the parts the
app reads: the neural network, its letters and their codes. The word lists
are left out. Nothing inside the kept parts is changed.
"""
from pathlib import Path
import argparse
import hashlib
import struct

ROOT = Path(__file__).resolve().parents[1]
KEEP = {17: 'lstm', 21: 'lstm-unicharset', 22: 'lstm-recoder'}
SOURCES = {
    'ara': 'e3206d3dc87fd50c24a0fb9f01838615911d25168f4e64415244b67d2bb3e729',
    'eng': '7d4322bd2a7749724879683fc3912cb542f19906c83bcc1a52132556427170b2',
}


def strip(data: bytes) -> bytes:
    count = struct.unpack_from('<i', data)[0]
    if not 0 < count < 64:
        raise ValueError('Not a little-endian traineddata file')
    offsets = list(struct.unpack_from(f'<{count}q', data, 4))
    ends = sorted(o for o in offsets if o >= 0) + [len(data)]
    parts = {
        i: data[o:next(e for e in ends if e > o)]
        for i, o in enumerate(offsets) if i in KEEP and o >= 0
    }
    if set(parts) != set(KEEP):
        raise ValueError('The model has no neural network')
    position, table = 4 + 8 * count, []
    for i in range(count):
        table.append(position if i in parts else -1)
        position += len(parts.get(i, b''))
    head = struct.pack(f'<i{count}q', count, *table)
    return head + b''.join(parts[i] for i in sorted(parts))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path, help='Folder with the two original files')
    folder = parser.parse_args().folder
    target = ROOT / 'assets' / 'ocr'
    target.mkdir(parents=True, exist_ok=True)
    for name, expected in SOURCES.items():
        data = (folder / f'{name}.traineddata').read_bytes()
        if hashlib.sha256(data).hexdigest() != expected:
            raise SystemExit(f'{name}.traineddata is not the reviewed file')
        out = strip(data)
        (target / f'{name}.traineddata').write_bytes(out)
        print(name, len(out), hashlib.sha256(out).hexdigest())


if __name__ == '__main__':
    main()

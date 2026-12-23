#!/usr/bin/env python3
# Copyright (c) 2026 Cave. See AUTHORS.md.
# SPDX-License-Identifier: MIT

"""Fetches the translation models in assets/translation from Mozilla.

These are the released Arabic to English and English to Arabic models of
https://github.com/mozilla/translations, under the MPL 2.0. The files are kept
exactly as Mozilla publishes them; only their names are shorter. The app checks
the SHA-256 of each file when it unpacks it. They end in
.gzip because Android's build tools may unpack and rename files ending in .gz.
"""
from pathlib import Path
import gzip
import hashlib
import json
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
BASE = ('https://storage.googleapis.com/'
        'moz-fx-translations-data--303e-prod-translations-data/models/')
MODELS = {
    'ar-en': 'retrain_base-memory_X9fDxFreTOCslPKzb1CXTg',
    'en-ar': 'retrain_base-memory_G3CmhwG_TZext3cys-udHg',
}
FILES = {
    'model.bin': 'model.{pair}.intgemm.alphas.bin.gz',
    'shortlist.bin': 'lex.50.50.{pair}.s2t.bin.gz',
    'vocabulary.spm': 'vocab.{pair}.spm.gz',
}
RECORD = ROOT / 'docs/translation-models.json'


def main() -> None:
    """Refuses a file that differs from the reviewed record, if there is one."""
    reviewed = {}
    if RECORD.is_file():
        reviewed = {f['file']: f for f in json.loads(RECORD.read_text(encoding='utf-8'))['files']}
    target = ROOT / 'assets/translation'
    target.mkdir(parents=True, exist_ok=True)
    entries = []
    for language, version in MODELS.items():
        for kind, pattern in FILES.items():
            url = f'{BASE}{language}/{version}/exported/' + pattern.format(pair=language.replace('-', ''))
            with urllib.request.urlopen(url, timeout=120) as response:
                packed = response.read()
            data = gzip.decompress(packed)
            entry = {
                'file': f'{language}.{kind}.gzip', 'source': url,
                'sha256': hashlib.sha256(packed).hexdigest(),
                'unpackedBytes': len(data),
                'unpackedSha256': hashlib.sha256(data).hexdigest(),
            }
            if reviewed and reviewed.get(entry['file']) != entry:
                raise SystemExit(f'{entry["file"]} is not the reviewed file')
            (target / entry['file']).write_bytes(packed)
            entries.append(entry)
            print(entry['file'], len(packed), entry['unpackedSha256'])
    RECORD.write_text(json.dumps({'license': 'MPL-2.0', 'project': 'https://github.com/mozilla/translations',
                                  'files': entries}, indent=2) + '\n', encoding='utf-8')


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
import lzma
import shutil
import sys

DICTIONARY_BYTES = 16 * 1024 * 1024
FILTERS = [{"id": lzma.FILTER_LZMA2, "preset": 9 | lzma.PRESET_EXTREME, "dict_size": DICTIONARY_BYTES}]


def compress(source_path, target_path):
    with open(source_path, "rb") as source, lzma.open(target_path, "wb", check=lzma.CHECK_CRC64, filters=FILTERS) as target:
        shutil.copyfileobj(source, target)


def expand(source_path, target_path):
    with lzma.open(source_path, "rb", format=lzma.FORMAT_XZ) as source, open(target_path, "wb") as target:
        shutil.copyfileobj(source, target)


OPERATIONS = {"compress": compress, "expand": expand}

if len(sys.argv) != 4 or sys.argv[1] not in OPERATIONS:
    sys.exit(f"usage: {sys.argv[0]} compress|expand INPUT OUTPUT")

try:
    OPERATIONS[sys.argv[1]](sys.argv[2], sys.argv[3])
except (OSError, lzma.LZMAError) as error:
    sys.exit(f"error: cannot {sys.argv[1]} {sys.argv[2]}: {error}")

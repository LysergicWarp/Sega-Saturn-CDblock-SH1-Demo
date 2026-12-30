#!/usr/bin/env python3
"""Point a disc image's Saturn header at its disc extension.

usage:
  header.py IMAGE FILE

IMAGE is an ISO 9660 image with a Saturn header, and FILE the name of a file in its root directory
that holds an encoded disc extension, as payload.py encode makes it. The header's +0xf8 takes the
file's frame address (its sector + 150) and +0xfc its bytes, both big-endian. The CD block then loads
and runs the extension each time it accepts the disc.

examples:
  header.py scroller.iso SH1LOAD.BIN
"""

import argparse
import struct
import sys
from pathlib import Path

SECTOR = 2048
LEAD = 150
# What fits the collection area with the check value: 0x09075848 to 0x09077bff
EXTENSION_MOST = 0x23B8


class HeaderError(Exception):
    pass


def extent(image, name):
    """The first sector and the size of a file in the image's root directory."""
    volume = image[16 * SECTOR:17 * SECTOR]
    if volume[1:6] != b'CD001':
        raise HeaderError('no ISO 9660 volume descriptor')
    start, size = (struct.unpack_from('<I', volume, 156 + at)[0] for at in (2, 10))
    data = image[start * SECTOR:start * SECTOR + size]
    at = 0
    while at < len(data):
        length = data[at]
        if length == 0:
            at = (at // SECTOR + 1) * SECTOR     # records do not cross sectors
            continue
        record = data[at:at + length]
        if record[33:33 + record[32]].decode('ascii', 'replace').split(';')[0] == name:
            return tuple(struct.unpack_from('<I', record, field)[0] for field in (2, 10))
        at += length
    raise HeaderError(f'no {name} in the root directory')


def point(image, name):
    """The image with its header pointed at the file, and the file's sector and size."""
    if not image.startswith(b'SEGA SEGASATURN '):
        raise HeaderError('no Saturn header at the image\'s start')
    sector, size = extent(image, name)
    if not 16 <= size <= EXTENSION_MOST or size % 8:
        raise HeaderError(f'{name} is {size} bytes, no encoded disc extension')
    return image[:0xF8] + struct.pack('>II', sector + LEAD, size) + image[0x100:], sector, size


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('image', type=Path)
    parser.add_argument('file')
    args = parser.parse_args()
    try:
        result, sector, size = point(args.image.read_bytes(), args.file)
    except HeaderError as error:
        sys.exit(f'header.py: {error}')
    # The build container writes the image, as root on a POSIX host, so it cannot be written in
    # place: the result goes into a new file, renamed over it
    patched = args.image.with_suffix('.tmp')
    patched.write_bytes(result)
    patched.replace(args.image)
    print(f'{args.image}: {args.file} at sector {sector}, {size} bytes, as its disc extension')


if __name__ == '__main__':
    main()

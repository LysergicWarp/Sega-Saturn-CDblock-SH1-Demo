#!/usr/bin/env python3
"""Build the packages the SH-1 loads: modules for the card firmware's module slot, and extensions for
the loader.

usage:
  package.py INPUT OUTPUT
  package.py --extension INPUT OUTPUT

INPUT is a module's image, linked to run in the module slot at 0x0907c000, header first. OUTPUT is
its package: the image with its last longword the CRC-32 of the bytes before it, as zlib computes
it. The image is checked for the header's magic, "DOSM", and for the size the header gives at +8,
a multiple of 4 from 36 bytes up to the slot's 16 KB.

With --extension, INPUT is a card firmware's image, linked to run at 0x0907b000 as the expansion
loader decodes it, and OUTPUT is its package for src/loader/: 16 bytes, "DOSX", the image's bytes, its
CRC-32 and 0, then the image. The package is padded with zeros to whole sectors, so a program can put
it from where it lies. An image is up to 16,368 bytes, 8 sectors with the header.

examples:
  package.py decompress-module.bin decompress-package.bin
  package.py --extension card-firmware.bin extension.bin
"""

import argparse
import struct
import sys
import zlib

SLOT_BYTES = 0x4000
MAGIC = 0x444F534D  # "DOSM"

EXTENSION_MAGIC = 0x444F5358  # "DOSX"
EXTENSION_MOST = 0x3FF0
EXTENSION_TABLE = 0x16C  # the version, the load entry and the table
EXPANSION = 0x0907B000
SECTOR = 2048


class PackageError(Exception):
    pass


def package(image):
    """The package of a module image."""
    if len(image) < 36 or len(image) % 4:
        raise PackageError(f'a module image is a multiple of 4 bytes from 36, this is {len(image)}')
    if len(image) > SLOT_BYTES:
        raise PackageError(f'{len(image)} bytes, the slot holds {SLOT_BYTES}')
    magic, _, _, size = struct.unpack_from('>IHHI', image)
    if magic != MAGIC:
        raise PackageError(f'no module header: {magic:#010x} at +0, not {MAGIC:#010x}')
    if size != len(image):
        raise PackageError(f'the header gives {size} image bytes, the image is {len(image)}')
    return image[:-4] + struct.pack('>I', zlib.crc32(image[:-4]))


def extension(image):
    """The package of an extension's image, with the checks the loader makes."""
    image += bytes(-len(image) % 4)
    if not EXTENSION_TABLE < len(image) <= EXTENSION_MOST:
        raise PackageError(f'an extension is {EXTENSION_TABLE + 4} to {EXTENSION_MOST} bytes, this is '
                           f'{len(image)}')
    entry = struct.unpack_from('>I', image, 4)[0]
    if not image[0]:
        raise PackageError('the version byte at +0 is 0, which 93 takes for no extension')
    if entry % 2 or not EXTENSION_TABLE <= entry - EXPANSION < len(image):
        raise PackageError(f'the load entry {entry:#010x} is not in the image\'s code')
    result = struct.pack('>IIII', EXTENSION_MAGIC, len(image), zlib.crc32(image), 0) + image
    return result + bytes(-len(result) % SECTOR)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--extension', action='store_true',
                        help='package a card firmware\'s image for the loader')
    parser.add_argument('input')
    parser.add_argument('output')
    args = parser.parse_args()
    with open(args.input, 'rb') as f:
        image = f.read()
    try:
        result = extension(image) if args.extension else package(image)
    except PackageError as error:
        sys.exit(f'package.py: {error}')
    with open(args.output, 'wb') as f:
        f.write(result)
    print(f'{args.output}: {len(result)} bytes')


if __name__ == '__main__':
    main()

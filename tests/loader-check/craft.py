#!/usr/bin/env python3
"""Build the loader check: a disc whose Saturn header names the loader in src/loader/ as its disc
extension, as the scroller's does.

Run build.py first, which builds the extension that the check loads, the scroller's. It goes into
the program and onto the disc as EXT.BIN. Output: loader-check.cue and .iso beside this script.
Docker must be running.
"""

import shutil
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1]))
from build import LOADER, LOADER_FILE, SCROLLER, Failure, make, python  # noqa: E402

ISO = HERE / 'loader-check.iso'


def main():
    make(LOADER)
    (HERE / 'cd').mkdir(exist_ok=True)
    python('payload.py', 'encode', LOADER / 'build' / 'disc-loader.bin', HERE / 'cd' / LOADER_FILE)
    shutil.copyfile(SCROLLER / 'build' / 'extension.bin', HERE / 'cd' / 'EXT.BIN')
    # The image is made anew each time, as its header changes after make
    ISO.unlink(missing_ok=True)
    make(HERE)
    python('header.py', ISO, LOADER_FILE)


if __name__ == '__main__':
    try:
        main()
    except (Failure, OSError) as error:
        sys.exit(f'craft.py: {error}')

"""Check that an app/framework directory contains a complete mpv 0.42.0 closure."""
import argparse
from pathlib import Path
import re
import subprocess


def loads(binary):
    text = subprocess.check_output(['otool', '-L', str(binary)], text=True)
    return [(match[1], tuple(map(int, match[2].split('.'))))
            for match in re.finditer(r'^\s+(.+?) \(compatibility version [0-9.]+, current version ([0-9.]+)\)', text, re.M)]


def verify(frameworks):
    mpv = frameworks / 'Mpv.framework/Mpv'
    if not mpv.is_file() or not re.search(rb'mpv v?0\.42\.0\x00', mpv.read_bytes()):
        raise RuntimeError('Expected bundled mpv 0.42.0')
    pending = [mpv]
    seen = set()
    while pending:
        binary = pending.pop()
        if binary in seen:
            continue
        seen.add(binary)
        for dependency, required in loads(binary)[1:]:
            if dependency.startswith(('/System/Library/', '/usr/lib/')):
                continue
            if not dependency.startswith('@rpath/'):
                raise RuntimeError(f'Non-relocatable dependency in {binary}: {dependency}')
            target = frameworks / dependency.removeprefix('@rpath/')
            if not target.is_file():
                raise RuntimeError(f'Missing dependency in {binary}: {dependency}')
            provided = loads(target)[0][1]
            if provided < required:
                raise RuntimeError(f'Outdated dependency {target}: {provided} < {required}')
            pending.append(target)
    print(f'Verified mpv 0.42.0: {len(seen)} native libraries in {frameworks}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('frameworks', type=Path)
    verify(parser.parse_args().frameworks)

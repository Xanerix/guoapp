"""Keep mpv's optional clipboard backend disabled in the Swift-free libmpv build."""
from pathlib import Path


def apply(source: Path):
    # mpv 0.42 unconditionally adds clipboard-mac.m with Cocoa, while its
    # Clipboard implementation and generated header require optional Swift.
    clipboard = source / 'player/clipboard/clipboard-mac.m'
    clipboard.write_text('#include "config.h"\n#if HAVE_SWIFT\n' + clipboard.read_text() + '\n#endif\n')
    registry = source / 'player/clipboard/clipboard.c'
    text = registry.read_text()
    if text.count('#if HAVE_COCOA') != 1:
        raise RuntimeError('Unexpected mpv macOS clipboard registry')
    registry.write_text(text.replace('#if HAVE_COCOA', '#if HAVE_COCOA && HAVE_SWIFT'))
    for filename, expected in [('player/main.c', 4), ('input/input.c', 2)]:
        target = source / filename
        text = target.read_text()
        if text.count('#if HAVE_COCOA') != expected:
            raise RuntimeError(f'Unexpected Cocoa bridge guards in {filename}')
        target.write_text(text.replace('#if HAVE_COCOA', '#if HAVE_COCOA && HAVE_SWIFT'))

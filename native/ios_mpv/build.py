"""Compatibility entry point for the shared Apple mpv 0.42.0 toolchain."""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'darwin_mpv'))
from build import main

if __name__ == '__main__':
    sys.argv = [arg for arg in sys.argv if arg != '--from-source']
    sys.argv.extend(['--platform', 'ios'])
    main()

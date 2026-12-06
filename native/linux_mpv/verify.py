import argparse
import ctypes
from pathlib import Path
import re
import subprocess

EXPECTED_MPV_VERSION = '0.42.0'
EXPECTED_FFMPEG_VERSION = '6.1.4'
MAX_GLIBC_VERSION = (2, 35)
MAX_GLIBCXX_VERSION = (3, 4, 30)

ALLOWED_NEEDED = {
    'ld-linux-x86-64.so.2',
    'ld-linux-aarch64.so.1',
    'libc.so.6',
    'libm.so.6',
    'libdl.so.2',
    'librt.so.1',
    'libpthread.so.0',
    'libgcc_s.so.1',
    'libstdc++.so.6',
    'libz.so.1',
    'libssl.so.3',
    'libcrypto.so.3',
    'libEGL.so.1',
    'libdrm.so.2',
    'libva.so.2',
    'libva-drm.so.2',
    'libva-wayland.so.2',
    'libva-x11.so.2',
    'libwayland-client.so.0',
    'libX11.so.6',
    'libasound.so.2',
    'libpulse.so.0',
    'libfreetype.so.6',
    'libfontconfig.so.1',
    'libharfbuzz.so.0',
    'libfribidi.so.0',
}

FORBIDDEN_EXPORT_PREFIXES = (
    'av_',
    'avcodec_',
    'avformat_',
    'avfilter_',
    'avutil_',
    'sws_',
    'swr_',
    'pl_',
    'ass_',
    'dav1d_',
)


def parse_version(text: str) -> tuple[int, ...]:
    return tuple(int(part) for part in text.split('.'))


def check_needed(library: Path) -> list[str]:
    output = subprocess.check_output(['readelf', '-d', str(library)], text=True)
    needed = re.findall(r'\(NEEDED\)\s+Shared library:\s+\[([^\]]+)\]', output)
    unexpected = sorted(set(needed) - ALLOWED_NEEDED)
    if unexpected:
        raise RuntimeError(f'Unexpected NEEDED in {library}: {", ".join(unexpected)}')
    return needed


def check_exports(library: Path) -> None:
    output = subprocess.check_output(
        ['nm', '-D', '--defined-only', str(library)], text=True
    )
    leaked = []
    mpv_symbols = 0
    for line in output.splitlines():
        parts = line.split()
        if len(parts) < 3:
            continue
        symbol = parts[-1].split('@', 1)[0]
        if symbol.startswith('mpv_'):
            mpv_symbols += 1
        elif symbol.startswith(FORBIDDEN_EXPORT_PREFIXES):
            leaked.append(symbol)
    if mpv_symbols < 20:
        raise RuntimeError(f'Missing exported mpv_* symbols in {library}: {mpv_symbols}')
    if leaked:
        sample = ', '.join(sorted(leaked)[:10])
        raise RuntimeError(f'Leaked internal symbols in {library}: {sample}')


def check_symbol_versions(library: Path) -> None:
    output = subprocess.check_output(['readelf', '-V', str(library)], text=True)
    for version_text in re.findall(r'Name:\s+GLIBC_([0-9.]+)', output):
        if parse_version(version_text) > MAX_GLIBC_VERSION:
            raise RuntimeError(f'{library} requires GLIBC_{version_text} > 2.35')
    for version_text in re.findall(r'Name:\s+GLIBCXX_([0-9.]+)', output):
        if parse_version(version_text) > MAX_GLIBCXX_VERSION:
            raise RuntimeError(f'{library} requires GLIBCXX_{version_text} > 3.4.30')


def check_runtime(library: Path) -> None:
    mpv = ctypes.CDLL(str(library))
    mpv.mpv_client_api_version.restype = ctypes.c_ulong
    mpv.mpv_create.restype = ctypes.c_void_p
    mpv.mpv_set_option_string.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]
    mpv.mpv_set_option_string.restype = ctypes.c_int
    mpv.mpv_initialize.argtypes = [ctypes.c_void_p]
    mpv.mpv_initialize.restype = ctypes.c_int
    mpv.mpv_get_property_string.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
    mpv.mpv_get_property_string.restype = ctypes.c_void_p
    mpv.mpv_free.argtypes = [ctypes.c_void_p]
    mpv.mpv_terminate_destroy.argtypes = [ctypes.c_void_p]

    api_version = mpv.mpv_client_api_version()
    if (api_version >> 16) < 2:
        raise RuntimeError(f'Unexpected mpv client API version: {api_version:#x}')

    handle = mpv.mpv_create()
    if not handle:
        raise RuntimeError('mpv_create failed')
    try:
        for key, value in ((b'vo', b'null'), (b'ao', b'null'), (b'config', b'no')):
            rc = mpv.mpv_set_option_string(handle, key, value)
            if rc < 0:
                raise RuntimeError(f'mpv_set_option_string({key!r}) failed: {rc}')
        rc = mpv.mpv_initialize(handle)
        if rc < 0:
            raise RuntimeError(f'mpv_initialize failed: {rc}')

        def get_prop(name: bytes) -> str:
            ptr = mpv.mpv_get_property_string(handle, name)
            if not ptr:
                return ''
            try:
                return ctypes.cast(ptr, ctypes.c_char_p).value.decode('utf-8', 'replace')
            finally:
                mpv.mpv_free(ptr)

        mpv_version = get_prop(b'mpv-version')
        if EXPECTED_MPV_VERSION not in mpv_version:
            raise RuntimeError(f'Unexpected mpv-version: {mpv_version}')
        ffmpeg_version = get_prop(b'ffmpeg-version')
        if EXPECTED_FFMPEG_VERSION not in ffmpeg_version:
            raise RuntimeError(f'Unexpected ffmpeg-version: {ffmpeg_version}')
        decoders = get_prop(b'decoder-list')
        for codec in ('hevc', 'h264', 'av1'):
            if codec not in decoders:
                raise RuntimeError(f'Missing decoder {codec} in libmpv')
        protocols = get_prop(b'protocol-list')
        for proto in ('https', 'http', 'crypto', 'file'):
            if proto not in protocols:
                raise RuntimeError(f'Missing protocol {proto} in libmpv')
        demuxers = get_prop(b'demuxer-lavf-list')
        if 'hls' not in demuxers:
            raise RuntimeError('Missing hls demuxer in libmpv')
    finally:
        mpv.mpv_terminate_destroy(handle)


def verify_library(library: Path) -> None:
    resolved = library.resolve()
    if not resolved.is_file():
        raise RuntimeError(f'Missing libmpv binary: {library}')
    needed = check_needed(resolved)
    check_exports(resolved)
    check_symbol_versions(resolved)
    check_runtime(resolved)
    print(f'Verified Linux libmpv {EXPECTED_MPV_VERSION}: {resolved.name} ({len(needed)} system deps)')


def verify(target: Path) -> None:
    if target.is_file():
        verify_library(target)
        return
    if (target / 'lib' / 'libmpv.so.2').exists():
        for required in ('include/mpv/client.h', 'include/mpv/render_gl.h', 'lib/pkgconfig/mpv.pc'):
            if not (target / required).is_file():
                raise RuntimeError(f'Missing {required} in {target}')
        verify_library(target / 'lib' / 'libmpv.so.2')
        return
    if (target / 'libmpv.so.2').exists():
        verify_library(target / 'libmpv.so.2')
        return
    raise RuntimeError(f'libmpv.so.2 not found in {target}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Verify Linux self-contained libmpv 0.42.0')
    parser.add_argument('target', type=Path)
    verify(parser.parse_args().target)

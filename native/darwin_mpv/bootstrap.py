"""Pinned media-kit dependency bootstrap, shared by the Apple mpv builds."""
import hashlib
import fcntl
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.parse import urlparse
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / 'native/build/darwin-mpv'
UPSTREAM = '4286f5557bdccc0747030e3c376ce5cd160a96a0'
USER_AGENT = 'guoapp-darwin-mpv-builder'
REQUIRED_DOWNLOADS = (
    'dav1d',
    'freetype',
    'fribidi',
    'harfbuzz',
    'libass',
    'libxml2',
    'mbedtls',
    'uchardet',
)
DOWNLOAD_FALLBACKS = {
    'dav1d': (
        (
            'https://downloads.videolan.org/pub/videolan/dav1d/1.2.1/dav1d-1.2.1.tar.xz',
            '4e33eb61ec54c768a16da0cf8fa0928b4c4593f5f804a3c887d4a21c318340b2',
        ),
        (
            'https://github.com/videolan/dav1d/archive/refs/tags/1.2.1.tar.gz',
            '2dd85860d213479672b1c708e31593446e8c2b53ff41e2ca25a2eafb718424e2',
        ),
    ),
}


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open('rb') as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b''):
            digest.update(chunk)
    return digest.hexdigest()


def archive_extension(url: str) -> str:
    suffixes = Path(urlparse(url).path).suffixes
    if len(suffixes) < 2:
        raise RuntimeError(f'Unexpected archive URL: {url}')
    return ''.join(suffixes[-2:])


def retry_delay(error: HTTPError, attempt: int) -> float:
    header = error.headers.get('Retry-After') if error.headers else None
    if header and header.isdigit():
        return min(float(header), 30.0)
    return float(2 ** attempt)


def download_verified(candidates: list[tuple[str, str, Path]]) -> Path:
    last_error: Exception | None = None
    for url, expected_sha256, target in candidates:
        tmp = target.with_name(f'.{target.name}.tmp')
        for attempt in range(3):
            try:
                request = Request(url, headers={'User-Agent': USER_AGENT})
                with urlopen(request, timeout=60) as response, tmp.open('wb') as out:
                    shutil.copyfileobj(response, out)
                actual = sha256_file(tmp)
                if actual != expected_sha256:
                    tmp.unlink(missing_ok=True)
                    raise RuntimeError(f'SHA256 mismatch for {url}: {actual} != {expected_sha256}')
                os.replace(tmp, target)
                return target
            except HTTPError as error:
                tmp.unlink(missing_ok=True)
                last_error = error
                if error.code in (429, 500, 502, 503, 504) and attempt < 2:
                    time.sleep(retry_delay(error, attempt))
                    continue
                break
            except (URLError, TimeoutError, OSError) as error:
                tmp.unlink(missing_ok=True)
                last_error = error
                if attempt < 2:
                    time.sleep(float(2 ** attempt))
                    continue
                break
    raise RuntimeError(f'Failed to download {candidates[0][2].name}: {last_error}')


def parse_downloads_lock(path: Path) -> dict[str, dict[str, str]]:
    entries: dict[str, dict[str, str]] = {}
    current: str | None = None
    for raw in path.read_text(encoding='utf-8').splitlines():
        if not raw.strip() or raw.lstrip().startswith('#'):
            continue
        if not raw.startswith(' '):
            current = raw.rstrip(':').strip()
            entries[current] = {}
        elif current is not None:
            key, _, value = raw.strip().partition(':')
            entries[current][key.strip()] = value.strip().strip('"\'')
    return entries


def prepare_downloads(source: Path) -> None:
    lock_path = source / 'downloads.lock'
    entries = parse_downloads_lock(lock_path)
    downloads_dir = source / 'build/intermediate/downloads'
    downloads_dir.mkdir(parents=True, exist_ok=True)
    for name in REQUIRED_DOWNLOADS:
        entry = entries[name]
        version = entry['version']
        sources = [(entry['url'], entry['sha256']), *DOWNLOAD_FALLBACKS.get(name, ())]
        candidates = [
            (url, expected, downloads_dir / f'{name}-{version}{archive_extension(url)}')
            for url, expected in sources
        ]
        if any(target.is_file() and sha256_file(target) == expected for _, expected, target in candidates):
            continue
        for stale in downloads_dir.glob(f'{name}-*.tar.*'):
            stale.unlink()
        download_verified(candidates)
    if downloads_dir.stat().st_mtime <= lock_path.stat().st_mtime:
        touch = lock_path.stat().st_mtime + 1.0
        os.utime(downloads_dir, (touch, touch))

def edit(source, filename, before, after):
    path = source / filename
    text = path.read_text()
    if text.count(before) != 1:
        raise RuntimeError(f'Unexpected upstream source in {filename}')
    path.write_text(text.replace(before, after, 1))


def prepare(platform, arch):
    WORK.mkdir(parents=True, exist_ok=True)
    with (WORK / 'bootstrap.lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return _prepare(platform, arch)


def _prepare(platform, arch):
    WORK.mkdir(parents=True, exist_ok=True)
    sdk_name = {'ios': 'iphoneos', 'iossimulator': 'iphonesimulator', 'macos': 'macosx'}[platform]
    tools = {name: shutil.which(name) for name in ('meson', 'ninja', 'cmake', 'pkgconf')}
    missing = [name for name, path in tools.items() if path is None]
    if missing:
        raise SystemExit('缺少 Apple libmpv 构建工具：' + ', '.join(missing))

    source = WORK / 'legacy-source'
    if not source.exists():
        run('git', 'clone', '--depth', '1', '--branch', 'v0.6.0',
            'https://github.com/media-kit/libmpv-darwin-build.git', str(source))
    revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=source, text=True).strip()
    if revision != UPSTREAM:
        raise SystemExit(f'Apple libmpv 构建器版本不符：{revision}')
    run('git', 'restore', '--', 'Makefile', 'cross-files', 'scripts', cwd=source)

    edit(source, 'Makefile', 'BINARIES="meson ninja cmake nasm"',
         'BINARIES="meson ninja cmake"')
    sdk_path = subprocess.check_output(
        ['xcrun', '--sdk', sdk_name, '--show-sdk-path'], text=True).strip()
    cross_file = source / f'cross-files/{platform}-{arch}.ini'
    cross_file.write_text(cross_file.read_text().replace(
        '/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk',
        sdk_path).replace(
        '/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk',
        sdk_path).replace(
        '/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk',
        sdk_path))
    cmake_cross = source / 'cross-files/guoapp-cmake.ini'
    cmake_cross.write_text(f"[binaries]\ncmake = [{tools['cmake']!r}]\n")
    for script in ('scripts/mbedtls/build.sh', 'scripts/uchardet/build.sh'):
        edit(source, script,
             '--cross-file ${PROJECT_DIR}/cross-files/${OS}-${ARCH}.ini \\',
             '--cross-file ${PROJECT_DIR}/cross-files/${OS}-${ARCH}.ini \\\n'
             '    --cross-file ${PROJECT_DIR}/cross-files/guoapp-cmake.ini \\')
    edit(source, 'scripts/libxml2/meson.build', 'configure_options : [',
         "configure_options : [\n        '--without-lzma',")
    edit(source, 'scripts/mbedtls/build.sh',
         "find . -type f -name '*.dylib' -exec sh -c 'mv {} dist/lib' \\;",
         "find build_cross/subprojects/mbedtls -maxdepth 1 -name '*.dylib' -exec cp -P {} dist/lib \\;\n"
         "for lib in mbedtls mbedcrypto mbedx509; do\n"
         "    if [ ! -e \"dist/lib/lib${lib}.dylib\" ]; then\n"
         "        ver=$(cd dist/lib && ls lib${lib}.*.dylib | head -n 1)\n"
         "        ln -s \"$ver\" \"dist/lib/lib${lib}.dylib\"\n"
         "    fi\n"
         "done")
    edit(source, 'scripts/uchardet/meson.build', 'options.add_cmake_defines({',
         "options.add_cmake_defines({\n    'CMAKE_POLICY_VERSION_MINIMUM': '3.5',\n    'CMAKE_BUILD_TYPE': 'Release',")
    edit(source, 'scripts/uchardet/build.sh', 'cmake ./subprojects/uchardet',
         'export CMAKE_POLICY_VERSION_MINIMUM=3.5\ncmake ./subprojects/uchardet')
    edit(source, 'scripts/uchardet/build.sh',
         "cp 'build_cross/subprojects/uchardet/liblibuchardet.dylib' \"$DYLIB_FILE\"",
         "CROSS_DYLIB=$(find build_cross/subprojects/uchardet -maxdepth 1 -type f -name 'liblibuchardet*.dylib' | head -n 1)\n"
         "cp \"$CROSS_DYLIB\" \"$DYLIB_FILE\"")
    edit(source, 'scripts/harfbuzz/build.sh', 'cd ${SRC_DIR}',
         'cd ${SRC_DIR}\nsed -i "" "s/sincosf (/__sincosf (/g" src/OT/glyf/VarCompositeGlyph.hh')
    edit(source, 'scripts/freetype/build.sh', '-Dpng=enabled', '-Dpng=disabled')

    edit(source, f'cross-files/{platform}-{arch}.ini', '[built-in options]',
         "[built-in options]\nbuildtype = 'release'")

    edit(source, f'cross-files/{platform}-{arch}.ini', "pkgconfig = ['pkg-config']",
         "pkg-config = ['pkg-config']")
    edit(source, 'scripts/ffmpeg/meson.build', "find_program('pkgconfig')",
         "find_program('pkg-config')")

    # Newer Meson emits versioned dylibs without the names used by mbedtls.pc.
    edit(source, 'scripts/mbedtls/build.sh', '## install pkgconfig file',
         """for library in mbedtls mbedcrypto mbedx509; do
    unversioned="dist/lib/lib${library}.dylib"
    if [ ! -e "$unversioned" ]; then
        for versioned in dist/lib/lib${library}.[0-9]*.dylib; do
            [ -f "$versioned" ] || continue
            ln -s "${versioned##*/}" "$unversioned"
            break
        done
        test -e "$unversioned"
    fi
done
## install pkgconfig file""")

    prepare_downloads(source)

    # Use the host executable with isolated target package metadata.
    wrapper = source / 'guoapp-pkgconfig/bin/pkg-config'
    wrapper.parent.mkdir(parents=True, exist_ok=True)
    sdk = Path(subprocess.check_output(
        ['xcrun', '--sdk', sdk_name, '--show-sdk-path'], text=True).strip())
    zlib = re.search(r'^#define ZLIB_VERSION "([^"]+)"',
                     (sdk / 'usr/include/zlib.h').read_text(), re.MULTILINE)
    if not zlib:
        raise SystemExit('无法从 Apple SDK 读取 zlib 版本。')
    metadata = wrapper.parent.parent / 'lib/pkgconfig'
    metadata.mkdir(parents=True, exist_ok=True)
    (metadata / 'zlib.pc').write_text(
        f'Name: zlib\nDescription: Apple SDK zlib\nVersion: {zlib.group(1)}\nLibs: -lz\n')
    wrapper.write_text('#!/bin/sh\nexport PKG_CONFIG_LIBDIR=/nonexistent\n'
                       + 'export PKG_CONFIG_PATH=' + shlex.quote(str(metadata))
                       + '${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}\nexec '
                       + shlex.quote(tools['pkgconf']) + ' "$@"\n')
    wrapper.chmod(0o755)
    # Match the application's deployment targets for all C/C++ dependencies.
    text = cross_file.read_text()
    text = re.sub(r'-miphoneos-version-min=[0-9.]+', '-miphoneos-version-min=15.5', text)
    text = re.sub(r'-mios-simulator-version-min=[0-9.]+', '-mios-simulator-version-min=15.5', text)
    text = re.sub(r'-mmacosx-version-min=[0-9.]+', '-mmacosx-version-min=12.0', text)
    if platform == 'iossimulator':
        text = text.replace('-miphoneos-version-min=', '-mios-simulator-version-min=')
    cross_file.write_text(text)
    links = source / 'build/intermediate/links'
    if links.exists():
        shutil.rmtree(links)
    run('make', f'PROJECT_DIR={source}', 'PKGCONFIG_DIR=guoapp-pkgconfig',
        'build/intermediate/links', cwd=source)
    names = ('libass', 'uchardet', 'mbedtls', 'dav1d', 'libxml2')
    run('make', f'PROJECT_DIR={source}', 'PKGCONFIG_DIR=guoapp-pkgconfig',
        *(f'build/intermediate/{name}_{platform}-{arch}' for name in names), cwd=source)
    saved_cross = WORK / f'{platform}-{arch}/bootstrap-cross.ini'
    saved_cross.parent.mkdir(parents=True, exist_ok=True)
    saved_cross.write_text(cross_file.read_text())
    return source, saved_cross

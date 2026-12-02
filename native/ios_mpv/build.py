"""Prepare the VideoToolbox frame backend for the iOS device slice."""

import argparse
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tarfile
import time
from urllib.error import HTTPError, URLError
from urllib.parse import unquote, urlparse
from urllib.request import Request, urlopen

from stage_test_app import prepare_framework_binary

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
WORK = ROOT / 'native/build/ios/mpv'
UPSTREAM = '4286f5557bdccc0747030e3c376ce5cd160a96a0'
TARGET = 'build/intermediate/mpv_ios-arm64-video'
PREBUILT_ASSET = 'mpv-ios-arm64-v0.6.0-20261130.tar.gz'
PREBUILT_URL = (
    'https://github.com/Xanerix/guoapp/releases/download/'
    f'ios-native-deps/{PREBUILT_ASSET}'
)
PREBUILT_SHA256 = '69798fba745b968dec09ba21c14c7b2081d3f877b0004da9621694431abddd2d'
USER_AGENT = 'guoapp-ios-mpv-builder'
REQUIRED_DOWNLOADS = (
    'dav1d',
    'ffmpeg',
    'freetype',
    'fribidi',
    'harfbuzz',
    'libass',
    'libxml2',
    'mbedtls',
    'mpv',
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
    touch = max(time.time(), lock_path.stat().st_mtime + 1.0)
    os.utime(downloads_dir, (touch, touch))


def fetch_prebuilt() -> Path:
    WORK.mkdir(parents=True, exist_ok=True)
    result = WORK / 'Mpv'
    stamp = WORK / 'stamp'
    expected_stamp = f'prebuilt:{PREBUILT_SHA256}'
    if result.is_file() and stamp.is_file() and stamp.read_text() == expected_stamp:
        return result

    archive = WORK / PREBUILT_ASSET
    if not (archive.is_file() and sha256_file(archive) == PREBUILT_SHA256):
        download_verified([(PREBUILT_URL, PREBUILT_SHA256, archive)])

    with tarfile.open(archive, 'r:gz') as tf:
        member = next((m for m in tf.getmembers() if m.isfile() and Path(m.name).name == 'Mpv'), None)
        if member is None:
            raise RuntimeError(f'Missing Mpv binary in {archive.name}')
        extracted = tf.extractfile(member)
        if extracted is None:
            raise RuntimeError(f'Cannot read Mpv binary from {archive.name}')
        data = extracted.read()
    if b'guoapp-ios-pixelbuffer' not in data:
        raise RuntimeError(f'Prebuilt Mpv in {archive.name} lacks the pixel-buffer backend')

    temporary = result.with_suffix('.tmp')
    temporary.write_bytes(data)
    temporary.chmod(0o755)
    os.replace(temporary, result)
    stamp.write_text(expected_stamp)
    return result


def package_binary(binary: Path, output: Path) -> str:
    data = binary.read_bytes()
    if b'guoapp-ios-pixelbuffer' not in data:
        raise RuntimeError('The built Mpv binary lacks the pixel-buffer backend')
    output.parent.mkdir(parents=True, exist_ok=True)
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode='w', format=tarfile.PAX_FORMAT) as tf:
        info = tarfile.TarInfo(name='Mpv')
        info.size = len(data)
        info.mode = 0o755
        info.mtime = 0
        info.uid = 0
        info.gid = 0
        info.uname = ''
        info.gname = ''
        tf.addfile(info, io.BytesIO(data))
    temporary = output.with_suffix('.tmp')
    with temporary.open('wb') as raw:
        with gzip.GzipFile(filename='', mode='wb', fileobj=raw, mtime=0) as gz:
            gz.write(buf.getvalue())
    os.replace(temporary, output)
    return sha256_file(output)


def edit(source, filename, before, after):
    path = source / filename
    text = path.read_text()
    if text.count(before) != 1:
        raise RuntimeError(f'Unexpected upstream source in {filename}')
    path.write_text(text.replace(before, after, 1))


def build_from_source() -> Path:
    result = WORK / 'Mpv'
    WORK.mkdir(parents=True, exist_ok=True)
    packages = json.loads((ROOT / '.dart_tool/package_config.json').read_text())
    package = next(p for p in packages['packages'] if p['name'] == 'media_kit_libs_ios_video')
    uri = urlparse(package['rootUri'])
    package_root = Path(unquote(uri.path)) if uri.scheme == 'file' else ROOT / '.dart_tool' / unquote(uri.path)
    original = package_root / 'ios/Frameworks/Mpv.xcframework/ios-arm64/Mpv.framework/Mpv'
    if not original.is_file():
        run('make', cwd=package_root / 'ios')
    digest = hashlib.sha256()
    for path in (Path(__file__), HERE / 'apply.py', HERE / 'pixelbuffer.inc',
                 HERE / 'stage_test_app.py', original):
        digest.update(path.read_bytes())
    digest.update(subprocess.check_output(['xcodebuild', '-version']))
    key = digest.hexdigest()
    stamp = WORK / 'stamp'
    if result.is_file() and stamp.is_file() and stamp.read_text() == key:
        return result

    tools = {name: shutil.which(name) for name in ('meson', 'ninja', 'cmake', 'pkgconf')}
    missing = [name for name, path in tools.items() if path is None]
    if missing:
        raise SystemExit('缺少 iOS libmpv 构建工具：' + ', '.join(missing))

    source = WORK / 'source'
    if not source.exists():
        run('git', 'clone', '--depth', '1', '--branch', 'v0.6.0',
            'https://github.com/media-kit/libmpv-darwin-build.git', str(source))
    revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=source, text=True).strip()
    if revision != UPSTREAM:
        raise SystemExit(f'iOS libmpv 构建器版本不符：{revision}')
    run('git', 'restore', '--', 'Makefile', 'cross-files', 'scripts', cwd=source)

    edit(source, 'Makefile', 'BINARIES="meson ninja cmake nasm"',
         'BINARIES="meson ninja cmake"')
    sdk_path = subprocess.check_output(
        ['xcrun', '--sdk', 'iphoneos', '--show-sdk-path'], text=True).strip()
    cross_file = source / 'cross-files/ios-arm64.ini'
    cross_file.write_text(cross_file.read_text().replace(
        '/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk',
        sdk_path))
    cmake_cross = source / 'cross-files/ios-arm64-cmake.ini'
    cmake_cross.write_text("[binaries]\ncmake = ['cmake']\n")
    for script in ('scripts/mbedtls/build.sh', 'scripts/uchardet/build.sh'):
        edit(source, script,
             '--cross-file ${PROJECT_DIR}/cross-files/${OS}-${ARCH}.ini \\',
             '--cross-file ${PROJECT_DIR}/cross-files/${OS}-${ARCH}.ini \\\n'
             '    --cross-file ${PROJECT_DIR}/cross-files/ios-arm64-cmake.ini \\')
    edit(source, 'scripts/mpv/build.sh', 'patches/mpv-fix-missing-objc.patch',
         'patches/mpv-fix-missing-objc.patch\n' +
         shlex.join([sys.executable, str(HERE / 'apply.py')]) + ' "$SRC_DIR"')
    edit(source, 'scripts/libxml2/meson.build', 'configure_options : [',
         "configure_options : [\n        '--without-lzma',")
    edit(source, 'scripts/ffmpeg/meson.build', "find_program('pkgconfig')",
         "find_program('pkg-config')")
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

    prepare_downloads(source)

    wrapper = source / 'guoapp-pkgconfig/bin/pkg-config'
    wrapper.parent.mkdir(parents=True, exist_ok=True)
    wrapper.write_text('#!/bin/sh\nexport PKG_CONFIG_LIBDIR=/nonexistent\nexec '
                       + shlex.quote(tools['pkgconf']) + ' "$@"\n')
    wrapper.chmod(0o755)
    build_links = source / 'build/intermediate/links'
    if build_links.exists():
        shutil.rmtree(build_links)
    intermediate = source / TARGET
    if intermediate.exists():
        shutil.rmtree(intermediate)
    make = ('make', f'PROJECT_DIR={source}', 'PKGCONFIG_DIR=guoapp-pkgconfig')
    run(*make, 'build/intermediate/links', cwd=source)
    run(*make, TARGET, cwd=source)
    temporary = result.with_suffix('.tmp')
    prepare_framework_binary(original, intermediate / 'lib/libmpv.2.dylib', temporary)
    os.replace(temporary, result)
    stamp.write_text(key)
    return result


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--from-source', action='store_true')
    parser.add_argument('--package', type=Path)
    options = parser.parse_args()
    binary = build_from_source() if options.from_source else fetch_prebuilt()
    if options.package is not None:
        digest = package_binary(binary, options.package)
        print(f'{options.package} {digest}')
        return
    print(binary)


if __name__ == '__main__':
    main()

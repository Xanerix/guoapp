import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tarfile
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / 'native/build/linux-mpv'
USER_AGENT = 'guoapp-linux-mpv-builder'

VERSIONS = {
    'mpv': '0.42.0',
    'ffmpeg': '6.1.4',
    'libplacebo': '7.387.0',
    'libass': '0.17.3',
    'dav1d': '1.2.1',
    'fast_float': '97b54ca9e75f5303507699d27c6b4f4efe4641a1',
    'vulkan_headers': '74d8a6cb930c68ef617b202c3ff3c59d919e086b',
}

SOURCES = {
    'dav1d': (
        (
            'https://downloads.videolan.org/pub/videolan/dav1d/1.2.1/dav1d-1.2.1.tar.xz',
            '4e33eb61ec54c768a16da0cf8fa0928b4c4593f5f804a3c887d4a21c318340b2',
        ),
        (
            'https://github.com/videolan/dav1d/archive/refs/tags/1.2.1.tar.gz',
            '2dd85860d213479672b1c31593446e8c2b53ff41e2ca25a2eafb718424e2',
        ),
    ),
    'libass': (
        (
            'https://github.com/libass/libass/releases/download/0.17.3/libass-0.17.3.tar.xz',
            'eae425da50f0015c21f7b3a9c7262a910f0218af469e22e2931462fed3c50959',
        ),
    ),
    'fast_float': (
        (
            'https://codeload.github.com/fastfloat/fast_float/tar.gz/97b54ca9e75f5303507699d27c6b4f4efe4641a1',
            '2b132274539286e41f37857cac22aa8441d21bd86d55de825a3342b149f66801',
        ),
    ),
    'vulkan_headers': (
        (
            'https://codeload.github.com/KhronosGroup/Vulkan-Headers/tar.gz/74d8a6cb930c68ef617b202c3ff3c59d919e086b',
            '75967a8288ff16044a86d1af462b96d2e75c435937efb75f2bb4102ab0382f29',
        ),
    ),
    'ffmpeg': (
        (
            'https://ffmpeg.org/releases/ffmpeg-6.1.4.tar.xz',
            'a231e3d5742c44b1cdaebfb98ad7b6200d12763e0b6db9e1e2c5891f2c083a18',
        ),
    ),
    'libplacebo': (
        (
            'https://codeload.github.com/haasn/libplacebo/tar.gz/refs/tags/v7.387.0',
            'f9e62d3774a9c4cfd198ec3abaa88294aaade2e31c04d5ab02bcf4abc98b1df5',
        ),
    ),
    'mpv': (
        (
            'https://codeload.github.com/mpv-player/mpv/tar.gz/refs/tags/v0.42.0',
            'bcfebbfa2b65a6d88dc97ea18117831072373e38b5785a2afb874ed4df5070dd',
        ),
    ),
}

PREBUILT_BASE = 'https://github.com/Xanerix/guoapp/releases/download/linux-native-deps'
PREBUILT_ASSETS: dict[str, tuple[str, str]] = {
    'x86_64': (
        'mpv-linux-x86_64-0.42.0-20261206.tar.gz',
        'b9544e882e2fda7ac4f0e1247e7e39705982ecfd5f3cea476fdee917e1a98ae1',
    ),
}


def run(*args, **kwargs):
    print('+', ' '.join(str(x) for x in args), flush=True)
    subprocess.run([str(x) for x in args], check=True, **kwargs)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open('rb') as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b''):
            digest.update(chunk)
    return digest.hexdigest()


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
                with urlopen(request, timeout=90) as response, tmp.open('wb') as out:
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


def safe_extract(tf: tarfile.TarFile, target: Path, strip_prefix: str = '') -> None:
    target_resolved = target.resolve()
    for member in tf.getmembers():
        name = member.name
        if strip_prefix:
            if name == strip_prefix:
                continue
            name = name.removeprefix(strip_prefix + '/')
        if not name or name.startswith('/') or '..' in Path(name).parts:
            raise RuntimeError(f'Unsafe archive entry: {member.name}')
        destination = (target / name).resolve()
        if target_resolved not in destination.parents and destination != target_resolved:
            raise RuntimeError(f'Unsafe archive destination: {destination}')
        member.name = name
        if sys.version_info >= (3, 12):
            tf.extract(member, target, filter='data')
        else:
            tf.extract(member, target)


def unpack(name: str, target: Path) -> None:
    downloads = WORK / 'downloads'
    downloads.mkdir(parents=True, exist_ok=True)
    sources = SOURCES[name]
    candidates = [
        (url, expected, downloads / f'{name}-{VERSIONS[name]}-{idx}.tar')
        for idx, (url, expected) in enumerate(sources)
    ]
    archive = None
    digest = None
    for _, expected, candidate in candidates:
        if candidate.is_file() and sha256_file(candidate) == expected:
            archive = candidate
            digest = expected
            break
    if archive is None:
        archive = download_verified(candidates)
        digest = sha256_file(archive)
    marker = target / '.guoapp-source-sha256'
    if marker.exists() and marker.read_text() == digest:
        return
    if target.exists():
        shutil.rmtree(target)
    target.mkdir(parents=True)
    with tarfile.open(archive) as tf:
        members = tf.getmembers()
        root = members[0].name.split('/')[0]
        safe_extract(tf, target, strip_prefix=root)
    marker.write_text(digest)


def rewrite_mpv_pc(prefix: Path) -> None:
    pc_path = prefix / 'lib/pkgconfig/mpv.pc'
    text = pc_path.read_text(encoding='utf-8')
    version_match = re.search(r'^Version:\s*(.+)$', text, re.M)
    version = version_match.group(1).strip() if version_match else VERSIONS['mpv']
    pc_path.write_text(
        '\n'.join([
            'prefix=${pcfiledir}/../..',
            'includedir=${prefix}/include',
            'libdir=${prefix}/lib',
            '',
            'Name: mpv',
            'Description: mpv media player client library',
            f'Version: {version}',
            'Libs: -L${libdir} -lmpv',
            'Cflags: -I${includedir}',
        ]) + '\n',
        encoding='utf-8',
    )


def manifest_for(prefix: Path) -> dict[str, str]:
    entries = {}
    for path in sorted(prefix.rglob('*')):
        if path.is_file() and not path.is_symlink():
            entries[str(path.relative_to(prefix))] = sha256_file(path)
    return entries


def manifest_valid(prefix: Path, manifest_path: Path) -> bool:
    if not manifest_path.is_file():
        return False
    files = json.loads(manifest_path.read_text(encoding='utf-8'))
    return bool(files) and all(
        (prefix / name).is_file() and sha256_file(prefix / name) == digest
        for name, digest in files.items()
    )


def build_from_source(arch: str) -> Path:
    WORK.mkdir(parents=True, exist_ok=True)
    with (WORK / f'linux-{arch}.lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return _build_from_source(arch)


def _build_from_source(arch: str) -> Path:
    missing_tools = [
        tool for tool in ('meson', 'ninja', 'pkg-config', 'gcc', 'g++', 'nasm', 'make', 'strip')
        if shutil.which(tool) is None
    ]
    if missing_tools:
        raise SystemExit('缺少 Linux libmpv 构建工具：' + ', '.join(missing_tools))

    directory = WORK / arch
    directory.mkdir(parents=True, exist_ok=True)
    prefix = directory / 'prefix'
    stage = directory / 'stage'
    stamp = directory / 'stamp'
    manifest = directory / 'manifest.json'

    key_digest = hashlib.sha256()
    for path in sorted((ROOT / 'native/linux_mpv').glob('*.py')):
        key_digest.update(path.read_bytes())
    key_digest.update(subprocess.check_output(['gcc', '--version']))
    key_digest.update(arch.encode())
    key = key_digest.hexdigest()

    if stamp.exists() and stamp.read_text() == key and manifest_valid(prefix, manifest):
        return prefix

    stage.mkdir(parents=True, exist_ok=True)

    env = os.environ.copy()
    existing_pkg = env.get('PKG_CONFIG_PATH', '')
    stage_pkg = str(stage / 'lib/pkgconfig')
    env['PKG_CONFIG_PATH'] = f'{stage_pkg}:{existing_pkg}' if existing_pkg else stage_pkg
    jobs = str(min(os.cpu_count() or 4, 12))

    dav1d = directory / 'dav1d'
    dav1d_stamp = directory / 'dav1d-stamp'
    dav1d_key = hashlib.sha256(json.dumps([SOURCES['dav1d'], arch]).encode()).hexdigest()
    if not dav1d_stamp.exists() or dav1d_stamp.read_text() != dav1d_key or not (stage / 'lib/libdav1d.a').is_file():
        unpack('dav1d', dav1d)
        build_dir = dav1d / 'build'
        if build_dir.exists():
            shutil.rmtree(build_dir)
        run('meson', 'setup', 'build', f'--prefix={stage}', '--libdir=lib',
            '--buildtype=release', '--default-library=static',
            '-Denable_tools=false', '-Denable_tests=false', '-Denable_examples=false',
            '-Denable_docs=false', cwd=dav1d, env=env)
        run('meson', 'compile', '-C', 'build', '-j', jobs, cwd=dav1d, env=env)
        run('meson', 'install', '-C', 'build', cwd=dav1d, env=env)
        dav1d_stamp.write_text(dav1d_key)

    libass = directory / 'libass'
    libass_stamp = directory / 'libass-stamp'
    libass_key = hashlib.sha256(json.dumps([SOURCES['libass'], arch]).encode()).hexdigest()
    if not libass_stamp.exists() or libass_stamp.read_text() != libass_key or not (stage / 'lib/libass.a').is_file():
        unpack('libass', libass)
        build_dir = libass / 'build'
        if build_dir.exists():
            shutil.rmtree(build_dir)
        run('meson', 'setup', 'build', f'--prefix={stage}', '--libdir=lib',
            '--buildtype=release', '--default-library=static',
            '-Dfontconfig=enabled', '-Dasm=enabled', '-Dlibunibreak=disabled',
            '-Dtest=false', '-Dprofile=false',
            cwd=libass, env=env)
        run('meson', 'compile', '-C', 'build', '-j', jobs, cwd=libass, env=env)
        run('meson', 'install', '-C', 'build', cwd=libass, env=env)
        libass_stamp.write_text(libass_key)

    ffmpeg = directory / 'ffmpeg'
    ffmpeg_options = [
        f'--prefix={stage}',
        f'--libdir={stage / "lib"}',
        '--pkg-config-flags=--static',
        '--disable-autodetect',
        '--disable-programs',
        '--disable-doc',
        '--disable-debug',
        '--enable-static',
        '--disable-shared',
        '--enable-pic',
        '--disable-avdevice',
        '--disable-encoders',
        '--disable-muxers',
        '--disable-devices',
        '--enable-network',
        '--enable-pthreads',
        '--enable-version3',
        '--enable-openssl',
        '--enable-libdav1d',
        '--enable-zlib',
        '--enable-vaapi',
        '--enable-libdrm',
        '--extra-cflags=-O3 -fPIC',
    ]
    ffmpeg_stamp = directory / 'ffmpeg-stamp'
    ffmpeg_key = hashlib.sha256(json.dumps([SOURCES['ffmpeg'], ffmpeg_options, arch]).encode()).hexdigest()
    if not ffmpeg_stamp.exists() or ffmpeg_stamp.read_text() != ffmpeg_key or not (stage / 'lib/libavcodec.a').is_file():
        if ffmpeg.exists():
            shutil.rmtree(ffmpeg)
        unpack('ffmpeg', ffmpeg)
        run('./configure', *ffmpeg_options, cwd=ffmpeg, env=env)
        run('make', f'-j{jobs}', cwd=ffmpeg, env=env)
        run('make', 'install', cwd=ffmpeg, env=env)
        ffmpeg_stamp.write_text(ffmpeg_key)

    placebo = directory / 'libplacebo'
    if placebo.exists():
        shutil.rmtree(placebo)
    unpack('libplacebo', placebo)
    unpack('fast_float', placebo / '3rdparty/fast_float')
    unpack('vulkan_headers', placebo / '3rdparty/Vulkan-Headers')
    run('meson', 'setup', 'build', f'--prefix={stage}', '--libdir=lib',
        '--buildtype=release', '--default-library=static', '--auto-features=disabled',
        '--wrap-mode=nodownload', '-Ddemos=false', '-Dtests=false',
        '-Ddovi=enabled', cwd=placebo, env=env)
    run('meson', 'compile', '-C', 'build', '-j', jobs, cwd=placebo, env=env)
    run('meson', 'install', '-C', 'build', cwd=placebo, env=env)

    mpv = directory / 'mpv'
    if mpv.exists():
        shutil.rmtree(mpv)
    unpack('mpv', mpv)
    from patch_linux import apply
    apply(mpv)

    mpv_options = [
        '-Dlibmpv=true',
        '-Dcplayer=false',
        '-Dgpl=false',
        '-Dbuild-date=false',
        '-Diconv=enabled',
        '-Dzlib=enabled',
        '-Dgl=enabled',
        '-Dplain-gl=enabled',
        '-Degl=enabled',
        '-Dvaapi=enabled',
        '-Dvaapi-drm=enabled',
        '-Dvaapi-wayland=enabled',
        '-Dvaapi-x11=enabled',
        '-Dalsa=enabled',
        '-Dpulse=enabled',
        '-Db_lundef=true',
        "-Dc_link_args=['-Wl,--exclude-libs,ALL','-Wl,-Bsymbolic','-lstdc++']",
        "-Dcpp_link_args=['-Wl,--exclude-libs,ALL','-Wl,-Bsymbolic']",
    ]
    run('meson', 'setup', 'build', f'--prefix={stage}', '--libdir=lib',
        '--buildtype=release', '--auto-features=disabled', '--wrap-mode=nodownload',
        *mpv_options, cwd=mpv, env=env)
    run('meson', 'compile', '-C', 'build', '-j', jobs, cwd=mpv, env=env)
    run('meson', 'install', '-C', 'build', cwd=mpv, env=env)

    staging_prefix = directory / '.prefix-staging'
    if staging_prefix.exists():
        shutil.rmtree(staging_prefix)
    (staging_prefix / 'lib/pkgconfig').mkdir(parents=True)
    shutil.copytree(stage / 'include/mpv', staging_prefix / 'include/mpv')
    shutil.copy2(stage / 'lib/pkgconfig/mpv.pc', staging_prefix / 'lib/pkgconfig/mpv.pc')

    real_mpv = (stage / 'lib/libmpv.so.2').resolve()
    if not real_mpv.is_file():
        raise RuntimeError(f'Missing built libmpv binary under {stage / "lib"}')
    target_real = staging_prefix / 'lib' / real_mpv.name
    shutil.copy2(real_mpv, target_real)
    run('strip', '--strip-unneeded', target_real)
    os.symlink(real_mpv.name, staging_prefix / 'lib/libmpv.so.2')
    os.symlink('libmpv.so.2', staging_prefix / 'lib/libmpv.so')
    rewrite_mpv_pc(staging_prefix)
    (staging_prefix / 'versions.json').write_text(
        json.dumps(VERSIONS, indent=2) + '\n', encoding='utf-8'
    )

    from verify import verify
    verify(staging_prefix)

    if prefix.exists():
        shutil.rmtree(prefix)
    os.replace(staging_prefix, prefix)
    manifest.write_text(json.dumps(manifest_for(prefix), indent=2), encoding='utf-8')
    stamp.write_text(key, encoding='utf-8')
    return prefix


def fetch_prebuilt(arch: str) -> Path:
    WORK.mkdir(parents=True, exist_ok=True)
    with (WORK / f'linux-{arch}.lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return _fetch_prebuilt(arch)


def _fetch_prebuilt(arch: str) -> Path:
    asset, expected_sha256 = PREBUILT_ASSETS[arch]
    directory = WORK / arch
    directory.mkdir(parents=True, exist_ok=True)
    prefix = directory / 'prefix'
    stamp = directory / 'stamp'
    manifest = directory / 'manifest.json'
    expected_stamp = f'prebuilt:{expected_sha256}'
    if stamp.exists() and stamp.read_text() == expected_stamp and manifest_valid(prefix, manifest):
        return prefix

    downloads = WORK / 'downloads'
    downloads.mkdir(parents=True, exist_ok=True)
    archive = downloads / asset
    if not (archive.is_file() and sha256_file(archive) == expected_sha256):
        download_verified([(f'{PREBUILT_BASE}/{asset}', expected_sha256, archive)])

    staging = directory / '.prebuilt-staging'
    if staging.exists():
        shutil.rmtree(staging)
    staging.mkdir(parents=True)
    try:
        with tarfile.open(archive, 'r:gz') as tf:
            safe_extract(tf, staging)
        extracted = staging / 'prefix'
        rewrite_mpv_pc(extracted)
        from verify import verify
        verify(extracted)
        if prefix.exists():
            shutil.rmtree(prefix)
        os.replace(extracted, prefix)
    finally:
        if staging.exists():
            shutil.rmtree(staging)

    manifest.write_text(json.dumps(manifest_for(prefix), indent=2), encoding='utf-8')
    stamp.write_text(expected_stamp, encoding='utf-8')
    return prefix


def package(prefix: Path, archive: Path | None) -> None:
    if archive is None:
        return
    archive.parent.mkdir(parents=True, exist_ok=True)
    temporary = archive.with_suffix('.tmp')
    with tarfile.open(temporary, 'w:gz') as tf:
        tf.add(prefix, arcname='prefix')
    os.replace(temporary, archive)
    print(f'{archive} {sha256_file(archive)}')


def main() -> None:
    parser = argparse.ArgumentParser(description='Build self-contained Linux libmpv 0.42.0')
    parser.add_argument('--arch', choices=('x86_64',), default='x86_64')
    parser.add_argument('--package', type=Path)
    parser.add_argument('--from-source', action='store_true')
    options = parser.parse_args()
    if platform.system() != 'Linux':
        raise SystemExit('Linux libmpv 构建需要在 Linux 环境下执行。')
    if not options.from_source and options.arch in PREBUILT_ASSETS:
        prefix = fetch_prebuilt(options.arch)
    else:
        prefix = build_from_source(options.arch)
    package(prefix, options.package)
    print(prefix)


if __name__ == '__main__':
    main()

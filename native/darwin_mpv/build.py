"""Build mpv 0.42.0 and its complete native dependency set for Apple platforms."""
import argparse
import ast
import hashlib
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tarfile

from bootstrap import WORK, ROOT, prepare, download_verified, sha256_file

VERSIONS = {'mpv': '0.42.0', 'ffmpeg': '6.1.4', 'libplacebo': '7.387.0',
            'fast_float': '97b54ca9e75f5303507699d27c6b4f4efe4641a1',
            'vulkan_headers': '74d8a6cb930c68ef617b202c3ff3c59d919e086b'}
SOURCES = {
    'fast_float': ('https://codeload.github.com/fastfloat/fast_float/tar.gz/97b54ca9e75f5303507699d27c6b4f4efe4641a1',
                   '2b132274539286e41f37857cac22aa8441d21bd86d55de825a3342b149f66801'),
    'vulkan_headers': ('https://codeload.github.com/KhronosGroup/Vulkan-Headers/tar.gz/74d8a6cb930c68ef617b202c3ff3c59d919e086b',
                       '75967a8288ff16044a86d1af462b96d2e75c435937efb75f2bb4102ab0382f29'),
    'mpv': ('https://codeload.github.com/mpv-player/mpv/tar.gz/refs/tags/v0.42.0',
            'bcfebbfa2b65a6d88dc97ea18117831072373e38b5785a2afb874ed4df5070dd'),
    'ffmpeg': ('https://ffmpeg.org/releases/ffmpeg-6.1.4.tar.xz',
               'a231e3d5742c44b1cdaebfb98ad7b6200d12763e0b6db9e1e2c5891f2c083a18'),
    'libplacebo': ('https://codeload.github.com/haasn/libplacebo/tar.gz/refs/tags/v7.387.0',
                   'f9e62d3774a9c4cfd198ec3abaa88294aaade2e31c04d5ab02bcf4abc98b1df5'),
}
PREBUILT_BASE = 'https://github.com/Xanerix/guoapp/releases/download/ios-native-deps'
PREBUILT_ASSETS = {
    ('ios', 'arm64'): (
        'mpv-ios-arm64-0.42.0-20261206.tar.gz',
        '45e3dc2855757cfdac6d12a21d7f251b1a8ec46e2306f3bb32900f2f2b5ce23b',
    ),
    ('iossimulator', 'universal'): (
        'mpv-iossimulator-universal-0.42.0-20261206.tar.gz',
        '9742973b83cec8d405a6d482941d000d4888d3e3d08654813fdd00d576c803e0',
    ),
    ('macos', 'universal'): (
        'mpv-macos-universal-0.42.0-20261206.tar.gz',
        '08394e99781dbff7c35c5595504cb400c47edf5dcb976e273499020b4d02c863',
    ),
}


def run(*args, **kwargs):
    print('+', ' '.join(str(x) for x in args), flush=True)
    subprocess.run([str(x) for x in args], check=True, **kwargs)


def output(*args):
    return subprocess.check_output([str(x) for x in args], text=True).strip()


def unpack(name, target):
    url, digest = SOURCES[name]
    downloads = WORK / 'downloads'
    downloads.mkdir(parents=True, exist_ok=True)
    archive = downloads / f'{name}-{VERSIONS[name]}.tar'
    if not archive.exists() or sha256_file(archive) != digest:
        download_verified([(url, digest, archive)])
    marker = target / '.guoapp-source-sha256'
    if marker.exists() and marker.read_text() == digest:
        return
    if target.exists():
        shutil.rmtree(target)
    target.mkdir(parents=True)
    with tarfile.open(archive) as tf:
        members = tf.getmembers()
        root = members[0].name.split('/')[0]
        for member in members:
            if member.name == root:
                continue
            member.name = member.name.removeprefix(root + '/')
            tf.extract(member, target, filter='data')
    marker.write_text(digest)


def dependencies(binary):
    return [line.strip().split(' (compatibility version')[0]
            for line in output('otool', '-L', binary).splitlines()[2:]]


def library_name(path):
    match = re.fullmatch(r'lib([\w-]+?)(?:\.[0-9]+)*\.dylib', Path(path).name)
    if not match:
        raise RuntimeError(f'Unexpected native dependency: {path}')
    name = match[1]
    return name[0].upper() + name[1:]


def build_slice(platform, arch):
    WORK.mkdir(parents=True, exist_ok=True)
    with (WORK / f'{platform}-{arch}.lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return _build_slice(platform, arch)


def _build_slice(platform, arch):
    directory = WORK / f'{platform}-{arch}'
    directory.mkdir(parents=True, exist_ok=True)
    digest = hashlib.sha256()
    for path in sorted((ROOT / 'native/darwin_mpv').glob('*.py')):
        digest.update(path.read_bytes())
    for name in ('apply.py', 'pixelbuffer.inc'):
        digest.update((ROOT / 'native/ios_mpv' / name).read_bytes())
    digest.update(output('xcodebuild', '-version').encode())
    digest.update(str(ROOT).encode())
    key = digest.hexdigest()
    stamp = directory / 'stamp'
    manifest = directory / 'manifest.json'
    if stamp.exists() and stamp.read_text() == key and manifest.exists():
        files = json.loads(manifest.read_text())
        if all((directory / name).is_file() and sha256_file(directory / name) == digest
               for name, digest in files.items()):
            return directory / 'Frameworks'
    legacy, cross = prepare(platform, arch)
    text = cross.read_text()
    for setting in ('c_link_args', 'cpp_link_args', 'objc_link_args', 'objcpp_link_args'):
        pattern = rf'^{setting} = (.+)$'
        match = re.search(pattern, text, re.M)
        values = ast.literal_eval(match[1])
        values += ['-lc++', '-framework', 'IOSurface', '-framework', 'CoreVideo',
                   '-framework', 'VideoToolbox', '-framework', 'AVFoundation']
        if platform != 'macos':
            values += ['-framework', 'OpenGLES']
        text = re.sub(pattern, f'{setting} = {values!r}', text, flags=re.M)
    cross = directory / 'cross.ini'
    if not cross.exists() or cross.read_text() != text:
        cross.write_text(text)
    intermediate = legacy / 'build/intermediate'
    dep_dirs = [p for p in intermediate.glob(f'*_{platform}-{arch}') if (p / 'lib').exists()]
    prefix = directory / 'prefix'
    prefix.mkdir(exist_ok=True)
    sdk = {'ios': 'iphoneos', 'iossimulator': 'iphonesimulator', 'macos': 'macosx'}[platform]
    sdk_path = output('xcrun', '--sdk', sdk, '--show-sdk-path')
    cpu = 'x86_64' if arch == 'amd64' else arch
    triple = (f'{cpu}-apple-macos12.0' if platform == 'macos' else
              f'{cpu}-apple-ios15.5' + ('-simulator' if platform == 'iossimulator' else ''))
    flags = f'-target {triple} -isysroot {sdk_path}'
    env = os.environ.copy()
    env['PKG_CONFIG_LIBDIR'] = str(directory / 'empty-pkgconfig')
    env['PKG_CONFIG_PATH'] = ':'.join(str(p / 'lib/pkgconfig') for p in [prefix, *dep_dirs])
    env['PKG_CONFIG_PATH'] += ':' + str(legacy / 'guoapp-pkgconfig/lib/pkgconfig')
    env['CC'] = f'clang {flags}'
    env['CXX'] = f'clang++ {flags}'
    env['OBJC'] = f'clang {flags}'
    env['OBJCXX'] = f'clang++ {flags}'
    ffmpeg = directory / 'ffmpeg'
    ffmpeg_options = [
        f'--prefix={prefix}', '--enable-cross-compile', '--target-os=darwin',
        f'--arch={cpu}', f'--cc=clang {flags}', f'--cxx=clang++ {flags}',
        f'--extra-cflags={flags}', f'--extra-ldflags={flags} -Wl,-headerpad_max_install_names',
        '--disable-autodetect', '--disable-programs', '--disable-doc', '--disable-debug',
        '--disable-static', '--enable-shared', '--enable-pic', '--disable-avdevice',
        '--disable-encoders', '--disable-muxers', '--disable-x86asm', '--enable-network',
        '--disable-filter=scale_vt', '--enable-version3', '--enable-mbedtls',
        '--enable-libdav1d', '--enable-libxml2', '--enable-zlib', '--enable-videotoolbox',
        '--enable-audiotoolbox', '--pkg-config=pkgconf',
    ]
    ffmpeg_stamp = directory / 'ffmpeg-stamp'
    ffmpeg_key = hashlib.sha256(json.dumps([
        SOURCES['ffmpeg'], ffmpeg_options, output('xcodebuild', '-version'),
        env['PKG_CONFIG_PATH'],
    ]).encode()).hexdigest()
    if not ffmpeg_stamp.exists() or ffmpeg_stamp.read_text() != ffmpeg_key:
        unpack('ffmpeg', ffmpeg)
        run('./configure', *ffmpeg_options, cwd=ffmpeg, env=env)
        run('make', f'-j{min(os.cpu_count() or 4, 12)}', cwd=ffmpeg, env=env)
        run('make', 'install', cwd=ffmpeg, env=env)
        ffmpeg_stamp.write_text(ffmpeg_key)
    placebo = directory / 'libplacebo'
    if placebo.exists():
        shutil.rmtree(placebo)
    unpack('libplacebo', placebo)
    unpack('fast_float', placebo / '3rdparty/fast_float')
    unpack('vulkan_headers', placebo / '3rdparty/Vulkan-Headers')
    run('meson', 'setup', 'build', f'--cross-file={cross}', f'--prefix={prefix}',
        '--buildtype=release', '--default-library=static', '--auto-features=disabled',
        '--wrap-mode=nodownload', '-Ddemos=false', '-Dtests=false', '-Ddovi=enabled',
        cwd=placebo, env=env)
    run('meson', 'compile', '-C', 'build', cwd=placebo, env=env)
    run('meson', 'install', '-C', 'build', cwd=placebo, env=env)
    mpv = directory / 'mpv'
    if mpv.exists():
        shutil.rmtree(mpv)
    unpack('mpv', mpv)
    if platform != 'macos':
        run(sys.executable, ROOT / 'native/ios_mpv/apply.py', mpv)
    else:
        from patch_macos import apply
        apply(mpv)
    options = ['-Dlibmpv=true', '-Dcplayer=false', '-Dgpl=false', '-Dbuild-date=false',
               '-Diconv=enabled', '-Duchardet=enabled', '-Dzlib=enabled',
               '-Dgl=enabled', '-Dplain-gl=enabled']
    options += (['-Dcoreaudio=enabled', '-Dcocoa=enabled', '-Dgl-cocoa=enabled',
                 '-Dvideotoolbox-gl=enabled'] if platform == 'macos' else
                ['-Daudiounit=enabled', '-Dios-gl=enabled'])
    run('meson', 'setup', 'build', f'--cross-file={cross}', f'--prefix={prefix}',
        '--buildtype=release', '--auto-features=disabled', '--wrap-mode=nodownload',
        '-Db_lundef=true', *options, cwd=mpv, env=env)
    run('meson', 'compile', '-C', 'build', cwd=mpv, env=env)
    run('meson', 'install', '-C', 'build', cwd=mpv, env=env)
    frameworks = directory / 'Frameworks'
    if frameworks.exists():
        shutil.rmtree(frameworks)
    frameworks.mkdir()
    candidates = {}
    for dep_dir in [prefix, *dep_dirs]:
        for lib in (dep_dir / 'lib').glob('*.dylib'):
            candidates[lib.name] = lib.resolve()
    queue = [prefix / 'lib/libmpv.2.dylib']
    seen = set()
    while queue:
        binary = queue.pop(0).resolve()
        name = library_name(binary)
        if name in seen:
            continue
        seen.add(name)
        framework = frameworks / f'{name}.framework'
        framework.mkdir()
        executable = framework / name
        expected_platform = {'macos': 'MACOS', 'ios': 'IOS', 'iossimulator': 'IOSSIMULATOR'}[platform]
        platforms = re.findall(r'platform (\w+)', output('xcrun', 'vtool', '-show-build', binary))
        if not platforms or any(value != expected_platform for value in platforms):
            raise RuntimeError(f'Wrong Apple platform in {binary}: {platforms}')
        run('lipo', binary, '-verify_arch', cpu)
        shutil.copy2(binary, executable)
        args = ['install_name_tool', '-id', f'@rpath/{name}.framework/{name}']
        for dep in dependencies(binary):
            if dep.startswith(('/System/Library/', '/usr/lib/')):
                continue
            linked = candidates.get(Path(dep).name)
            if linked is None:
                raise RuntimeError(f'Unbundled dependency {dep} in {binary}')
            linked_name = library_name(linked)
            queue.append(linked)
            args += ['-change', dep, f'@rpath/{linked_name}.framework/{linked_name}']
        run(*args, executable)
        info = {'CFBundleExecutable': name, 'CFBundleIdentifier': f'com.guoapp.mpv.{name.lower()}',
                'CFBundleName': name, 'CFBundlePackageType': 'FMWK',
                'CFBundleShortVersionString': VERSIONS['mpv'], 'CFBundleVersion': '1',
                'MinimumOSVersion': '12.0' if platform == 'macos' else '15.5',
                'CFBundleSupportedPlatforms': [{'ios': 'iPhoneOS', 'iossimulator': 'iPhoneSimulator',
                                               'macos': 'MacOSX'}[platform]]}
        (framework / 'Info.plist').write_bytes(plistlib.dumps(info))
        run('codesign', '--force', '--sign', '-', executable)
    (directory / 'versions.json').write_text(json.dumps(VERSIONS, indent=2) + '\n')
    from verify import verify
    verify(frameworks)
    manifest.write_text(json.dumps({str(p.relative_to(directory)): sha256_file(p)
                                   for p in frameworks.rglob('*') if p.is_file()}, indent=2))
    stamp.write_text(key)
    return frameworks


def fetch_prebuilt(platform, arch):
    WORK.mkdir(parents=True, exist_ok=True)
    with (WORK / f'{platform}-{arch}.lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return _fetch_prebuilt(platform, arch)


def _fetch_prebuilt(platform, arch):
    asset, expected_sha256 = PREBUILT_ASSETS[(platform, arch)]
    directory = WORK / f'{platform}-{arch}'
    directory.mkdir(parents=True, exist_ok=True)
    destination = directory / 'Frameworks'
    stamp = directory / 'stamp'
    manifest = directory / 'manifest.json'
    expected_stamp = f'prebuilt:{expected_sha256}'
    if stamp.exists() and stamp.read_text() == expected_stamp and manifest.exists():
        files = json.loads(manifest.read_text())
        if files and all((directory / name).is_file() and sha256_file(directory / name) == digest
                         for name, digest in files.items()):
            return destination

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
            tf.extractall(staging, filter='data')
        extracted = staging / 'Frameworks'
        mpv = extracted / 'Mpv.framework/Mpv'
        if not mpv.is_file():
            raise RuntimeError(f'Missing Frameworks/Mpv.framework/Mpv in {asset}')
        if platform != 'macos' and b'guoapp-ios-pixelbuffer' not in mpv.read_bytes():
            raise RuntimeError(f'Prebuilt Mpv in {asset} lacks the pixel-buffer backend')
        from verify import verify
        verify(extracted)
        if destination.exists():
            shutil.rmtree(destination)
        os.replace(extracted, destination)
        metadata = staging / 'versions.json'
        if metadata.is_file():
            os.replace(metadata, directory / 'versions.json')
    finally:
        if staging.exists():
            shutil.rmtree(staging)

    manifest.write_text(json.dumps({str(p.relative_to(directory)): sha256_file(p)
                                   for p in destination.rglob('*') if p.is_file()}, indent=2))
    stamp.write_text(expected_stamp)
    return destination


def package(frameworks, archive):
    if archive is None:
        return
    archive.parent.mkdir(parents=True, exist_ok=True)
    temporary = archive.with_suffix('.tmp')
    with tarfile.open(temporary, 'w:gz') as tf:
        tf.add(frameworks, arcname='Frameworks')
        metadata = frameworks.parent / 'versions.json'
        if metadata.exists():
            tf.add(metadata, arcname='versions.json')
    os.replace(temporary, archive)
    print(f'{archive} {sha256_file(archive)}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--platform', choices=('ios', 'iossimulator', 'macos'), required=True)
    parser.add_argument('--package', type=Path, help='Archive the complete framework set')
    parser.add_argument('--arch', choices=('arm64', 'amd64', 'universal'), default='arm64')
    parser.add_argument('--from-source', action='store_true')
    options = parser.parse_args()
    if options.platform == 'ios' and options.arch != 'arm64':
        parser.error('iOS devices require arm64')
    if not options.from_source and (options.platform, options.arch) in PREBUILT_ASSETS:
        destination = fetch_prebuilt(options.platform, options.arch)
        package(destination, options.package)
        print(destination)
        return
    if options.arch != 'universal':
        destination = build_slice(options.platform, options.arch)
        package(destination, options.package)
        print(destination)
        return
    slices = [build_slice(options.platform, arch) for arch in ('arm64', 'amd64')]
    destination = WORK / f'{options.platform}-universal/Frameworks'
    (destination.parent / 'stamp').unlink(missing_ok=True)
    (destination.parent / 'manifest.json').unlink(missing_ok=True)
    if destination.exists():
        shutil.rmtree(destination)
    shutil.copytree(slices[0], destination)
    for framework in destination.glob('*.framework'):
        name = framework.stem
        run('lipo', '-create', *(p / framework.name / name for p in slices),
            '-output', framework / name)
        run('codesign', '--force', '--sign', '-', framework)
    (destination.parent / 'versions.json').write_text(json.dumps(VERSIONS, indent=2) + '\n')
    from verify import verify
    verify(destination)
    package(destination, options.package)
    print(destination)


if __name__ == '__main__':
    main()

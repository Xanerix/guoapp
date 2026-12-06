import argparse
import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path

from app_build import app

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description='构建 Linux 应用与 AppImage')
parser.add_argument('--from-source', action='store_true', help='从源码重新构建 libmpv')
options = parser.parse_args()
if platform.system() != 'Linux':
    raise SystemExit('Linux 构建需要在 Linux 环境下执行。')
env = os.environ.copy()
env.setdefault('GOPROXY', 'https://goproxy.cn,direct')
env.setdefault('GOSUMDB', 'off')
flutter = shutil.which('flutter')
if not flutter:
    raise SystemExit('请先将 Flutter SDK 的 bin 目录加入 PATH。')
mpv_command = [sys.executable, str(root / 'native/linux_mpv/build.py'), '--arch', 'x86_64']
if options.from_source:
    mpv_command.append('--from-source')
mpv_result = subprocess.run(mpv_command, cwd=root, env=env, check=True, capture_output=True, text=True)
mpv_lines = [line.strip() for line in mpv_result.stdout.splitlines() if line.strip()]
if mpv_result.stdout:
    print(mpv_result.stdout, end='', flush=True)
mpv_prefix = Path(mpv_lines[-1])
existing_pkg_config = env.get('PKG_CONFIG_PATH', '')
mpv_pkg_config = str(mpv_prefix / 'lib' / 'pkgconfig')
env['PKG_CONFIG_PATH'] = (
    f'{mpv_pkg_config}:{existing_pkg_config}' if existing_pkg_config else mpv_pkg_config
)
env['GUOAPP_LINUX_MPV_DIR'] = str(mpv_prefix)
subprocess.run([sys.executable, str(root / 'scripts' / 'build_native.py'), '--platform', 'linux'],
               cwd=root, env=env, check=True)
subprocess.run([flutter, 'pub', 'get', '--enforce-lockfile'], cwd=root, env=env, check=True)
subprocess.run([flutter, 'build', 'linux', '--release', '--no-pub', *app.flutter_arguments],
               cwd=root, env=env, check=True)
subprocess.run([sys.executable, str(root / 'scripts' / 'package_release.py'), '--platform', 'linux'],
               cwd=root, env=env, check=True)

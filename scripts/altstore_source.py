import argparse
import hashlib
import json
import plistlib
import zipfile
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import quote

ICON_PATH = 'ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png'
TINT_COLOR = '#FF664F'
DEVELOPER_NAME = 'Xanerix'
DISPLAY_NAME = '小果影视'
DESCRIPTION = '影视聚合播放器，支持红果等站源、下载、弹幕与多用户。'

CHANNELS = {
    'stable': {
        'identifier': 'com.guoapp.altstore.stable',
        'name': '小果影视',
        'subtitle': '正式版更新源',
    },
    'nightly': {
        'identifier': 'com.guoapp.altstore.nightly',
        'name': '小果影视 每夜测试版',
        'subtitle': '每日自动构建的测试版更新源',
    },
}


def find_ipa(target):
    path = Path(target)
    if path.is_dir():
        candidates = sorted(path.glob('*-ios-unsigned.ipa'))
        if len(candidates) != 1:
            raise SystemExit(f'{path} 中应恰好有一个未签名 IPA，实际为 {len(candidates)} 个。')
        return candidates[0]
    if not path.is_file():
        raise SystemExit('找不到 IPA：' + str(path))
    return path


def read_info(ipa):
    with zipfile.ZipFile(ipa) as archive:
        try:
            payload = archive.read('Payload/Runner.app/Info.plist')
        except KeyError:
            raise SystemExit('IPA 缺少 Payload/Runner.app/Info.plist。')
    return plistlib.loads(payload)


def required(info, key):
    value = str(info.get(key, '')).strip()
    if not value:
        raise SystemExit('IPA 缺少 ' + key + '。')
    return value


def sha256_file(path):
    digest = hashlib.sha256()
    with path.open('rb') as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def source_url_for(channel, repository, tag, filename):
    encoded = quote(filename, safe='')
    if channel == 'stable':
        return f'https://github.com/{repository}/releases/latest/download/{encoded}'
    return f'https://github.com/{repository}/releases/download/{quote(tag, safe="")}/{encoded}'


def main():
    parser = argparse.ArgumentParser(description='生成 AltStore / SideStore 更新源 JSON')
    parser.add_argument('--channel', choices=sorted(CHANNELS), required=True)
    parser.add_argument('--ipa', required=True, help='IPA 文件或包含单个未签名 IPA 的目录')
    parser.add_argument('--tag', required=True, help='IPA 所在的 Release 标签')
    parser.add_argument('--repository', required=True, help='owner/repo')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--notes-file', type=Path)
    parser.add_argument('--description', default='')
    options = parser.parse_args()

    ipa = find_ipa(options.ipa)
    info = read_info(ipa)
    version = required(info, 'CFBundleShortVersionString')
    build_version = required(info, 'CFBundleVersion')
    bundle_identifier = required(info, 'CFBundleIdentifier')
    minimum_os = str(info.get('MinimumOSVersion', '')).strip() or '15.5'

    description = options.description.strip()
    if options.notes_file and options.notes_file.is_file():
        description = options.notes_file.read_text(encoding='utf-8').strip() or description

    icon_url = f'https://raw.githubusercontent.com/{options.repository}/main/{ICON_PATH}'
    download_url = (
        f'https://github.com/{options.repository}/releases/download/'
        f'{quote(options.tag, safe="")}/{quote(ipa.name, safe="")}'
    )
    release_date = datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    size = ipa.stat().st_size
    channel = CHANNELS[options.channel]
    release = {
        'version': version,
        'buildVersion': build_version,
        'date': release_date,
        'downloadURL': download_url,
        'size': size,
        'sha256': sha256_file(ipa),
        'minOSVersion': minimum_os,
    }
    if description:
        release['localizedDescription'] = description
    app_entry = {
        'name': DISPLAY_NAME,
        'bundleIdentifier': bundle_identifier,
        'developerName': DEVELOPER_NAME,
        'subtitle': channel['subtitle'],
        'localizedDescription': DESCRIPTION,
        'iconURL': icon_url,
        'tintColor': TINT_COLOR,
        'category': 'entertainment',
        'beta': options.channel == 'nightly',
        'version': version,
        'versionDate': release_date,
        'downloadURL': download_url,
        'size': size,
        'screenshots': [],
        'appPermissions': {'entitlements': [], 'privacy': {}},
        'versions': [release],
    }
    if description:
        app_entry['versionDescription'] = description
    source = {
        'name': channel['name'],
        'identifier': channel['identifier'],
        'sourceURL': source_url_for(
            options.channel, options.repository, options.tag, options.output.name
        ),
        'subtitle': channel['subtitle'],
        'description': DESCRIPTION,
        'iconURL': icon_url,
        'website': f'https://github.com/{options.repository}',
        'tintColor': TINT_COLOR,
        'featuredApps': [bundle_identifier],
        'apps': [app_entry],
        'news': [],
    }
    options.output.parent.mkdir(parents=True, exist_ok=True)
    options.output.write_text(
        json.dumps(source, ensure_ascii=False, indent=2) + '\n', encoding='utf-8'
    )
    print(f'{options.channel} 更新源已写入 {options.output}：{version} ({build_version})，{ipa.name}，{release["size"]} 字节')


if __name__ == '__main__':
    main()

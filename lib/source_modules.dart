import 'app_language.dart';

const maxModuleSubscriptions = 16;

String normalizeModuleIndexUrl(String url) {
  final raw = url.trim();
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      raw.length > 2048 ||
      raw.contains(RegExp(r'[\s\\]')) ||
      uri.authority.contains('@')) {
    throw FormatException(tr('请填写不含账号、密码或片段的 HTTPS 索引地址'));
  }
  return uri.normalizePath().toString();
}

class ModuleSubscription {
  const ModuleSubscription({
    required this.name,
    required this.url,
    this.enabled = true,
  });

  factory ModuleSubscription.fromJson(Map<String, dynamic> json) {
    if (json['name'] is! String ||
        json['url'] is! String ||
        (json.containsKey('enabled') && json['enabled'] is! bool)) {
      throw FormatException(tr('仓库信息无效'));
    }
    final name = (json['name'] as String).trim();
    if (name.isEmpty ||
        name.length > 64 ||
        name.contains(RegExp(r'[\x00-\x1f]'))) {
      throw FormatException(tr('仓库名称需为 1 至 64 个字符'));
    }
    return ModuleSubscription(
      name: name,
      url: normalizeModuleIndexUrl(json['url'] as String),
      enabled: json['enabled'] != false,
    );
  }

  final String name;
  final String url;
  final bool enabled;

  Map<String, dynamic> toJson() => {
    'name': name,
    'url': url,
    'enabled': enabled,
  };
}

class DynamicHostPolicy {
  const DynamicHostPolicy({
    required this.mode,
    this.sources = const [],
    this.max = 4,
    this.httpsOnly = true,
    this.includeSubdomains = false,
    this.active = const [],
  });
  factory DynamicHostPolicy.fromJson(Map<String, dynamic> json) =>
      DynamicHostPolicy(
        mode: json['mode'] as String? ?? '',
        sources: (json['sources'] as List? ?? const [])
            .whereType<String>()
            .toList(),
        max: json['max'] as int? ?? 4,
        httpsOnly: json['httpsOnly'] != false,
        includeSubdomains: json['includeSubdomains'] == true,
        active: (json['active'] as List? ?? const [])
            .whereType<String>()
            .toList(),
      );
  final String mode;
  final List<String> sources;
  final int max;
  final bool httpsOnly;
  final bool includeSubdomains;
  final List<String> active;

  bool get isScript => mode == 'script';
  bool get isDiscovered => mode == 'discovered';
}

class SourceModule {
  const SourceModule({
    required this.id,
    required this.name,
    this.version = '',
    this.description = '',
    this.api = 1,
    this.hosts = const [],
    this.dynamicHosts,
    this.capabilities = const [],
    this.adult = false,
    this.installed = false,
    this.indexUrl = '',
    this.previousIndexUrl = '',
    this.bundled = false,
    this.previous = '',
    this.token = '',
    this.error = '',
  });
  factory SourceModule.fromJson(Map<String, dynamic> json) => SourceModule(
    id: json['id'] as String? ?? '',
    name: json['name'] as String? ?? '',
    version: json['version'] as String? ?? '',
    description: json['description'] as String? ?? '',
    api: json['api'] as int? ?? 1,
    hosts: (json['hosts'] as List? ?? const []).whereType<String>().toList(),
    dynamicHosts: json['dynamicHosts'] is Map<String, dynamic>
        ? DynamicHostPolicy.fromJson(
            json['dynamicHosts'] as Map<String, dynamic>,
          )
        : null,
    capabilities: (json['capabilities'] as List? ?? const [])
        .whereType<String>()
        .toList(),
    adult: json['adult'] == true,
    installed: json['installed'] == true,
    indexUrl: json['indexUrl'] as String? ?? '',
    previousIndexUrl: json['previousIndexUrl'] as String? ?? '',
    bundled: json['bundled'] == true,
    previous: json['previous'] as String? ?? '',
    token: json['token'] as String? ?? '',
    error: json['error'] as String? ?? '',
  );
  final String id;
  final String name;
  final String version;
  final String description;
  final int api;
  final List<String> hosts;
  final DynamicHostPolicy? dynamicHosts;
  final List<String> capabilities;
  final bool adult;
  final bool installed;
  final String indexUrl;
  final String previousIndexUrl;
  final bool bundled;
  bool get changesSource => installed && previousIndexUrl != indexUrl;
  final String previous;
  final String token;
  final String error;
}

String describeDynamicHostPolicy(SourceModule module) {
  final policy = module.dynamicHosts;
  if (policy == null) return '';
  final protocol = policy.httpsOnly ? 'HTTPS' : 'HTTP / HTTPS';
  final summary = policy.isScript
      ? (policy.includeSubdomains
            ? tr('模块可自行注册任意 {0} 公网域名及子域名（最多 {1} 个），请仅安装信任来源的模块', [
                protocol,
                policy.max,
              ])
            : tr('模块可自行注册任意 {0} 公网域名（最多 {1} 个），请仅安装信任来源的模块', [
                protocol,
                policy.max,
              ]))
      : (policy.includeSubdomains
            ? tr('由 {0} 动态发现的 {1} 公网域名及子域名（最多 {2} 个）', [
                policy.sources.join(tr('、')),
                protocol,
                policy.max,
              ])
            : tr('由 {0} 动态发现的 {1} 公网域名（最多 {2} 个）', [
                policy.sources.join(tr('、')),
                protocol,
                policy.max,
              ]));
  if (!module.capabilities.contains('account')) return summary;
  return '$summary\n${tr('注意：该模块支持账号登录，账号凭证可能发往动态域名')}';
}

bool isDynamicHostWarning(SourceModule module) {
  final policy = module.dynamicHosts;
  if (policy == null) return false;
  return policy.isScript ||
      !policy.httpsOnly ||
      module.capabilities.contains('account');
}

class ModuleIndexEntry {
  const ModuleIndexEntry({
    required this.id,
    required this.name,
    required this.version,
    this.description = '',
    this.repo = '',
    this.indexUrl = '',
    this.revision = '',
    this.adult = false,
    this.bundled = false,
  });
  factory ModuleIndexEntry.fromJson(Map<String, dynamic> json) =>
      ModuleIndexEntry(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        version: json['version'] as String? ?? '',
        description: json['description'] as String? ?? '',
        repo: json['repo'] as String? ?? '',
        indexUrl: json['indexUrl'] as String? ?? '',
        revision: json['revision'] as String? ?? '',
        adult: json['adult'] == true,
        bundled: json['bundled'] == true,
      );
  final String id;
  final String name;
  final String version;
  final String description;
  final String repo;
  final String indexUrl;
  final String revision;
  String get reminderKey => '$indexUrl|$id';

  bool matches(SourceModule module) =>
      id == module.id &&
      (bundled
          ? module.bundled
          : !module.bundled &&
                indexUrl.isNotEmpty &&
                module.indexUrl == indexUrl);
  final bool adult;
  final bool bundled;
}

class ModuleStore {
  const ModuleStore(this.entries, {this.warning = ''});
  final List<ModuleIndexEntry> entries;
  final String warning;
}

bool isNewerModuleVersion(String latest, String installed) {
  List<int>? parse(String version) {
    final parts = version.split('.').map(int.tryParse).toList();
    return parts.length == 3 && !parts.contains(null)
        ? parts.cast<int>()
        : null;
  }

  final next = parse(latest);
  final current = parse(installed);
  if (next == null) return false;
  if (current == null) return latest != installed;
  for (var index = 0; index < 3; index++) {
    if (next[index] != current[index]) return next[index] > current[index];
  }
  return false;
}

Map<String, String> get moduleCapabilityNames => {
  'search': tr('搜索'),
  'account': tr('账号登录'),
  'suggestions': tr('搜索联想'),
  'recommendations': tr('推荐'),
  'danmaku': tr('弹幕'),
  'devices': tr('设备注册'),
  'rankings': tr('榜单'),
  'seasons': tr('分季'),
  'cover': tr('封面'),
  'metadata': tr('补充信息'),
  'catalogState': tr('目录状态'),
};

String? missingSourceHint(Map<String, int> counts, String unit) {
  final total = counts.values.fold(0, (sum, count) => sum + count);
  return total == 0
      ? null
      : tr('有 {0} {1}来自未安装的站源，在 我的 › 模块 安装后恢复显示', [total, unit]);
}

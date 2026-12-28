import 'app_language.dart';

part 'native_messages_en.dart';

String localizeNativeMessage(String message) =>
    englishActive ? _translate(message, 0) : message;

final _hasChinese = RegExp(r'[一-鿿]');

String _translate(String message, int depth) {
  final exact = _nativeEnglish[message];
  if (exact != null) return exact;
  if (depth >= 8 || !_hasChinese.hasMatch(message)) return message;

  String nested(String value) => _translate(value, depth + 1);
  for (final MapEntry(:key, :value) in _catalogWarnings.entries) {
    if (message.endsWith('；$key')) {
      final first = message.substring(0, message.length - key.length - 1);
      return '${nested(first)}; $value';
    }
    if (message.startsWith('$key；')) {
      return '$value; ${nested(message.substring(key.length + 1))}';
    }
  }

  final colon = message.indexOf('：');
  if (colon > 0) {
    final label = message.substring(0, colon);
    final detail = message.substring(colon + 1);
    final prefix = _detailPrefixes[label];
    if (prefix != null) return '$prefix: $detail';
    final wrapper = _errorPrefixes[label];
    if (wrapper != null) return '$wrapper: ${nested(detail)}';
  }
  for (final entry in _patterns.entries) {
    final match = entry.key.firstMatch(message);
    if (match != null) return entry.value(match, nested);
  }
  return message;
}

const _errorPrefixes = {
  '下载连接失败': 'Download connection failed',
  '下载安装包失败': 'Could not download the package',
  '更新服务器请求失败': 'Update server request failed',
  '镜像测速失败': 'Mirror speed test failed',
  'DoH 未返回可用公网地址': 'DoH returned no usable public address',
  'DoH 未返回可用公网 IPv4 地址': 'DoH returned no usable public IPv4 address',
  '浏览器指纹客户端初始化失败': 'Could not initialize the browser fingerprint client',
};

const _detailPrefixes = {
  '无法读取视频保存目录': 'Could not read the video folder',
  '无法检查目标目录': 'Could not check the destination folder',
  '无法确定本机在局域网中的地址': 'Could not determine the local network address',
  '无法开启局域网投屏服务': 'Could not start the local network casting service',
  'manifest.json 无法解析': 'Could not parse manifest.json',
  '云更新包标识不符': 'Cloud update package ID mismatch',
  '云更新包接口版本与槽位不一致': 'Cloud update package API version does not match the slot',
  '云更新包版本与清单不一致': 'Cloud update package version does not match the manifest',
  '导航源重定向目标不允许': 'Redirect from discovery source not allowed',
  'dynamicHosts.sources 地址无效': 'Invalid dynamicHosts.sources URL',
  'dynamicHosts.sources 协议不允许': 'Protocol not allowed in dynamicHosts.sources',
  'dynamicHosts.sources 不支持非标准端口':
      'Nonstandard ports are not supported in dynamicHosts.sources',
  'dynamicHosts.sources 路径无效': 'Invalid dynamicHosts.sources path',
  'dynamicHosts.sources 格式无效': 'Invalid dynamicHosts.sources format',
  '动态域名格式无效': 'Invalid dynamic host format',
  '动态域名不能使用 IP 地址': 'Dynamic hosts cannot use IP addresses',
  '动态域名须包含完整域名后缀': 'Dynamic hosts require a full domain suffix',
  '动态域名包含非法字符': 'Invalid characters in dynamic host',
  '动态域名不能使用保留后缀': 'Dynamic hosts cannot use reserved suffixes',
  '动态域名必须使用公网顶级域名': 'Dynamic hosts require a public top-level domain',
  '动态域名不能是公共后缀': 'Dynamic hosts cannot be public suffixes',
};

String _httpError(RegExpMatch match, String Function(String) nested) {
  final reason = match[2];
  final seconds = match[3];
  final detail = reason == null ? '' : ': ${nested(reason)}';
  final retry = seconds == null
      ? ''
      : '. Try again in $seconds ${seconds == '1' ? 'second' : 'seconds'}';
  return '${match[1]}$detail$retry';
}

String _mirrorErrors(String errors, String Function(String) nested) =>
    errors.split('；').map(nested).join('; ');

final _patterns = <RegExp, String Function(RegExpMatch, String Function(String))>{
  RegExp(
    r'^(\S+ HTTP \d{3})(?:：(Cloudflare 拒绝了当前请求|站点要求浏览器验证，当前请求无法通过))?(?:，请在 (\d+) 秒后重试)?$',
  ): _httpError,
  RegExp(r'^媒体服务器返回 HTTP (\d{3})，请稍后重试$'): (m, _) =>
      'The media server returned HTTP ${m[1]}. Try again later',
  RegExp(r'^视频服务器不支持按位置读取（HTTP (\d{3})）$'): (m, _) =>
      'The video server does not support range requests (HTTP ${m[1]})',
  RegExp(r'^海报请求失败：HTTP (\d{3})$'): (m, _) =>
      'Poster request failed: HTTP ${m[1]}',
  RegExp(r'^检查更新失败：HTTP (\d{3})$'): (m, _) =>
      'Update check failed: HTTP ${m[1]}',
  RegExp(r'^使用统计失败：HTTP (\d{3})$'): (m, _) =>
      'Usage report failed: HTTP ${m[1]}',
  RegExp(r'^下载地址返回的类型是 (.{0,67})，不是视频，请刷新下载地址后重试$'): (m, _) =>
      'The download URL returned ${m[1]} instead of video. Refresh the URL and try again',
  RegExp(r'^视频用了暂不支持的加密方式 (.{4})$'): (m, _) =>
      'Unsupported video encryption method: ${m[1]}',
  RegExp(r'^连接不上投屏设备「(.+)」：(.+)$'): (m, nested) =>
      'Could not connect to casting device “${m[1]}”: ${nested(m[2]!)}',
  RegExp(r'^投屏设备「(.+)」拒绝了 (\w+) 操作（(.+)）$'): (m, _) =>
      'Casting device “${m[1]}” rejected ${m[2]} (${m[3]!.replaceFirst(RegExp(r'^错误码 '), 'error code ')})',
  RegExp(r'^榜单刷新失败（(.+)），显示上次取得的榜单。$'): (m, nested) =>
      'Could not refresh rankings (${nested(m[1]!)}). Showing the previous rankings.',
  RegExp(r'^不支持的榜单站源 (\S+)$'): (m, _) => 'Unsupported rankings source: ${m[1]}',
  RegExp(r'^获取播放凭证失败: (.+)$'): (m, nested) =>
      'Could not get the playback token: ${nested(m[1]!)}',
  RegExp(r'^获取播放列表失败: (.+)$'): (m, nested) =>
      'Could not get the playlist: ${nested(m[1]!)}',
  RegExp(r'^获取([^\r\n:：；/]{1,128})播放列表失败：(.+)$'): (m, nested) =>
      'Could not get the playlist from ${m[1]}: ${nested(m[2]!)}',
  RegExp(r'^([^\r\n:：；/]{1,128})播放列表无效，请重新解析播放$'): (m, _) =>
      'Invalid playlist from ${m[1]}. Reload the video',
  RegExp(r'^([^\r\n:：；/]{1,128})未返回有效播放地址，请刷新详情后重试$'): (m, _) =>
      '${m[1]} returned no valid playback URL. Refresh the details and try again',
  RegExp(r'^([^\r\n:：；/]{1,128}) 未返回有效播放地址，请刷新章节或确认站点访问权限$'): (m, _) =>
      '${m[1]} returned no valid playback URL. Refresh the episodes or check site access',
  RegExp(r'^([^\r\n:：；/]{1,128})请求失败：已尝试 (\d+) 个域名，最后错误：(.+)$'): (m, nested) =>
      '${m[1] == '站源' ? 'Source' : m[1]} request failed after trying ${m[2]} domains. Last error: ${nested(m[3]!)}',
  RegExp(r'^无法创建([^\r\n:：；/]{1,128})请求$'): (m, _) =>
      'Could not create a request for ${m[1]}',
  RegExp(r'^([^\r\n:：；/]{1,128})接口重定向地址异常$'): (m, _) =>
      'Invalid API redirect URL for ${m[1]}',
  RegExp(r'^([^\r\n:：；/]{1,128})返回的数据过大或读取失败$'): (m, _) =>
      'The response from ${m[1]} was too large or unreadable',
  RegExp(r'^([^\r\n:：；/]{1,128})连接失败：(.+)$'): (m, nested) =>
      'Could not connect to ${m[1]}: ${nested(m[2]!)}',
  RegExp(
    r'^((?:Get|Post|Head|Put|Delete|Patch|Options) "[^"]+": )(.+)$',
  ): (m, nested) =>
      '${m[1]}${nested(m[2]!)}',
  RegExp(r'^资源 (\S+) 连接失败: (.+)（备用 DNS 查询失败：(.+)）$'): (m, nested) =>
      'Could not connect to ${m[1]}: ${nested(m[2]!)} (fallback DNS lookup failed: ${nested(m[3]!)})',
  RegExp(r'^资源 (\S+) 连接失败: (.+)（备用 DNS 没有查到可再尝试的地址）$'): (m, nested) =>
      'Could not connect to ${m[1]}: ${nested(m[2]!)} (fallback DNS returned no other addresses)',
  RegExp(r'^资源 (\S+) 连接失败: (.+)（已尝试备用 DNS 地址，原始域名重试失败）$'): (m, nested) =>
      'Could not connect to ${m[1]}: ${nested(m[2]!)} (tried fallback DNS addresses and retried the original host)',
  RegExp(r'^资源 (\S+) 连接失败: (.+)（已尝试备用 DNS 地址）$'): (m, nested) =>
      'Could not connect to ${m[1]}: ${nested(m[2]!)} (tried fallback DNS addresses)',
  RegExp(r'^资源 (\S+) 连接失败（备用 DNS 查询失败：(.+)）: (.+)$'): (m, nested) =>
      'Could not connect to ${m[1]} (fallback DNS lookup failed: ${nested(m[2]!)}): ${nested(m[3]!)}',
  RegExp(r'^资源 (\S+) 连接失败（备用 DNS 没有查到可再尝试的地址）: (.+)$'): (m, nested) =>
      'Could not connect to ${m[1]} (fallback DNS returned no other addresses): ${nested(m[2]!)}',
  RegExp(r'^资源 (\S+) 连接失败（已尝试备用 DNS 地址，原始域名重试失败）: (.+)$'): (m, nested) =>
      'Could not connect to ${m[1]} (tried fallback DNS addresses and retried the original host): ${nested(m[2]!)}',
  RegExp(r'^资源 (\S+) 连接失败（已尝试备用 DNS 地址）: (.+)$'): (m, nested) =>
      'Could not connect to ${m[1]} (tried fallback DNS addresses): ${nested(m[2]!)}',
  RegExp(r'^非公网地址：([\da-fA-F:.]+)$'): (m, _) => 'Non-public address: ${m[1]}',
  RegExp(r'^保留地址：([\da-fA-F:.]+)$'): (m, _) => 'Reserved address: ${m[1]}',
  RegExp(r'^CDN 返回((?:非公网|保留)地址：\S+|地址无效)$'): (m, nested) =>
      'CDN response: ${nested(m[1]!)}',
  RegExp(r'^拒绝连接((?:非公网|保留)地址：\S+|地址无效)$'): (m, nested) =>
      'Connection refused: ${nested(m[1]!)}',
  RegExp(r'^域名 (\S+) 没有可用的公网地址$'): (m, _) =>
      'No usable public address for ${m[1]}',
  RegExp(r'^域名 (\S+) 解析到((?:非公网|保留)地址：\S+|地址无效)$'): (m, nested) =>
      'DNS result for ${m[1]}: ${nested(m[2]!)}',

  RegExp(r'^读取模块索引失败：(.+)$'): (m, nested) =>
      'Could not read the module index: ${_mirrorErrors(m[1]!, nested)}',
  RegExp(r'^下载 (.+) 的 (manifest\.json|main\.js) 失败：(.+)$'): (m, nested) =>
      'Could not download ${m[2]} for ${m[1]}: ${_mirrorErrors(m[3]!, nested)}',
  RegExp(r'^索引格式为第 (-?\d+) 版，请更新应用$'): (m, _) =>
      'Index format version ${m[1]}. Update the app',
  RegExp(r'^索引里的 (\S+) 实际是模块 (\S+)$'): (m, _) =>
      'Index entry ${m[1]} points to module ${m[2]}',
  RegExp(r'^安装包没有内置 (\S+)$'): (m, _) => 'This build does not include ${m[1]}',
  RegExp(r'^模块索引里没有 (\S+)$'): (m, _) => 'Module ${m[1]} not found in the index',
  RegExp(r'^内置模块 (\S+) 的清单无效$'): (m, _) =>
      'Invalid manifest for built-in module ${m[1]}',
  RegExp(r'^云更新清单为第 (-?\d+) 版，当前应用不支持$'): (m, _) =>
      'Unsupported cloud update manifest version: ${m[1]}',
  RegExp(r'^检查 (\S+) 云更新失败：无可用服务器$'): (m, _) =>
      'Could not check for cloud updates for ${m[1]}: no servers available',
  RegExp(r'^检查 (\S+) 云更新失败：(.+)$'): (m, nested) =>
      'Could not check for cloud updates for ${m[1]}: ${_mirrorErrors(m[2]!, nested)}',
  RegExp(r'^下载 (\S+) 云更新失败：(.+)$'): (m, nested) =>
      'Could not download the cloud update for ${m[1]}: ${_mirrorErrors(m[2]!, nested)}',
  RegExp(r'^文件超过 (\d+) (KB|MB)$'): (m, _) => 'File exceeds ${m[1]} ${m[2]}',
  RegExp(r'^安装包超过 (\d+) MB$'): (m, _) => 'Package exceeds ${m[1]} MB',
  RegExp(r'^(main\.js|manifest\.json) 超过 (\d+) (KB|MB)$'): (m, _) =>
      '${m[1]} exceeds ${m[2]} ${m[3]}',
  RegExp(r'^无法解压 (main\.js|manifest\.json)$'): (m, _) =>
      'Could not extract ${m[1]}',
  RegExp(r'^不支持的模块运行时 (".*")$'): (m, _) =>
      'Unsupported module runtime: ${m[1]}',
  RegExp(r'^模块接口版本为 (-?\d+)，当前应用支持 (\d+)~(\d+)$'): (m, _) =>
      'Module API version ${m[1]}. This app supports versions ${m[2]}–${m[3]}',
  RegExp(r'^未知的模块能力 (".*")$'): (m, _) => 'Unknown module capability: ${m[1]}',
  RegExp(r'^模块文件夹名应与标识 (".*") 一致$'): (m, _) =>
      'The module folder name must match ID ${m[1]}',
  RegExp(r'^模块标识或别名 (".*") 与已有站源 (".*") 重复$'): (m, _) =>
      'Module ID or alias ${m[1]} conflicts with existing source ${m[2]}',
  RegExp(r'^模块未导出函数 (\w+)$'): (m, _) =>
      'Module does not export function ${m[1]}',
  RegExp(r'^模块函数 (\w+) 不能是异步函数$'): (m, _) =>
      'Module function ${m[1]} cannot be asynchronous',
  RegExp(r'^重定向解析数量超过上限 (\d+)$'): (m, _) =>
      'Redirect resolution limit exceeded: ${m[1]}',
  RegExp(r'^模块清单未声明访问 (\S+)$'): (m, _) =>
      'The module manifest does not declare access to ${m[1]}',
  RegExp(r'^不支持的 dynamicHosts\.mode (".*")$'): (m, _) =>
      'Unsupported dynamicHosts.mode: ${m[1]}',
  RegExp(r'^dynamicHosts\.max 须在 1 到 (\d+) 之间$'): (m, _) =>
      'dynamicHosts.max must be between 1 and ${m[1]}',
  RegExp(r'^dynamicHosts\.sources 中的 (\S+) 须同时声明在 hosts 中$'): (m, _) =>
      'Declare ${m[1]} in both dynamicHosts.sources and hosts',
  RegExp(r'^动态域名数量超过上限 (\d+)$'): (m, _) =>
      'Dynamic host limit exceeded: ${m[1]}',
  RegExp(r'^动态域名 (\S+) 已被站源 (\S+) 静态声明$'): (m, _) =>
      'Dynamic host ${m[1]} is already a static host of source ${m[2]}',
  RegExp(r'^动态域名 (\S+) 未由清单声明的导航源发现$'): (m, _) =>
      'Dynamic host ${m[1]} was not found by a discovery source in the manifest',
  RegExp(r'^动态域名 (\S+) 仅允许 HTTPS 访问$'): (m, _) =>
      'Dynamic host ${m[1]} requires HTTPS',
  RegExp(r'^动态域名 (\S+) 不支持非标准端口$'): (m, _) =>
      'Dynamic host ${m[1]} does not support nonstandard ports',
  RegExp(
    r'^coverDecrypt\.padding 只支持 (?:none 或 pkcs7|pkcs7 或 none)，不支持 (".*")$',
  ): (m, _) =>
      'coverDecrypt.padding supports only none or pkcs7, not ${m[1]}',
  RegExp(r'^coverDecrypt\.key 须为 1 到 (\d+) 字节的十六进制字符串$'): (m, _) =>
      'coverDecrypt.key must be a hex string of 1 to ${m[1]} bytes',
  RegExp(
    r'^coverDecrypt 只支持 aes-cbc、aes-ecb、xor 或 text-xor，不支持 (".*")$',
  ): (m, _) =>
      'coverDecrypt supports only aes-cbc, aes-ecb, xor or text-xor, not ${m[1]}',
  RegExp(r'^coverDecrypt 最多声明 (\d+) 条规则$'): (m, _) =>
      'coverDecrypt allows up to ${m[1]} rules',
};

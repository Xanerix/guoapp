part of 'native_messages.dart';

const _catalogWarnings = {
  '推荐位置已失效，请刷新推荐':
      'Your position in recommendations has expired. Refresh recommendations',
  '剧库超过本地保存上限（32 MiB），新内容尚未保存，已暂停继续加载':
      'The library exceeds the local storage limit (32 MiB). New content was not saved and loading has paused',
  '剧库尚未保存，最新结果仅在本次运行中保留；请检查剩余空间和存储权限后重试保存':
      'The library could not be saved. New results are only available for this session. Check free space and storage permissions, then try saving again',
};

const _nativeEnglish = <String, String>{
  '不支持的 HLS 媒体处理规则': 'Unsupported HLS media transform',
  'HLS 包装数据无效或超过大小限制': 'Invalid or oversized wrapped HLS data',
  '本地核心处理失败，请重试': 'The local core failed. Please try again',
  '应用核心尚未就绪，请重新打开应用': 'The app core is not ready. Reopen the app',
  '请求格式无效': 'Invalid request format',
  '请求标记无效': 'Invalid request ID',
  '正在处理的请求较多，请稍后重试': 'Too many requests in progress. Try again later',
  '不支持的应用操作': 'Unsupported app action',
  '无痕模式无效': 'Invalid incognito mode',
  '应用数据目录无效': 'Invalid app data folder',
  '应用缓存目录无效': 'Invalid app cache folder',
  '内容超过大小限制': 'Content exceeds the size limit',
  '当前版本不包含此站源': "This version doesn't include this source",
  '请选择有效站源': 'Select a valid source',
  '无法读取站源返回的数据': 'Could not read the data returned by the source',
  '站源需要登录': 'Sign in to this source to continue',
  '站源内容不可用': 'Source content unavailable',
  '站源暂未返回内容分类，请稍后重试': 'The source returned no categories. Try again later',
  '站源暂未返回剧集，请稍后刷新': 'The source returned no dramas. Refresh later',
  '内容分类无效': 'Invalid content category',
  '搜索分类无效': 'Invalid search category',
  '剧集信息无效': 'Invalid drama info',
  '剧集信息无效，请刷新剧库': 'Invalid drama info. Refresh the library',
  '无效的剧集 ID': 'Invalid drama ID',
  '该剧暂时没有可播放的分集': 'No episodes are available to play right now',
  '榜单页码无效': 'Invalid rankings page number',
  '暂时没有新的推荐，已保留上次位置；可重试或刷新推荐':
      'No new recommendations. Your position was kept. Retry or refresh recommendations',
  ..._catalogWarnings,

  '海报地址无效': 'Invalid poster URL',
  '海报正在加载，请稍后重试': 'Poster loading. Try again later',
  '海报重定向地址无效': 'Invalid poster redirect URL',
  '海报文件过大': 'Poster file too large',
  '站源未返回有效海报': 'The source returned no valid poster',
  '该站源暂无封面补齐接口': 'This source cannot fetch missing posters',
  'HEIC 数据不完整': 'Incomplete HEIC data',
  'HEIC 字段长度无效': 'Invalid HEIC field length',
  'HEIC 容器结构无效': 'Invalid HEIC container structure',
  'HEIC 容器头不完整': 'Incomplete HEIC container header',
  'HEIC 容器长度无效': 'Invalid HEIC container length',
  '不是支持的 HEIC 封面': 'Unsupported HEIC poster',
  'HEIC 缺少图片元数据': 'Missing HEIC image metadata',
  'HEIC 主图片标识无效': 'Invalid HEIC primary image ID',
  'HEIC 图片信息无效': 'Invalid HEIC image info',
  'HEIC 图片信息不完整': 'Incomplete HEIC image info',
  'HEIC 封面不是独立的 HEVC 图片': 'The HEIC poster is not a standalone HEVC image',
  'HEIC 主图片不存在': 'Missing HEIC primary image',
  'HEIC 图片属性无效': 'Invalid HEIC image property',
  'HEIC 属性索引越界': 'HEIC property index out of bounds',
  'HEIC 图片尺寸无效': 'Invalid HEIC image dimensions',
  'HEIC 图片方向无效': 'Invalid HEIC image orientation',
  'HEIC 编码信息或图片尺寸无效': 'Invalid HEIC encoding info or image dimensions',
  'HEIC 图片位置无效': 'Invalid HEIC image location',
  'HEIC 不支持外部图片引用': 'External HEIC image references are not supported',
  'HEIC 图片偏移越界': 'HEIC image offset out of bounds',
  'HEIC 图片长度越界': 'HEIC image length out of bounds',
  'HEIC 图片数据缺失': 'Missing HEIC image data',
  'HEIC 解码配置无效': 'Invalid HEIC decoder configuration',
  'HEIC 编码数据长度无效': 'Invalid HEIC encoded data length',
  'HEIC 解码配置过大': 'HEIC decoder configuration too large',
  'HEIC 解码配置不完整': 'Incomplete HEIC decoder configuration',
  'HEIC 图片编码不完整': 'Incomplete HEIC image encoding',
  '弹幕时间范围无效': 'Invalid danmaku time range',
  '本集暂不支持弹幕': "Danmaku isn't available for this episode",
  '该站源暂不支持弹幕': "Danmaku isn't available for this source",
  '视频尚未下载完成，暂不能缓存弹幕': 'Finish downloading the video before caching danmaku',
  '缺少视频时长信息，无法缓存弹幕': 'Cannot cache danmaku without the video duration',
  '弹幕页数超出上限': 'Danmaku page limit exceeded',
  '弹幕数据超过保存上限': 'Danmaku exceeds the storage limit',
  '下载任务已变更，取消保存弹幕': 'The download changed. Danmaku was not saved',
  '无法创建弹幕缓存目录，请检查存储空间':
      'Could not create the danmaku cache folder. Check free space',
  '无法保存弹幕文件，请检查存储空间': 'Could not save danmaku. Check free space',

  '设备不支持视频投屏': 'This device does not support video casting',
  '投屏设备已失效，请重新搜索': 'Casting device no longer available. Search again',
  '当前没有正在进行的投屏': 'No active casting session',
  '不支持的投屏操作': 'Unsupported casting action',
  '站源未返回有效的播放地址': 'The source returned no valid playback URL',
  '该集没有其他可用的播放线路': 'No other playback routes are available for this episode',
  '无法初始化播放会话': 'Could not start a playback session',
  '播放会话已过期': 'Playback session expired',
  '播放凭证已过期，请重新解析播放': 'Playback token expired. Reload the video',
  '播放线路已失效，请重新解析播放': 'Playback route expired. Reload the video',
  '播放凭证刷新失败': 'Could not refresh the playback token',
  '媒体重定向过多': 'Too many media redirects',
  '无法初始化本机播放器': 'Could not initialize the local player',
  '播放列表中的媒体地址无效': 'Invalid media URL in the playlist',
  '播放列表中的附属地址无效': 'Invalid resource URL in the playlist',
  '播放已结束': 'Playback ended',
  '媒体地址无效': 'Invalid media URL',
  '读取媒体失败，请重试': 'Could not read media. Please try again',
  '读取本地媒体失败，请重试': 'Could not read local media. Please try again',
  '播放列表过大或读取失败': 'Playlist too large or unreadable',
  '播放列表无效': 'Invalid playlist',
  '站源未返回有效的播放列表，链接可能已失效':
      'The source returned no valid playlist. The link may have expired',
  '站点未返回有效 M3U8，可能需要登录或链接已失效':
      'The site returned no valid M3U8 playlist. You may need to sign in or the link may have expired',
  '加密视频的文件结构无法识别': 'Unrecognized encrypted video file structure',
  '视频解密密钥无效': 'Invalid video decryption key',

  '下载模块尚未就绪': 'Download manager not ready',
  '下载目录正在迁移，请稍后重试': 'Moving the download folder. Try again later',
  '下载目录正在处理，请稍后重试': 'Download folder busy. Try again later',
  '下载目录正在迁移或队列已关闭，请稍后重试':
      'The download folder is being moved or the queue is closed. Try again later',
  '下载任务不存在，请刷新列表': 'Download not found. Refresh the list',
  '请选择 1 至 500 个下载任务': 'Select 1 to 500 downloads',
  '批量下载操作无效': 'Invalid batch download action',
  '操作已停止，尚未处理此任务': 'Operation stopped before this task was processed',
  '只能清理已完成的下载任务，未完成的分集请先暂停或取消':
      'Only completed downloads can be cleared. Pause or cancel unfinished episodes first',
  '文件正在使用或无法删除，请退出播放后重试':
      'The file is in use or cannot be deleted. Stop playback and try again',
  '文件已删除，记录尚未清理，请重试': 'File deleted, but the record remains. Please try again',
  '该集不需要处理，请刷新列表': 'This episode needs no processing. Refresh the list',
  '该集正在处理': 'This episode is being processed',
  '下载文件不完整，点击重试重新下载': 'Incomplete file. Tap Retry to download it again',
  '无效的处理结果': 'Invalid processing result',
  '该集没有正在进行的处理': 'This episode is not being processed',
  '文件无法删除，请稍后重试': 'Could not delete the file. Try again later',
  '转换失败，点击重试': 'Conversion failed. Tap to retry',
  '无法保存视频文件，点击重试': 'Could not save the video. Tap to retry',
  '播放列表存在循环引用': 'The playlist contains a circular reference',
  '播放列表嵌套过多': 'Too many nested playlists',
  '下载播放列表无效': 'Invalid download playlist',
  '播放列表没有结束标记，可能是直播或尚未结束，暂不支持下载':
      'Cannot download a playlist without an end marker. It may be live or unfinished',
  '播放列表地址无效': 'Invalid playlist URL',
  '分片地址无效': 'Invalid segment URL',
  '内嵌视频密钥无效': 'Invalid embedded video key',
  '分片地址不支持下载': 'Downloads are not supported for this segment URL',
  '视频分片数量过多': 'Too many video segments',
  '暂不支持下载使用变量地址的播放列表': 'Cannot download playlists with variables in URLs',
  '暂不支持离线保存该视频的加密方式':
      'This encryption method does not support offline playback',
  '该视频需要源站授权，暂不支持离线保存':
      'This video requires authorization from the source and cannot be saved offline',
  '播放列表没有可下载的媒体': 'No downloadable media in the playlist',
  '下载地址无效': 'Invalid download URL',
  '无法替换旧的下载文件': 'Could not replace the previous download',
  '无法创建下载文件，请检查存储空间': 'Could not create the download file. Check free space',
  '媒体下载地址无效': 'Invalid media download URL',
  '下载连接 30 秒没有响应，请检查网络后继续':
      'No response for 30 seconds. Check your connection and resume the download',
  '服务器返回了压缩媒体响应，无法安全续传':
      'The server returned compressed media. The download cannot be resumed safely',
  '视频密钥格式无效': 'Invalid video key format',
  '无法写入下载文件，请检查存储空间': 'Could not write to the download file. Check free space',
  '视频密钥过大': 'Video key too large',
  '写入下载文件失败，请检查剩余空间': 'Could not write to the download file. Check free space',
  '媒体文件未接收完整，点击继续下载': 'Incomplete media file. Tap to resume downloading',
  '视频密钥长度无效': 'Invalid video key length',
  '服务器无法恢复下载，请重试': 'The server could not resume the download. Please try again',
  '服务器返回的续传范围不正确，已停止下载':
      'Download stopped because the server returned an incorrect byte range',
  '本地文件缺失或不完整，请重新下载或选择在线播放':
      'The local file is missing or incomplete. Download it again or stream online',
  '下载记录无法解析，原文件已保留': 'Could not parse download records. Original files kept',
  '下载记录条目无效，原索引和文件已保留': 'Invalid download entry. Original index and files kept',
  '无法创建下载目录，请检查存储空间和权限':
      'Could not create the download folder. Check free space and permissions',
  '无法读取下载记录，原文件已保留': 'Could not read download records. Original files kept',
  '下载目录记录无效，原文件已保留': 'Invalid download folder record. Original files kept',
  '下载记录文件信息无效，原索引和文件已保留':
      'Invalid file info in download records. Original index and files kept',
  '下载记录状态无效，原索引和文件已保留':
      'Invalid download status. Original index and files kept',
  '上次下载已暂停，点击继续': 'Previous download paused. Tap to resume',
  '下载记录超过保存上限，原索引已保留':
      'Download records exceed the storage limit. Original index kept',
  '保存下载记录失败，请检查剩余存储空间': 'Could not save download records. Check free space',
  '请选择 1 至 500 集加入下载': 'Select 1 to 500 episodes to download',
  '下载集数无效': 'Invalid episode selection for download',
  '下载队列已满，请先等待完成或清理未完成任务':
      'Download queue full. Wait for downloads to finish or clear unfinished tasks',
  '不支持的下载操作': 'Unsupported download action',
  '下载已中断，点击重试可继续': 'Download interrupted. Tap Retry to resume',
  '该集没有可用的下载地址': 'No download URL available for this episode',
  '本地文件缺失或大小与下载记录不符，请重新下载':
      'The local file is missing or its size differs from the download record. Download it again',

  '缓存目录包含应用数据，无法清理': 'The cache folder contains app data and cannot be cleared',
  '部分缓存正在使用，未能全部清理': 'Some cached files are in use and could not be cleared',
  '请等待下载的分集处理完成后再删除':
      'Wait for downloaded episodes to finish processing before deleting',
  '无法读取下载目录，请检查存储设备':
      'Could not read the download folder. Check the storage device',
  '下载目录中包含符号链接，无法迁移': 'Cannot move a download folder containing symbolic links',
  '请选择有效的保存目录': 'Select a valid save folder',
  '无法打开所选目录': 'Could not open the selected folder',
  '下载记录无法读取，已停止迁移并保留原索引和文件；请先恢复下载记录':
      'Could not read download records. Move stopped and original index and files kept. Restore download records first',
  '请等待下载的分集处理完成后再迁移':
      'Wait for downloaded episodes to finish processing before moving them',
  '新目录不能与原下载目录互相包含':
      'The new and original download folders cannot contain each other',
  '目标中已有应用下载目录，请选择空目录，避免覆盖文件':
      'The destination already contains an app download folder. Select an empty folder to avoid overwriting files',
  '文件迁移未完成，原文件已保留，请检查空间与目录权限':
      'Move incomplete. Original files kept. Check free space and folder permissions',
  '无法创建目标目录，请检查权限或选择其他位置':
      'Could not create the destination folder. Check permissions or select another location',
  '保存下载目录失败，原文件已保留':
      'Could not save the download folder setting. Original files kept',
  '无效的本地任务': 'Invalid local task',
  '无效的本地任务操作': 'Invalid local task action',
  '已有本地任务正在运行，请稍后重试': 'Another local task is running. Try again later',
  '正在合并视频，请等合并完成后再迁移下载目录':
      'Wait for video merging to finish before moving the download folder',
  '正在迁移下载目录，请稍后再合并': 'Moving the download folder. Try merging later',

  '并发应为 1 至 6': 'Set concurrency to a value from 1 to 6',
  '视频缓存上限无效': 'Invalid video cache limit',
  '站源代理设置过多': 'Too many source proxy settings',
  '站源代理设置无效': 'Invalid source proxy settings',
  '代理模式无效': 'Invalid proxy mode',
  '代理地址过长': 'Proxy address too long',
  '请输入有效的 HTTP、HTTPS 或 SOCKS5 代理地址':
      'Enter a valid HTTP, HTTPS or SOCKS5 proxy address',
  '代理端口无效': 'Invalid proxy port',
  '网络与下载设置无法读取，已使用默认值，请重新保存设置':
      'Could not read network and download settings. Defaults restored. Save the settings again',
  '网络与下载设置无效，已使用默认值，请重新保存设置':
      'Invalid network and download settings. Defaults restored. Save the settings again',
  '未能保存网络与下载设置，原设置保持不变':
      'Could not save network and download settings. Previous settings kept',
  '自动读取系统静态代理及环境变量':
      'Automatically read the system proxy and environment variables',
  '系统配置了自动代理脚本，按脚本结果选择代理；脚本取不到结果时改用系统静态代理或环境变量':
      'Use the system proxy script. If it returns no result, use the static system proxy or environment variables',
  '检测到系统自动代理脚本；请配置手动代理或选择直连':
      'System proxy script detected. Configure a manual proxy or select a direct connection',
  '已读取系统静态代理': 'Static system proxy loaded',
  '系统使用自动代理脚本，请在网络设置中配置手动代理或选择直连':
      'The system uses a proxy script. Set a manual proxy or select a direct connection in network settings',
  '系统代理排除列表过长': 'System proxy bypass list too long',
  '当前平台不支持自动代理脚本': 'Proxy scripts are not supported on this platform',
  '自动代理脚本没有返回可用代理': 'The proxy script returned no usable proxy',
  '站源重定向次数过多': 'Too many source redirects',
  '站源接口重定向次数过多': 'Too many source API redirects',
  '站源页面过大': 'Source page too large',
  '站源请求名额已失效': 'Source request slot expired',
  '站源状态名无效': 'Invalid source state name',
  '请求地址无效': 'Invalid request URL',
  '重定向缺少目标地址': 'Missing redirect URL',
  '重定向目标地址无效': 'Invalid redirect URL',
  '重定向次数过多': 'Too many redirects',
  '导航源重定向次数过多': 'Too many redirects from the discovery source',
  'DoH 服务没有返回有效 DNS 记录': 'The DoH service returned no valid DNS records',
  '网络已切换': 'Network changed',
  'DoH 返回无效地址': 'DoH returned an invalid address',
  'DoH 未返回公网地址': 'DoH returned no public addresses',
  'DoH 返回无效 IPv4 地址': 'DoH returned an invalid IPv4 address',
  'DoH 未返回公网 IPv4 地址': 'DoH returned no public IPv4 addresses',
  'CDN 没有可用的公网地址': 'No public CDN addresses available',
  'CDN 返回无效地址': 'The CDN returned an invalid address',
  'Cloudflare 拒绝了当前请求': 'Cloudflare blocked this request',
  '站点要求浏览器验证，当前请求无法通过':
      'The site requires browser verification that this request cannot pass',

  '应用版本号无效': 'Invalid app version',
  '这个安装包没有配置更新服务器，无法检查更新':
      'Cannot check for updates. No update server configured for this build',
  '更新服务器没有返回有效的版本号': 'The update server returned no valid version number',
  '这个安装包没有配置项目地址，无法确认新版本的发布页':
      'Cannot verify the release page. No project URL configured for this build',
  '更新服务器返回的发布页不属于本项目，已忽略': 'Ignored a release page for a different project',
  '这个安装包没有配置项目地址，无法生成镜像下载链接':
      'Cannot create a mirror link. No project URL configured for this build',
  '下载链接不属于本项目，已忽略': 'Ignored a download link for a different project',
  '未配置可用镜像源': 'No usable mirrors configured',
  '所有镜像源均不可用': 'All mirrors unavailable',
  '返回了网页而非安装包': 'Received a web page instead of an installation package',

  '模块返回的播放凭证无效': 'The module returned an invalid playback token',
  '未配置模块更新签名公钥': 'No public key configured for module updates',
  '模块更新签名公钥无效': 'Invalid module update public key',
  '云更新清单格式无效': 'Invalid cloud update manifest format',
  '云更新条目字段无效': 'Invalid cloud update entry fields',
  '云更新包校验和不符': 'Cloud update package checksum mismatch',
  '云更新包签名格式无效': 'Invalid cloud update package signature format',
  '云更新包签名校验失败': 'Cloud update package signature verification failed',
  '模块仓库索引格式无效，请检查订阅地址':
      'Invalid module repository index. Check the subscription URL',
  '模块索引已变化或过期，请刷新仓库': 'The index changed or expired. Refresh the repository.',
  '模块仓库仅支持不含凭据、片段或路径穿越的公网 HTTPS 地址':
      'Use a public HTTPS repository URL without credentials, fragments or path traversal.',
  '模块仓库重定向地址无效': 'Invalid repository redirect',
  '模块来源记录无效，请卸载后重新安装':
      'Invalid module origin. Uninstall and reinstall the module.',
  '不能覆盖内置模块': 'Built-in modules cannot be replaced',
  '不能使用内置模块标识或别名': 'Built-in module IDs and aliases are reserved',
  '未知的模块能力': 'Unknown module capability',
  '模块安装来源无效': 'Invalid module installation source',
  '模块清单与索引的版本、接口或限制级标记不一致':
      'The version, API or content rating differs from the index',
  '更换模块来源需要确认': 'Confirm the change of module source',
  '文件校验不符': 'File checksum mismatch',
  '模块未能加载，详见诊断日志': 'Could not load the module. See the diagnostic log',
  '安装包已失效，请重新选择': 'Package expired. Select it again',
  '模块已写入但未能加载，详见诊断日志':
      'Module saved but could not be loaded. See the diagnostic log',
  '模块标识无效': 'Invalid module ID',
  '请填写以 http:// 或 https:// 开头的安装包地址':
      'Enter a package URL starting with http:// or https://',
  '无法读取所选文件': 'Could not read the selected file',
  '安装包不是有效的 zip 文件': 'The package is not a valid ZIP file',
  '安装包根目录或唯一的文件夹里应有 manifest.json 和 main.js':
      'The package must contain manifest.json and main.js at the root or in a single folder',
  '安装包里缺少 main.js': 'Missing main.js in the package',
  '模块标识只能用小写字母、数字、下划线和连字符，最长 32 个字符':
      'Module IDs can contain up to 32 lowercase letters, digits, underscores or hyphens',
  '模块缺少名称': 'Missing module name',
  '模块缺少 adult 声明': 'Missing adult declaration in the module',
  '媒体鉴权能力与 mediaAuthPaths 须同时声明':
      'Declare media authorization and mediaAuthPaths together',
  'mediaAuthPaths 的每一项须以 / 开头': 'Each mediaAuthPaths entry must start with /',
  '榜单缺少标识、名称或标识重复': 'Missing ranking ID or name, or duplicate ranking ID',
  '声明 searchCategories 时须同时声明 search 能力':
      'searchCategories requires the search capability',
  '搜索分类缺少标识、名称或标识无效重复':
      'Missing search category ID or name, or invalid or duplicate ID',
  'dynamicHosts 需要模块接口版本 2': 'dynamicHosts requires module API version 2',
  'dynamicHosts 的 script 模式不能声明 sources':
      'dynamicHosts script mode does not allow sources',
  'dynamicHosts 的 discovered 模式须声明至少一个 sources':
      'dynamicHosts discovered mode requires at least one entry in sources',
  'dynamicHosts.sources 包含空项': 'Empty entry in dynamicHosts.sources',
  '动态域名无效': 'Invalid dynamic host',
  '模块清单未声明 dynamicHosts': 'Missing dynamicHosts in the module manifest',
  '动态域名请求不能包含认证信息': 'Dynamic host requests cannot include credentials',
  '目标地址无效': 'Invalid destination address',
  'coverDecrypt 能力需要 api 为 2': 'coverDecrypt requires API version 2',
  'coverDecrypt 不能为空数组': 'coverDecrypt cannot be an empty array',
  'coverDecrypt 须为对象或对象数组':
      'coverDecrypt must be an object or an array of objects',
  'coverDecrypt 项无效': 'Invalid coverDecrypt entry',
  'coverDecrypt.limit 不能为负数': 'coverDecrypt.limit cannot be negative',
  'coverDecrypt.key 须为 16、24 或 32 字节的十六进制字符串':
      'coverDecrypt.key must be a 16-, 24- or 32-byte hex string',
  'coverDecrypt.iv 须为 16 字节的十六进制字符串':
      'coverDecrypt.iv must be a 16-byte hex string',
  'coverDecrypt 为 aes-cbc 时不支持 limit':
      'coverDecrypt does not support limit with aes-cbc',
  'coverDecrypt 为 aes-ecb 时不能声明 iv':
      'coverDecrypt does not allow iv with aes-ecb',
  'coverDecrypt 为 aes-ecb 时不支持 limit':
      'coverDecrypt does not support limit with aes-ecb',
  'coverDecrypt 为 xor 时不能声明 iv': 'coverDecrypt does not allow iv with xor',
  'coverDecrypt 为 xor 时不能声明 padding':
      'coverDecrypt does not allow padding with xor',
  'coverDecrypt 为 text-xor 时 key 须为 1 字节的十六进制字符串':
      'coverDecrypt requires a 1-byte hex key with text-xor',
  'coverDecrypt 为 text-xor 时不能声明 iv':
      'coverDecrypt does not allow iv with text-xor',
  'coverDecrypt 为 text-xor 时不能声明 padding':
      'coverDecrypt does not allow padding with text-xor',

  '缓存内容过大': 'Cached content too large',
  '不过期的缓存项过多': 'Too many cache entries without an expiration date',
  '地址无效': 'Invalid address',
  '网页内容过大': 'Web page too large',
  '网页无法解析': 'Could not parse the web page',
  '十六进制内容无效': 'Invalid hex data',
  'Base64 内容无效': 'Invalid Base64 data',
  '随机字节数无效': 'Invalid random byte count',
  'gzip 内容无效': 'Invalid gzip data',
  '解压后内容过大': 'Decompressed content too large',
  'AES-GCM 校验失败': 'AES-GCM authentication failed',
  'ECDH 私钥无效': 'Invalid ECDH private key',
  'ECDH 公钥无效': 'Invalid ECDH public key',
  'ECDH 协商失败': 'ECDH key agreement failed',
  'HKDF 长度无效': 'Invalid HKDF length',
  'AES 密钥长度无效': 'Invalid AES key length',
  'AES 向量或数据长度无效': 'Invalid AES IV or data length',
  'AES-GCM 随机数长度无效': 'Invalid AES-GCM nonce length',
  '需要字符串或字节数组': 'Expected a string or byte array',
  'exclusive 需要一个函数': 'exclusive requires a function',
  'exclusive 不可重入': 'exclusive is not reentrant',
};

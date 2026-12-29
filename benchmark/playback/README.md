# Android 手机播放测试

比较两份工作区时冻结同一份视频、测速入口和 Flutter SDK。第四轮用第三轮结束时的工作区做基线，已包含系统 HttpEngine 的首次接入。第三轮的基线为第二轮手机优化完成时的源码。

## 准备

在独立测试副本中操作。需要 PowerShell、FFmpeg、Python 3.10 以上、Flutter、ADB 和项目已有的 Android 依赖。手机须已授权调试。测试用的包名固定为 `com.guoapp.bench`，请先确认没有同名应用。所有 Android 测速代码仅用于测试副本。

1. 从项目根目录执行 `./benchmark/playback/make_fixture.ps1`。生成一段 24 秒、1080 × 1920、30 帧/秒的 H.264 画面和静音音轨，再切出短集和分段文件。只生成一次，多线程编码会使每次生成的字节略有差异。保持两版使用完全相同的 17 个文件。
2. 把 `benchmark/playback/VideoTimingProbe.kt` 复制到 Android 的 `com/guoapp` 源码目录。在 `ExoPlayerInstance` 初始化里的 `player.addListener(this)` 后面加 `VideoTimingProbe(id, player)`。在 `MainActivity.configureFlutterEngine` 创建 `ExoPlayerBridge` 前调用 `VideoTimingProbe.attach(flutterEngine.dartExecutor.binaryMessenger, "after")`。测试基线时将这里的标记改成 `"before"`。
3. 若要核对实际使用的网络栈，在两版 `transferListener.onTransferStart` 中加入 `if (isNetwork) VideoTimingProbe.mark(id, "transport ${source.javaClass.simpleName} ${dataSpec.position}")`。逐次检查 `transport` 日志，区分 OkHttp、默认数据源和历史版本的 HttpEngine；冷启动可能在预热完成前使用默认数据源。要运行代理组，先按下文构建临时测试库。
4. 用 `adb devices` 找到目标设备，设置本地变量 `$device`。以下示例适用于分别运行两份源码。视频目录准备好前会显示等待画面。

```powershell
$probe = 'com.guoapp.bench'
if (adb -s $device shell pm path $probe) { throw '测试包名已被占用' }
$original = $env:PACKAGE_NAME
try {
    $env:PACKAGE_NAME = $probe
    flutter run --profile --no-resident --no-pub --no-track-widget-creation -d $device --target benchmark/playback_profile.dart
    if ($LASTEXITCODE) { throw '启动失败' }
} finally {
    $env:PACKAGE_NAME = $original
}
$dir = "/sdcard/Android/data/$probe/files/video-fixture"
adb -s $device shell am force-stop $probe
adb -s $device push build/video-lab/media/. "$dir/"
```

## 交替测试

本次实测将新旧两份代码放进同一个独立测试进程入口。基线的 Dart 测试入口用相对路径导入原版 `lib`，旧版 `ExoPlayerBridge` 置于 `com.guoapp.legacy` 包并导入相同的计时器。Dart 按 `PlatformDispatcher.instance.defaultRouteName`、Android 按 `intent.getStringExtra("route")` 判断是否以 `/before` 开头。每次进程只启用对应的一份播放器，计时器版本和路由由统计脚本交叉核对。

每组分别用 `before` 和 `after`，奇数轮先旧后新，偶数轮先新后旧。每组每版重新启动进程。第四轮的完整场景按 `direct`、`detail`、`proxy`、空后缀、`stress`、`jitter`、`controls`、`starts`、`drag`、`coldproxy`、`coldmp4` 的顺序运行。每版每轮 35 项，含 2 项独立复测。切集排查可以单独运行 `switch`。输出文件先暂存再重命名，读取时应核对路由和版本。示例用第 1 轮新版弱网组。

```powershell
$variant = 'after'
$mode = 'stress'
$route = "/$variant$mode"
adb -s $device shell am force-stop $probe
adb -s $device shell am start -W -n "$probe/com.guoapp.MainActivity" --es route $route
```

等界面显示「播放测试完成」后再读取记录，不要取上次进程残留的文件。出现异常时仅查看该测试进程的 `GUO_VIDEO` 日志。每组单独统计，可一次传入同组的多份文件。

```powershell
adb -s $device pull "$dir/last.log" "build/video-lab/$variant-$mode-1.log"
python benchmark/playback/metrics.py "build/video-lab/$variant-$mode-1.log"
```

完成所有测试后，只卸载此次创建的独立测试应用，移除测试副本中的临时探针。常规应用入口不包含播放器逐帧记录。

```powershell
adb -s $device uninstall com.guoapp.bench
```

## 场景和口径

`PlaybackHandle`、`PlaybackSession`、`AndroidExoPlayer`、`PlayerVideo` 和 Media3 在真机上运行。站源解析通常等待 160 毫秒，手机内的独立 Dart isolate 通过回环地址提供视频，每个请求先等 90 毫秒，再分 16 KiB 限速发送。`proxy`、`direct`、`detail`、`coldproxy` 经过项目的 Go 播放代理。所有组均不访问外部站源，开始计时前应用已经打开。

| 路由后缀 | 测试内容 |
| --- | --- |
| 空 | MP4 首帧、拖到 15 秒、从第 1 集跳到第 3 集、播放 1.8 秒后手动下一集、约 6 秒和 3 秒的自动连播、HLS 请求隔离、断流 3 秒 |
| stress | 约 80 毫秒内选第 2、3、1 集，先后断流 3 秒和 4 秒，3 Mbps 加 450 毫秒抖动，2.92 Mbps 加 2 秒中断 |
| starts | 进程首次和再次打开 HLS，详情页预打开，原生打开过程中分别点播放与暂停 |
| controls | 暂停后切集与切集时暂停（下一集无请求标记）、目标集延迟 1.5 秒解析、强制播放器使用低内存配置、同一视频来回拖动 10 次 |
| jitter | 2.8 Mbps 暂停 460 毫秒、3.08 Mbps 早期暂停 550 毫秒、3.16 Mbps 连停 440 和 420 毫秒、4.32 Mbps 在 1.5 倍速下暂停 450 毫秒 |
| proxy | 4.48 Mbps 限速下经本机 Go 代理播放，测试约 3 秒短集、开播 3.8 秒时切集和约 6 秒连续播放 |
| direct | 启用直接播放，从调用应用的 `openDramaDetail` 开始，实际进入详情页和播放页 |
| detail | 直接播放设置关闭，调用详情入口时指定自动播放，同样经过两个真实页面 |
| drag | 在竖屏、横屏、通用控制栏和音频页中分别拖动进度条，核对松手后的播放位置 |
| switch | 单独复测 MP4、手动下一集、快速选集 |
| coldproxy / coldmp4 | 新进程中单独复测代理 3 秒短集连播或普通 MP4 起播及跳转，便于检查初始化时机 |

- 时长取中位数，事件数取总和。每次验证播放集号、输出尺寸、解码事件、计时范围和回退情况。无效日志需先排查再重测。
- 首帧取 [Media3 的首帧回调](https://developer.android.com/reference/androidx/media3/exoplayer/analytics/AnalyticsListener) 给出的渲染时间，转换为与 Dart 单调时钟一致的微秒时间。起播取原生 `isPlaying` 首次为真。两个时间点都不包含应用启动和用户操作系统动画。
- 手动切换和拖动分别记录新画面及恢复播放用时。快速选集以第一次点选为起点，以最后选中的第 1 集为终点。播放中点操作的测试会在视频就绪后再等 500 毫秒核对实际播放状态，然后继续播放以完成解码验证。
- 连播统计原生播放状态退出到恢复的总时间。另取跨集前后 7 帧之间最大的计划出帧间距。该间距用于区分短暂停顿和持续出帧，不能当成屏幕实测刷新率。`startToNextMs` 从请求播放第一集开始，到应用检测到第二集已经开始播放为止，含第一集片长。测试每隔约 20 毫秒检查一次当前集号、播放状态和缓冲状态。
- 卡顿取首次播放后进入缓冲到再次就绪的时间。网络恢复计时从本机服务器恢复发送开始。解码丢帧取 [DecoderCounters](https://developer.android.com/reference/androidx/media3/exoplayer/DecoderCounters) 的 `droppedBufferCount`，主动跳过的帧另计。
- HLS 首集应请求 11 个独立分段，每次的测试标记都应是 `ep1`。每次切集后读取测试存储里的历史记录。手动切换应保存上一集的中途位置，自动切换的进度与片长应相差不足 100 毫秒。
- 切集控制组比较应用暂停意图、Dart 播放状态和原生播放状态。慢解析与低内存场景从跳集开始，分别记录播放器进入空闲与目标集出画面的时间。空闲回调不代表系统已经完成内存回收。
- 反复拖动的目标依次为 15、2、19、3、18、4、20、5、17、1 秒。每次都要求播放器到达目标位置并继续播放。脚本给出各轮中位数，报告另从原始日志合并所有拖动样本计算总中位数。

## 从详情页进入播放

两个详情页入口使用相同的 `a.mp4`。模拟剧集列表等待 220 毫秒，后续是代理组的 160 毫秒模拟地址解析和实际播放。页面调用、轨道选择、播放页进场、解码尺寸、首帧与开始播放分别记录。进场时间以路由动画完成的帧为准，受系统动效设置影响。`settledPlaybackMs` 取进场、首帧和开始播放中最晚的时间。随后检查播放仍在继续、画面宽高比正确、进度实际前进。

前台进入允许访问的详情页后，Android 手机的 ExoPlayer 可在获取列表期间准备解码信息。低内存设备和电视不提前触发。直接播放遇到只有一个已选视频格式、尺寸已知、无旋转且像素宽高比为 1 的预打开视频，先按[已选视频轨道](https://developer.android.com/reference/androidx/media3/common/Tracks.Group)的[格式](https://developer.android.com/reference/androidx/media3/common/Format)布局。实际输出尺寸和首帧仍从解码回调采集。初步布局时间不能计为视频首帧。

## 本机代理与缓冲策略

在 Windows 上使用 Android NDK 28.2.13676358、Go 和 ARM64 手机。在运行独立应用前，在测试副本根目录执行 `./benchmark/playback/build_probe.ps1`。脚本用 Go 的 `-overlay` 接入 `native/fixture.go`，把额外的库放到 `android/app/src/profile/jniLibs/arm64-v8a/`，不改正常播放库。测试完成后移除该目录中本次生成的 `libguo_player_probe.so`。

测试库只接受手机回环地址下的指定模拟视频，禁止跟随重定向。模拟站源等待 160 毫秒后交出视频地址，接下来使用项目里的播放会话、预读、取消和 HTTP 代理代码。两版共用同一份测试库。旧版调用未附带 `queueManaged`，走默认预读路径。新版在适合由队列自行加载的短集里发送该标记。测试时检查日志中的 `request proxy b.mp4`，同一集多次从偏移 0 请求才能记为重复起始请求。偏移 1048576 表示续传，不能算作重复下载。

在正常项目根目录运行过 Profile Kotlin 编译后，可用 JDK 的源码启动模式单独核对缓冲策略。类路径以下方 Android Gradle 插件的目录结构为例。

```powershell
$classes = 'build/app/intermediates/built_in_kotlinc/profile/compileProfileKotlin/classes'
java --class-path $classes benchmark/playback/PlaybackBufferPolicyCheck.java
```

## 拖动与显示帧率

测试应用和视频安装完成后，可使用 PowerShell 7 执行一次拖动测试。示例会在 `build/video-lab/drag` 下写入本轮的应用日志、图层时间和报告周期。脚本只操作 `com.guoapp.bench`，每次使用未占用的轮次和版本组合。

```powershell
./benchmark/playback/capture_drag.ps1 -Device $device -Variant after -Round 1
```

脚本按本机系统的 SurfaceView 层名称筛选。如果其他系统无法识别测试图层，可按上一节交替测试的步骤单独运行 `drag`，不报告屏幕帧率。`metrics.py` 有同名 `.sf` 文件时会检查有效帧数并输出 `screenFps`。松手后的等待 `releaseToPlayMs` 从抬起手指到新画面和继续播放都完成为止。

测试对实际播放器控件发送 Flutter 触摸事件，每次按屏幕帧回调向右移动，预热 20 帧后连续记录 120 帧。横屏页面和通用控制栏在手机画布中使用横向约束。音频页只比较控制界面。日志 `drawWindow` 记录测量区间，`buildUs`、`rasterUs`、`frameUs` 分别保存匹配到的 [Flutter 帧耗时](https://api.flutter.dev/flutter/dart-ui/FrameTiming-class.html)。检查拖动结束时滑块确实移动，松手后播放器回到目标附近。只有定时样本完整、目标位置正确且没有播放错误的测试才纳入统计。

另行统计屏幕呈现时，在运行 `drag` 期间从 `adb shell dumpsys SurfaceFlinger --list` 选取该临时应用的 SurfaceView 图层，约每 0.3 秒记录一次该层 `--latency`。按 [FrameTracker 的输出顺序](https://android.googlesource.com/platform/frameworks/native/+/refs/heads/main/services/surfaceflinger/FrameTracker.cpp#178)，用第三列筛选就绪时间，去掉测量区间首尾各 25 毫秒，过滤无效值，再对第二列实际呈现时间去重排序。有效显示帧率取 `(帧数 - 1) × 10^9 / (最后一帧纳秒 - 第一帧纳秒)`，跨轮取中位数。这个数字描述交互界面的更新频率，不能用来说明 30 帧/秒的视频变成了高帧率视频。

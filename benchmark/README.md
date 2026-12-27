# 离线性能测试

在同一台机器上比较两个版本。第一轮桌面测试的基线为 `96041b0`，第二轮手机测试的基线为第一轮优化后的工作区。把本目录中对应的测试入口和 Go 基准函数放进基线的独立副本，使用相同 SDK、编译模式和窗口大小分别运行。先完成开发指南里的依赖准备。测试入口只使用合成数据。

## Android 播放器

第三、四轮的起播、选集、连播、真实代理、弱网和拖动测试见[手机播放测试](playback/README.md)。测试使用合成视频、独立临时应用和本地限速服务，包含真实解码与首帧回调。

## Android 手机

以下命令使用单独的临时包名。先在当前 PowerShell 会话中设置 `$device` 为 `adb devices` 显示的目标设备编号，并确认手机上没有同名应用。测试过程中保持亮屏，结束后只移除临时应用。

```powershell
$probe = 'com.guoapp.bench'
if (adb -s $device shell pm path $probe) { throw '测试包名已被占用' }
$savedPackageName = $env:PACKAGE_NAME
try {
    $env:PACKAGE_NAME = $probe
    flutter run --profile --no-resident --no-pub --no-track-widget-creation -d $device --target benchmark/phone_profile.dart
} finally {
    $env:PACKAGE_NAME = $savedPackageName
}
```

等界面显示「测试完成」后读取日志。每轮重新启动进程，核对 `device` 的尺寸和缩放，确认只有一条 `done` 且没有 `error`。两版各跑 5 轮，每轮交换先后顺序。

```powershell
$appPid = adb -s $device shell pidof $probe
if (!$appPid) { throw '测试进程已退出' }
adb -s $device logcat -d "--pid=$appPid" -s 'flutter:I' | Select-String 'GUO_PROFILE'
```

- 滑动场景使用实际的三列海报网格和 6 张程序生成的内存图片。每帧向下移动 75 个逻辑像素，共 180 帧。随后连续 100 帧替换屏幕外的末尾卡片，回到顶部后连续 100 帧修改第二张卡片的标题、集数和已看状态。
- 用每次触发操作的时间匹配 Flutter 的帧构建起止时间。每帧都应匹配一次。分别记录构建与光栅化的中位数、平均值和第 95 百分位。构建或光栅化耗时不能直接换算为屏幕显示帧率。
- 如需显示帧率，在日志出现 `presented` 后、下一个场景开始前，用 `adb shell dumpsys SurfaceFlinger --latency` 读取本应用的 SurfaceView 图层。按场景时间和就绪时间筛选，末帧预留 100 毫秒。按 [Android 的 FrameTracker 输出顺序](https://android.googlesource.com/platform/frameworks/native/+/refs/heads/main/services/surfaceflinger/FrameTracker.cpp#178) 取第二列的实际显示时间，去掉无效和重复值。对滑动、可见卡片更新各取最后 90 个实际显示时间，帧率为 `89 × 10^9 / (末帧纳秒 - 首帧纳秒)`。只统计列表动画，不含视频解码。
- 存储场景使用临时目录内的 2,000 条追剧和 300 条历史。分别读取缺少追剧状态的旧记录 7 次、保存单条进度 11 次、增删一部追剧 7 次、重读带完整状态的记录 7 次。每组另记录第一次操作，并在重读时验证条数、播放位置和追剧状态。每隔 1 毫秒采样主线程事件循环，记录操作中最长的采样间隔。这个间隔受系统调度影响。

```powershell
adb -s $device uninstall com.guoapp.bench
```

## Windows 追剧页

```powershell
flutter build windows --release --no-pub --no-track-widget-creation --target benchmark/follow_frames.dart --dart-define=DISABLE_REMOTE_IMAGES=true
$dir = Resolve-Path build/windows/x64/runner/Release
Start-Process -FilePath (Join-Path $dir guoapp.exe) -WorkingDirectory $dir -WindowStyle Hidden -Wait
Get-Content -Raw (Join-Path $dir follow-frames.json)
```

正式出包前需重新编译 `lib/main.dart`。也可在独立的项目副本中测试，避免覆盖常规构建输出。

程序在临时目录初始化 2,000 条追剧，打开实际的桌面追剧页。首屏完成 1 秒后，每帧更改一次输入框内容，按 `s → sx → sxz → sx → s → 山 → 山下 → 山下之 → 山下 → 山` 循环。第一次输入单列，连续输入跳过最初 20 帧，记录接下来的 120 帧。可通过 `--dart-define=FOLLOW_COUNT=5000` 更改剧集数。

- `firstBuildUs` 为第一次输入的 Flutter 帧构建时间。这个场景允许后台准备拼音，未测刚打开页面立即输入。
- `buildUs` 与 `rasterUs` 分别为框架构建和光栅化耗时，单位为微秒。用每帧 16.67 毫秒衡量 60 帧目标，单独统计构建时间超过预算的帧。
- 使用相邻光栅化完成时间计算引擎吞吐量，公式为 `119000000 / (rasterFinishUs.last - rasterFinishUs.first)`。结果可能超过显示器刷新率。不能由此推算实际显示帧率、视频解码帧率或手机表现。
- 每轮应有 120 个计时样本且 `errors` 为空。比较时核对 `view` 和 `dpr`，两版交替运行，各取 5 轮。

## Dart 逻辑层

```powershell
flutter test --no-pub --dart-define=DISABLE_REMOTE_IMAGES=true -r expanded benchmark/workloads_test.dart
```

每个场景预热 5 次，采样 31 次并检查结果，输出中位数和第 95 百分位。使用 Flutter 测试环境，排除启动、网络和真实媒体解码。下载进度场景沿用 5,000 个已完成的任务对象，每轮更改 1 个活动任务。下载解析场景另测每次重新解析 5,000 条记录。弹幕使用 6 个窗口共 540 条数据，每次换入 90 条，500 个屏蔽词中有 1 个命中，验证保留 486 条、屏蔽 54 条。

分页测试连续加载 125 页，每页新增 40 条，从第二页起多返回上一页的 5 条数据，最终保留 5,000 条。资料更新测试每轮改动 100 个标题并核对数量。

## Go 剧库、海报和预加载

```powershell
Set-Location native
go test ./core -run '^$' -bench '^BenchmarkCatalog' -benchmem -benchtime=500ms -count=5
go test ./core -run '^TestPreload' -bench '^(BenchmarkPreloadMedia|BenchmarkCoverResponse|BenchmarkCatalogOpen)$' -benchmem -benchtime=750ms -count=5
```

合并场景为 5,000 条旧记录、40 条新记录，其中 10 条重复。刷新场景用内存模式刷新 5,000 条记录里的前 30 条。快照场景包含 1 个主剧库和 10 个分类，共 10,000 条。只测快照准备，不含编码和磁盘写入。共享快照后，首次修改相应列表时需要复制。分配量以每次操作为单位，与整机内存、应用常驻内存分别统计。

打开剧库使用写入临时目录的 5,000 条 JSON 记录。海报和预加载通过内存模拟 HTTP 响应，分别读取 256 KiB 图片、1 MiB 合法分段，以及忽略分段请求并声明 3 MiB 的整段响应。`read-B/op` 仅统计应用实际读取的响应正文。Android 复测使用相同 NDK、`GOOS=android`、`GOARCH=arm64` 和 `go test -c` 输出的测试程序，通过 `adb` 在临时目录运行。每次只运行指定基准和分段校验，交替执行两版，结束后清理测试程序和空目录。

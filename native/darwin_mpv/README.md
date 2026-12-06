# Apple mpv 构建

macOS 与 iOS 使用同一套固定版本源码：mpv **0.42.0**、FFmpeg **6.1.4**、
libplacebo **7.387.0**。FFmpegKit、Android、Windows、Linux 的依赖不变。
所有下载均校验 SHA256；libplacebo 的 fast_float / Vulkan-Headers 也固定到上游子模块提交。

常规构建默认从仓库 `ios-native-deps` 预发布下载并校验 SHA256 后的完整依赖包。
需要从源码重新编译时（需要完整 Xcode、Python 3.12+、CMake、pkgconf），传入 `--from-source`：

```sh
brew install cmake pkgconf
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r native/darwin_mpv/requirements.txt
python native/darwin_mpv/build.py --from-source --platform ios
python native/darwin_mpv/build.py --from-source --platform macos --arch universal
# 需要模拟器时：
python native/darwin_mpv/build.py --from-source --platform iossimulator --arch universal
```

标准 `scripts/build_ios.py` / `scripts/build_macos.py` 会调用以上入口；
iOS 的 `--simulator` 额外构建模拟器依赖。直接运行 `flutter build` 前也须先准备对应依赖。
生成物位于忽略目录 `native/build/darwin-mpv/`，不修改全局 pub 缓存或 Homebrew mpv。
macOS 支持 arm64 / x86_64，最低系统版本仍为 macOS 12、iOS 15.5。

字体、字幕、TLS、AV1 等依赖复用固定提交的 media-kit v0.6.0 构建脚本及原有兼容补丁。
该构建器仅用于依赖，不再决定 mpv / FFmpeg 版本。FFmpeg 禁用要求 iOS 16 的 scale_vt
滤镜，不影响播放器的 VideoToolbox 解码及自定义像素缓冲区输出。
libplacebo 静态链接，使用 mpv 原有 OpenGL 渲染器；不引入 Vulkan 运行时。

iOS 继续编入 `native/ios_mpv/pixelbuffer.inc`，供 Flutter 纹理和 PiP 使用。
macOS 使用 OpenGL / VideoToolbox 输出。两端上层 Dart 接口和 PiP 连播时钟策略不变。

构建器遍历实际动态链接依赖并一起重定位为 framework。Podfile 在嵌入、签名前替换
**整套**依赖的可执行文件；缺少新依赖时构建直接失败，不回退到 mpv 0.36.0。
不能只拿新版 Mpv 替换旧应用里的单个二进制。

`--package archive.tar.gz` 导出完整 Frameworks 目录。GitHub Actions 的
`Build Apple libmpv dependencies` 为设备、模拟器和 macOS 分别从源码生成完整产物并上传到
`ios-native-deps`；常规应用构建默认下载校验对应平台的完整预编译包并缓存，传入 `--from-source`
可改为本地源码编译。

验证成品及连播：

```sh
python native/darwin_mpv/verify.py build/ios/iphoneos/Runner.app/Frameworks
python native/darwin_mpv/verify.py build/macos/Build/Products/Release/duanju_app.app/Contents/Frameworks
DYLD_FRAMEWORK_PATH="$PWD/native/build/darwin-mpv/macos-universal/Frameworks" \
MPV_QUEUE_INTEGRATION=1 MPV_EXPECTED_VERSION=0.42.0 \
MPV_LIBRARY="$PWD/native/build/darwin-mpv/macos-universal/Frameworks/Mpv.framework/Mpv" \
flutter test test/ios_mpv_queue_player_test.dart
```

macOS 原生渲染检查（传入红色视频，返回实际解码器、渲染帧数及红色像素帧数）：

```sh
clang test/apple_mpv_render_test.c -Wno-deprecated-declarations \
  -I native/build/darwin-mpv/macos-arm64/prefix/include \
  -F native/build/darwin-mpv/macos-universal/Frameworks \
  -framework Mpv -framework OpenGL \
  -Wl,-rpath,"$PWD/native/build/darwin-mpv/macos-universal/Frameworks" \
  -o /tmp/apple-mpv-render-test
/tmp/apple-mpv-render-test /path/to/red-h264.mp4 videotoolbox
/tmp/apple-mpv-render-test /path/to/red-hevc10.mp4 videotoolbox
/tmp/apple-mpv-render-test /path/to/red-hevc10.mp4 no
```

macOS 的 Swift 独立窗口、媒体键、剪贴板桥接不参与 Flutter 播放。
`patch_macos.py` 为上游 0.42.0 的相关调用补齐 Swift 条件编译保护，保留 Cocoa / OpenGL
和 VideoToolbox。链接启用未解析符号检查，确保不会把缺失的桥接函数留到运行时崩溃。

检查 macOS 是否回落到 CPU 拷贝，可给上面的探针加测试专用拦截器：

```sh
clang -dynamiclib -Wno-deprecated-declarations test/apple_mpv_interop_trace.c \
  -I native/build/darwin-mpv/macos-arm64/prefix/include \
  -F native/build/darwin-mpv/macos-universal/Frameworks \
  -framework OpenGL -framework Avutil -framework Swscale \
  -Wl,-rpath,"$PWD/native/build/darwin-mpv/macos-universal/Frameworks" \
  -o /tmp/apple-mpv-interop-trace.dylib
DYLD_INSERT_LIBRARIES=/tmp/apple-mpv-interop-trace.dylib \
  /tmp/apple-mpv-render-test /path/to/red-h264.mp4 auto-safe
# 阳性对照：videotoolbox-copy 应出现硬件帧传输，且不再映射 IOSurface。
DYLD_INSERT_LIBRARIES=/tmp/apple-mpv-interop-trace.dylib \
  /tmp/apple-mpv-render-test /path/to/red-h264.mp4 videotoolbox-copy
```

正常硬解应出现 `iosurfaceMaps > 0`，`hardwareFrameTransfers = 0`，
`softwareScales = 0`。该拦截器仅用于测试，不链接到应用。探针自己读取最终像素用于
颜色断言，这次测试读回不属于应用播放器的帧传输路径。

iOS 的 NV12/BGRA VideoToolbox 帧直接 retain 解码器的 CVPixelBuffer，并交给 Flutter / PiP。
其他格式仍可能进入原有的 BGRA 转换兼容路径。macOS 则把解码帧的 IOSurface 映射为
OpenGL 纹理，在 GPU 上渲染到 Flutter 输出缓冲区；保留无 CPU 下载的硬解路径，
但与 iOS 的原始缓冲区直接复用不同。主动选择兼容硬解或软件解码时不保证直通。

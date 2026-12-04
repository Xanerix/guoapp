# iOS VideoToolbox 原始帧

iOS 和 macOS 的 mpv 版本及完整原生依赖由 [Apple mpv 构建](../darwin_mpv/README.md)
统一管理。旧 `build.py` 入口转调新构建器，不再下载 mpv 0.36.0 的单库预编译包。

iOS 的默认和硬解直通模式优先把 VideoToolbox 像素缓冲区交给 Flutter 纹理及
AVSampleBufferDisplayLayer。兼容模式继续使用软件纹理。设备缺少自定义后端或初始化
失败时，也会使用软件纹理。若解码器退回软件帧或像素格式不支持直接显示，自定义后端
将帧转换为缓冲池管理的 BGRA。

私有 API 名称为 `guoapp-ios-pixelbuffer`。渲染参数 1000 指向包含一个缓冲区指针
和 Double 时间戳的输出记录。mpv 交出一个 retain，Swift 接管并在下一帧释放上一帧
引用。Flutter 和画中画层均可分别持有缓冲区。画中画接收端通过 AVFoundation 的
背压控制提交频率。

`stage_test_app.py` 仅用于依赖版本匹配时的单库实验；跨版本升级请构建完整依赖集。

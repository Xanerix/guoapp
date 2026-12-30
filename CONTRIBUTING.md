# 参与开发

本仓库是应用的界面与 Go 运行时，不含任何站源。环境、构建和架构见 [DEVELOPMENT.md](DEVELOPMENT.md)。

## 界面与运行时

按 DEVELOPMENT.md 编译 Go 核心，再把示例模块 `native/module_example/jsexample` 放进数据目录的 `modules` 下，目录、分类、搜索和详情都能走通，播放会提示不可用。

提交 PR 时：

- 用户能感知的改动在 `CHANGELOG.md` 当前版本一节补一条。
- 界面改动不写单元测试，在 PR 里写清楚在哪个平台、哪个页面验证过。
- 不新增解释性代码注释，靠命名和模块边界表达意图。
- 不要提交 `android/app/src/main/jniLibs` 里的核心库。

本仓库不接受具体站点的代码，站源请做成独立的站源模块。

## 站源模块

站源是运行时加载的 JS 模块。模块作者可独立维护仓库并发布 HTTPS 索引，也可以提供 ZIP 安装包。模块接口与索引格式见 [DEVELOPMENT.md](DEVELOPMENT.md#站源模块)，示例见 `native/module_example/jsexample`。

官方安装包仅内置红果（代码不在本仓库），不预置公开仓库。第三方仓库由用户自行订阅，模块内容、维护和发布问题请联系对应作者。

自行出包时请设置环境变量 `PACKAGE_NAME` 为自己的包名，避免覆盖安装官方版本。

## 模块接口的改动

需要宿主提供新的接口或能力时，欢迎直接提 PR 到本仓库，并在 `CHANGELOG.md` 写明。

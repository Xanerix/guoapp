# 小果影视 · 桌面 UI 规范

面向用鼠标和键盘找剧、追剧与续播的观众，桌面内容页采用中等密度的海报网格和轻量页头，页面直接切换，仅保留必要的控件反馈，支持浅色、深色及纯黑深色。

以追剧、历史页为对齐参照。统一使用 Flutter Material 3 和项目组件；分段选择沿用 `DesktopSegmentedControl`。下列标准用于新增或修改的桌面界面，旧页面逐页验收。尺寸均为 Flutter 逻辑像素，字号按文字缩放 100% 计。

## 主题与验收标准

入口：[AppTheme](lib/ui/theme/app_theme.dart) 管理 `ColorScheme`、`TextTheme` 和组件主题，[app_tokens.dart](lib/ui/theme/app_tokens.dart) 管理跨组件数值，[Motion](lib/ui/theme/motion.dart) 管理时长与减弱动效。页面读取主题，避免再写一份色板。

### 1. 表面、文字与状态

| 角色 | Flutter | 浅色 | 深色 | 纯黑深色 |
| --- | --- | --- | --- | --- |
| 页面 | `surface` | `#F0F2F5`，白色种子用 `#FFFFFF` | `#111214` | `#000000` |
| 内容 | `surfaceContainer` | `#FFFFFF` | `#252628` | `#121212` |
| 抬升面 | `surfaceContainerHigh` / `Highest` | `#F7F8FA` / `#F1F4F8` | `#2D2E31` / `#303134` | `#1A1A1A` / `#242424` |
| 主文 | `onSurface` | `#17212F` | `#E9EAEC` | 同深色 |
| 次文、搜索提示 | `onSurfaceVariant` | `#526071` | `#A5A8AF` | 同深色 |
| 禁用 | `AppTheme.build` 的 `disabled` | `#A7B1BE` | `#6E727A` | 同深色 |
| 成功 / 错误图标 | `success` / `error` | `#13845F` / `#DC2626` | `#63DBAE` / `#F87171` | 同深色 |

- 非海报区域按背景、内容面、强调约 60:30:10 分配。每组最多 1 个实心主操作；强调和信息图标只用当前种子生成的 `primary`。成功用对勾，失败用错误图标和文字，禁用色不承载必要信息。
- 普通按钮悬停叠前景色 6%，按下 12%。搜索框与分段底色叠 `onSurface` 7% / 9%（浅 / 深）；搜索悬停再叠 3%。悬停、聚焦前后控件尺寸变化为 0。
- 按实际叠色后的背景计算 `(L亮 + 0.05) / (L暗 + 0.05)`。正文、提示和封面小字 ≥ 4.5:1；大字（≥ 24 或粗体 ≥ 19）、必要图标和焦点线 ≥ 3:1。装饰分隔线与不可用控件豁免。

### 2. 字阶

沿用系统无衬线与 `AppTheme.cjkFontFallback`；仅代码可另用等宽字体。桌面内容默认取以下四档，单张海报卡最多三档。

| 用途 | `TextTheme` | 字号 / 字重 / 行高倍数 |
| --- | --- | --- |
| 页标题 | `headlineMedium` | 28 / 700 / 1.25 |
| 分组标题 | `titleLarge` | 18 / 600 / 1.35 |
| 正文、搜索 | `bodyMedium` | 14 / 400 / 1.50 |
| 辅助说明 | `bodySmall` | 12.5 / 400 / 1.45 |

中文标题不额外加字距；新建拉丁展示标题用 `letterSpacing: -0.5`，全大写短标签用 `0.6`。进度、时长等变化数字用 `FontFeature.tabularFigures()`；同位数变化时相邻操作不移动。字号跟随系统，不按窗口宽度缩小。

### 3. 布局与几何

- 通用间距 4 / 8 / 12 / 16 / 24 / 32；同组默认 8，跨组 24。页头左右 32、顶部 18、高 48，首行中心距安全区顶边 42。标题、筛选、分组和首列海报左边缘误差 ≤ 1。沿用 `DesktopPageHeader.contentGap` 的有筛选 16、无筛选 9，保留字形留白补偿。
- `AppBreakpoints` 自动分型：桌面宽 ≥ 600 用窗口布局，移动端短边 ≥ 600 用平板布局；宽 ≥ 840 为宽松布局，≥ 900 为宽搜索。播放器扣除 32 后判断 840。普通 Windows 窗口最低 960 × 640；390 宽默认走手机布局。
- 搜索页输入框最大宽 560，追剧、历史页头内搜索宽 `(可用宽 - 412).clamp(140, 280)`。网格占满扣除侧栏和页边距后的宽度 `W`；沿用 `desktopGridMetrics`：列数 `max(2, floor((W + 18) / 目标宽))`，普通 / 进度海报目标宽 196 / 164，列距 18、行距 24 / 22。
- `smoothShape` 连续圆角：卡片 24、列表项 14、常规控件 12、紧凑控件 9、标签 6。同心嵌套用 `max(0, 外半径 - 内缩)`，例：24 − 12 = 12。只用 Material `Icons`，同排保持相同线型和尺寸，搜索图标 16，图标热区至少 32 × 32，紧凑控件高 34。

### 4. 层级

`AppElevation` 为 Material 高度：平面 0、标准 SnackBar 1.5、菜单 3、对话框 6。深色浮层优先使用更亮表面；仍难分辨时加 1 像素顶部亮边，不叠加第二层黑影。

`AppLayer.index` 约定同一作用域的绘制顺序：`base 0 < sticky 1 < dropdown 2 < modal 3 < toast 4`。`Stack` 按子项顺序、`Overlay` 按插入顺序实现；枚举不会自动排序。打开弹窗后底页不可点击或聚焦，回执不盖住确认操作，Esc 每次只关最上层可关闭内容。

### 5. 动效与无障碍

- 路由、页面、导航、自定义面板切换 0 ms。已有局部控件需要展开 / 收起时用 `Motion.medium` 250 ms / `short` 150 ms，普通状态变化用 `Motion.standard`（`easeInOutCubic`）。通过 `Motion.of` 响应 `MediaQuery.disableAnimations`，减弱时为 0 ms；电视端上限 150 ms。关闭动效后状态和操作仍完整。
- 用 `Semantics` 标记导航区、主内容区和页标题（`header: true`），图标按钮提供可读名称。桌面外壳验收目标：键盘首个导航入口提供聚焦可见的“跳到主内容”，Enter 直接聚焦当前页首个可操作项。跳转入口尚未接入，本轮只验证搜索框内部焦点。
- Tab / Shift+Tab 顺序与阅读方向一致，焦点线宽 2，贴边时内绘。弹窗关闭后焦点回到触发项。输入法选词时 Enter 不触发搜索；有内容才显示“清除”，激活后输入为空且焦点回到输入框。

## 组件取舍与细节

依据 [UI Notes 索引](https://ui.im0o.top/llms.txt) 的 [foundation](https://ui.im0o.top/tracks/foundation.md) 与 [anti-slop](https://ui.im0o.top/tracks/anti-slop.md)。原生 Flutter 用语义树、焦点遍历和 Overlay 代替 HTML、CSS 专用机制；支付、聊天、数据表与本页任务无关。保留侧栏定位指示器，普通卡片和提示不加左侧彩条。右对齐操作组从左到右由次到主；按钮写动作，单句标签不用句号，错误保留影响范围与可执行下一步。

[usage](https://ui.im0o.top/tracks/usage.md)：

- 一级页无重复返回键，二级页保留返回；编辑与完成占同一位置。危险操作用居中确认框，取消默认聚焦，右侧写明具体动作。
- 2–5 个短互斥选项用分段控件。搜索默认当前站源；长分类沿用横滚分段和全部分类入口，键盘选中项须滚入视口。立即生效的二态设置用开关，批量选取用复选框。
- 只读短提示用 Tooltip，含操作用点击菜单。普通操作回执用 `noticeBar`（默认 4 秒）；需用户处理的错误保留重试入口，排队中不得显示已完成。

[craft](https://ui.im0o.top/tracks/craft.md) 的六项默认值：

1. `tinted-neutrals`：中性底色取上表，避免另设灰阶。
2. `optical-button-padding`：图文间距 6–8，图标侧比文字侧少 2–4；独立图标四边等距。
3. `optical-alignment`：48 圆形播放键内，三角形向播放方向补偿 1.5–2，暂停键偏移 0。
4. `layered-shadow-scrim`：仅封面叠字时从底部约 55% 范围开始加渐变，最亮封面也要通过文字对比度检查。
5. `hover-reveal`：鼠标悬停才出现的次要操作，键盘聚焦同样可达；纯触屏保留常显入口。
6. `progressive-disclosure`：折叠的低频筛选不可被 Tab 命中；展开后已选值不丢失。

可选参考：[hover-preview-card](https://ui.im0o.top/cases/hover-preview-card.md)、[command-palette](https://ui.im0o.top/cases/command-palette.md)，均不作为上线要求。

## 首个组件验收 · DesktopSearchField

2026-12-20，Chrome 临时 Flutter Web 预览，直接使用[桌面搜索框](lib/ui/widgets/desktop_page_header.dart)和应用主题；替换原生平台判断与 `AppScope`，中文用 Noto Sans SC。只加载输入框及相邻焦点目标。

- 已看：960 和 390 宽的浅色、深色，390 宽的纯黑深色。输入框实际宽 560 / 326。窄容器长剧名在框内滚动，清除按钮未被挤出。Tab 可从输入移到清除，Shift+Tab 可返回，Enter 清除后输入框重新聚焦。
- 已算：8 个 `ThemeColor` × 3 种模式 × 页面 / 内容面 × 默认 / 悬停。焦点线改用不透明 `primary`，悬停叠色从 4% 降至 3%；最低焦点对比度 2.84 → 4.76，提示 4.44 → 4.57，正文 9.03。系统动态取色另验。
- 待实机：Windows 960 × 640 和最大化，切换搜索、追剧、历史页，核对标题基线、输入法选词、125% 缩放、系统减弱动画和读屏名称。浏览器窄宽仅验证组件约束，未覆盖手机搜索页、侧栏跳转、完整搜索请求或原生字体。

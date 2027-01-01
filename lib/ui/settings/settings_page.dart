import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_build.dart';
import '../../app_language.dart';
import '../../app_update.dart';
import '../../local_store.dart';
import '../../resource_settings_editor.dart';
import '../app_scope.dart';
import '../shell/app_shell.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../users/users_view.dart';
import '../widgets/bar_button.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import '../widgets/motion/motion_widgets.dart';
import 'appearance_settings.dart';
import 'settings_rows.dart';
import 'settings_sections.dart';

Future<void> openSettings(
  BuildContext context,
  LocalStore store, {
  SettingsGroup initialGroup = SettingsGroup.appearance,
}) {
  final formFactor = AppScope.formFactorOf(context);
  if (formFactor == FormFactor.window && AppScope.roomyOf(context)) {
    return showDesktopDialog<void>(
      context,
      builder: (context) => _settingsTheme(
        context,
        _DesktopSettingsDialog(store: store, initialGroup: initialGroup),
      ),
    );
  }
  return Navigator.of(
    context,
    rootNavigator: formFactor != FormFactor.pad,
  ).push<void>(
    SecondaryPageRoute<void>(
      builder: (context) => _settingsTheme(
        context,
        SettingsPage(store: store, initialGroup: initialGroup),
      ),
    ),
  );
}

Widget _settingsTheme(BuildContext context, Widget child) {
  if (AppScope.formFactorOf(context) != FormFactor.window) return child;
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  final surface = desktopSettingsRightSurface(colors);
  final card = desktopSettingsCardColor(colors);
  return Theme(
    data: theme.brightness == Brightness.dark
        ? theme.copyWith(
            scaffoldBackgroundColor: surface,
            canvasColor: card,
            appBarTheme: theme.appBarTheme.copyWith(backgroundColor: surface),
          )
        : theme,
    child: CardTheme(
      data: CardTheme.of(context).copyWith(
        color: card,
        shape: smoothShape(
          18,
          side: BorderSide(color: desktopSettingsBorderColor(colors)),
        ),
      ),
      child: child,
    ),
  );
}

typedef _Subpage = ({String title, WidgetBuilder body});

void openUsers(BuildContext context, LocalStore store) =>
    openPage<void>(context, (context) => usersPage(context, store));

Widget usersPage(BuildContext context, LocalStore store) =>
    AppScope.formFactorOf(context) == FormFactor.window
    ? UsersPage(store: store)
    : settingsSplit(context)
    ? SettingsPage(store: store, initialGroup: SettingsGroup.users)
    : Scaffold(
        appBar: AppBar(title: Text(SettingsGroup.users.label)),
        body: ListView(
          dragStartBehavior: AppScope.dragStartOf(context),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            UsersView(
              store: store,
              open: (title, body) => _openFullPage(context, title, body),
            ),
          ],
        ),
      );

Future<void> openNetworkSettings(BuildContext context, LocalStore store) =>
    openPage<void>(
      context,
      (context) => _settingsTheme(context, _NetworkSettingsPage(store: store)),
    );

class _NetworkSettingsPage extends StatefulWidget {
  const _NetworkSettingsPage({required this.store});
  final LocalStore store;

  @override
  State<_NetworkSettingsPage> createState() => _NetworkSettingsPageState();
}

class _NetworkSettingsPageState extends State<_NetworkSettingsPage> {
  ResourceSettingsEditor? _editor;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _editor ??= ResourceSettingsEditor(
      AppScope.of(context).repository,
      widget.store,
    )..load();
  }

  @override
  void dispose() {
    _editor?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(SettingsGroup.network.label)),
    body: StaggerScope(
      maxWave: 7,
      offsetY: 16,
      followEntrance: false,
      child: ListView(
        dragStartBehavior: AppScope.dragStartOf(context),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          SettingsSection(
            group: SettingsGroup.network,
            store: widget.store,
            editor: _editor!,
            open: (title, body) => _openFullPage(context, title, body),
          ),
        ],
      ),
    ),
  );
}

void _openFullPage(BuildContext context, String title, WidgetBuilder body) =>
    openPage<void>(
      context,
      (context) => _settingsTheme(
        context,
        Scaffold(
          appBar: AppBar(title: Text(title)),
          body: body(context),
        ),
      ),
    );

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.store,
    this.initialGroup = SettingsGroup.appearance,
  });
  final LocalStore store;
  final SettingsGroup initialGroup;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  ResourceSettingsEditor? _editor;
  final _groupsScope = FocusScopeNode(
    debugLabel: 'settings-groups',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _detailScope = FocusScopeNode(
    debugLabel: 'settings-detail',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _groupFocus = [for (final _ in SettingsGroup.values) FocusNode()];
  late var _group = widget.initialGroup;
  _Subpage? _subpage;
  FocusNode? _opener;
  var _detailFocused = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _editor ??= ResourceSettingsEditor(
      AppScope.of(context).repository,
      widget.store,
    )..load();
  }

  @override
  void dispose() {
    _editor?.dispose();
    _groupsScope.dispose();
    _detailScope.dispose();
    for (final node in _groupFocus) {
      node.dispose();
    }
    super.dispose();
  }

  String _summary(SettingsGroup group) {
    final store = widget.store;
    final scope = AppScope.of(context);
    return switch (group) {
      SettingsGroup.appearance => [
        themeModes[store.themeMode],
        scope.systemColorAvailable && store.followSystemColor
            ? tr('系统取色')
            : store.themeColor.label,
        displayModes[platformDisplayMode(store.displayMode)],
      ].join(' · '),
      SettingsGroup.playback => tr('倍速、清晰度、比例与解码'),
      SettingsGroup.danmaku => tr('字号、颜色、区域与屏蔽词'),
      SettingsGroup.bindings => tr('播放器键位与鼠标控制'),
      SettingsGroup.privacy =>
        Platform.isWindows
            ? tr('无痕浏览、封面模糊、老板键与贴边隐藏')
            : Platform.isMacOS
            ? tr('无痕浏览、封面模糊与老板键')
            : scope.television
            ? tr('无痕浏览')
            : tr('无痕浏览、封面模糊'),
      SettingsGroup.download =>
        Platform.isAndroid ? tr('画质、目录、并发与自动导出') : tr('画质、目录、VIP 集与并发'),
      SettingsGroup.network => tr('代理、并发与站源规则'),
      SettingsGroup.data =>
        scope.webDavSync?.configured == true
            ? tr('WebDAV 已配置 · 备份与清理')
            : tr('WebDAV、备份与缓存清理'),
      SettingsGroup.users => tr('当前：{0}', [store.profile.name]),
      SettingsGroup.about =>
        scope.version.isEmpty
            ? tr('版本未知')
            : tr('版本 {0}', [formatDisplayVersion(scope.version)]),
    };
  }

  Widget _section(SettingsGroup group) => SettingsSection(
    group: group,
    store: widget.store,
    editor: _editor!,
    open: _open,
  );

  void _open(String title, WidgetBuilder body) {
    if (!settingsSplit(context)) {
      _openFullPage(context, title, body);
      return;
    }
    _opener = FocusManager.instance.primaryFocus;
    setState(() => _subpage = (title: title, body: body));
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusDetail());
  }

  void _closeSubpage() {
    final opener = _opener;
    _opener = null;
    setState(() => _subpage = null);
    if (!AppScope.of(context).television) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (opener != null && opener.context != null) revealFocus(opener);
    });
  }

  void _select(SettingsGroup group) {
    if (group == _group && _subpage == null) return;
    setState(() {
      _group = group;
      _subpage = null;
      _opener = null;
    });
  }

  FocusNode? _detailTarget({required bool resume}) {
    final last = _detailScope.focusedChild;
    if (resume && last != null && last.canRequestFocus) return last;
    final first = FocusTraversalGroup.of(
      context,
    ).findFirstFocus(_detailScope, ignoreCurrentFocus: true);
    return first == _detailScope ? null : first;
  }

  void _focusDetail() {
    if (!mounted || !AppScope.of(context).television) return;
    if (_detailTarget(resume: false) case final target?) revealFocus(target);
  }

  KeyEventResult _onGroupsKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    final target = _detailTarget(resume: true);
    if (target == null) return KeyEventResult.ignored;
    revealFocus(target);
    return KeyEventResult.handled;
  }

  KeyEventResult _onDetailKey(KeyEvent event) {
    if (!AppScope.of(context).television ||
        event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowLeft ||
        textFieldKeepsKey(event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus;
    if (focus != null && focus.focusInDirection(TraversalDirection.left)) {
      return KeyEventResult.handled;
    }
    revealFocus(_groupFocus[_group.index]);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) =>
      settingsSplit(context) ? _split(context) : _phone(context);

  Widget _phone(BuildContext context) {
    final scope = AppScope.of(context);
    final television = scope.television;
    return Scaffold(
      appBar: AppBar(title: Text(tr('设置'))),
      body: ListenableBuilder(
        listenable: Listenable.merge([widget.store, ?scope.webDavSync]),
        builder: (context, _) {
          final tiles = [
            for (final group in SettingsGroup.values)
              if (group.visibleFor(television: television))
                SettingsTile(
                  icon: group.icon,
                  title: group.label,
                  subtitle: _summary(group),
                  onTap: () => _openGroup(group),
                ),
          ];
          return ListView(
            dragStartBehavior: AppScope.dragStartOf(context),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              if (AppScope.formFactorOf(context) == FormFactor.pad)
                LayoutBuilder(
                  builder: (context, constraints) {
                    const gap = 12.0;
                    final width = (constraints.maxWidth - gap) / 2;
                    if (width < 340) return GroupCard(children: tiles);
                    return Wrap(
                      spacing: gap,
                      runSpacing: gap,
                      children: [
                        for (final tile in tiles)
                          SizedBox(
                            width: width,
                            child: GroupCard(children: [tile]),
                          ),
                      ],
                    );
                  },
                )
              else
                GroupCard(children: tiles),
            ],
          );
        },
      ),
    );
  }

  void _openGroup(SettingsGroup group) => openPage<void>(
    context,
    (context) => _settingsTheme(
      context,
      Scaffold(
        appBar: AppBar(title: Text(group.label)),
        body: StaggerScope(
          maxWave: 7,
          offsetY: 16,
          followEntrance: false,
          child: ListView(
            dragStartBehavior: AppScope.dragStartOf(context),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [_section(group)],
          ),
        ),
      ),
    ),
  );

  Widget _split(BuildContext context) {
    final television = AppScope.of(context).television;
    return PopScope(
      canPop: _subpage == null && !(television && _detailFocused),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_subpage != null) {
          _closeSubpage();
        } else {
          revealFocus(_groupFocus[_group.index]);
        }
      },
      child: Scaffold(
        body: SafeArea(
          child: !television
              ? _desktop()
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 280,
                      child: Focus(
                        canRequestFocus: false,
                        skipTraversal: true,
                        onKeyEvent: (_, event) => _onGroupsKey(event),
                        child: FocusScope(
                          node: _groupsScope,
                          child: _televisionGroups(),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Focus(
                        canRequestFocus: false,
                        skipTraversal: true,
                        onFocusChange: (focused) =>
                            setState(() => _detailFocused = focused),
                        onKeyEvent: (_, event) => _onDetailKey(event),
                        child: FocusScope(
                          node: _detailScope,
                          child: _detail(television),
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _desktop() {
    final groups = SettingsGroup.values
        .where((g) => g.visibleFor(television: false))
        .toList();
    final colors = Theme.of(context).colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
          child: Row(
            spacing: 12,
            children: [
              BarButton(
                icon: Icons.arrow_back_rounded,
                tooltip: tr('返回'),
                onPressed: () => Navigator.maybePop(context),
              ),
              Text(tr('设置'), style: Theme.of(context).textTheme.titleLarge),
              Expanded(
                child: DefaultTabController(
                  animationDuration: Duration.zero,
                  length: groups.length,
                  initialIndex: groups.indexOf(_group),
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final scale =
                          MediaQuery.textScalerOf(context).scale(14) / 14;
                      final labelWidth = (englishActive ? 94 : 32) * scale;
                      final compact =
                          box.maxWidth < groups.length * (labelWidth + 52);
                      final shape = smoothShape(AppRadius.item);
                      const inset = 4.0;
                      const weight = 2.0;
                      final scrollable =
                          box.maxWidth < groups.length * (labelWidth + 16);
                      return TabBar(
                        overlayColor: const WidgetStatePropertyAll(
                          Colors.transparent,
                        ),
                        isScrollable: scrollable,
                        dividerHeight: 0,
                        labelPadding: const EdgeInsets.symmetric(
                          horizontal: inset,
                        ),
                        indicatorSize: TabBarIndicatorSize.tab,
                        indicatorWeight: weight,
                        indicatorPadding: const EdgeInsets.fromLTRB(
                          inset,
                          0,
                          inset,
                          weight,
                        ),
                        indicator: ShapeDecoration(
                          color: colors.primaryContainer,
                          shape: shape,
                        ),
                        labelColor: colors.onPrimaryContainer,
                        unselectedLabelColor: colors.onSurfaceVariant,
                        onTap: (index) => _select(groups[index]),
                        tabs: [
                          for (final group in groups)
                            Tab(
                              key: ValueKey('settings-${group.name}'),
                              height: compact ? 44 + 18 * scale : 46,
                              child: _SettingsTabLabel(
                                group: group,
                                selected: _group == group,
                                compact: compact,
                                scrollable: scrollable,
                                shape: shape,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(child: _detail(false)),
      ],
    );
  }

  Widget _televisionGroups() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(televisionInset + 8, 27, 12, 0),
          child: SizedBox(
            height: 48,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                tr('设置'),
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(
              context,
            ).copyWith(scrollbars: false),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(televisionInset, 4, 16, 27),
              children: _groupItems(),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _groupItems() => [
    for (final group in SettingsGroup.values)
      if (group.visibleFor(television: true))
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: SettingsGroupItem(
            key: ValueKey('settings-${group.name}'),
            icon: group.icon,
            label: group.label,
            selected: group == _group,
            focusNode: _groupFocus[group.index],
            autofocus: group == _group,
            onTap: () => _select(group),
            onFocus: () => _select(group),
          ),
        ),
  ];

  Widget _detail(bool television) {
    final subpage = _subpage;
    final top = television ? 27.0 : 20.0;
    final right = television ? televisionInset : 24.0;
    Widget content(SettingsGroup group) => SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(24, 8, right, television ? 27 : 32),
      child: _section(group),
    );
    return StaggerScope(
      trigger: subpage != null
          ? 'subpage:${subpage.title}'
          : 'group:${_group.name}',
      maxWave: 7,
      offsetY: 16,
      followEntrance: false,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Offstage(
            offstage: subpage != null,
            child: ExcludeFocus(
              excluding: subpage != null,
              child: Column(
                key: ValueKey(_group),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _DetailHeader(title: _group.label, top: top, right: right),
                  Expanded(child: content(_group)),
                ],
              ),
            ),
          ),
          if (subpage != null)
            Column(
              key: ValueKey(subpage.title),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _DetailHeader(
                  title: subpage.title,
                  top: top,
                  right: right,
                  onBack: television ? null : _closeSubpage,
                ),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(left: 8, right: right - 16),
                    child: subpage.body(context),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _SettingsTabLabel extends StatefulWidget {
  const _SettingsTabLabel({
    required this.group,
    required this.selected,
    required this.compact,
    required this.scrollable,
    required this.shape,
  });

  final SettingsGroup group;
  final bool selected;
  final bool compact;
  final bool scrollable;
  final ShapeBorder shape;

  @override
  State<_SettingsTabLabel> createState() => _SettingsTabLabelState();
}

class _SettingsTabLabelState extends State<_SettingsTabLabel> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: Motion.of(context, Motion.short),
        curve: Curves.easeOutCubic,
        width: widget.scrollable ? null : double.infinity,
        height: double.infinity,
        padding: EdgeInsets.symmetric(horizontal: widget.scrollable ? 10 : 0),
        decoration: ShapeDecoration(
          color: _hovered && !widget.selected
              ? colors.onSurface.withValues(alpha: .08)
              : Colors.transparent,
          shape: widget.shape,
        ),
        child: Flex(
          direction: widget.compact ? Axis.vertical : Axis.horizontal,
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: widget.compact ? 3 : 7,
          children: [
            Icon(widget.group.icon, size: 19),
            Text(widget.group.label, maxLines: 1),
          ],
        ),
      ),
    );
  }
}

class _DetailHeader extends StatelessWidget {
  const _DetailHeader({
    required this.title,
    required this.top,
    required this.right,
    this.onBack,
  });
  final String title;
  final double top;
  final double right;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(onBack == null ? 24 : 16, top, right, 0),
    child: SizedBox(
      height: 48,
      child: Row(
        spacing: 4,
        children: [
          if (onBack != null)
            BarButton(
              icon: Icons.arrow_back_rounded,
              tooltip: tr('返回'),
              onPressed: onBack,
            ),
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _DesktopSettingsDialog extends StatefulWidget {
  const _DesktopSettingsDialog({
    required this.store,
    this.initialGroup = SettingsGroup.appearance,
  });

  final LocalStore store;
  final SettingsGroup initialGroup;

  @override
  State<_DesktopSettingsDialog> createState() => _DesktopSettingsDialogState();
}

typedef _SettingIndexEntry = ({
  SettingsGroup group,
  String title,
  String keywords,
});

class _DesktopSettingsDialogState extends State<_DesktopSettingsDialog> {
  static final _groups = SettingsGroup.values
      .where((g) => g.visibleFor(television: false) && g != SettingsGroup.users)
      .toList(growable: false);

  ResourceSettingsEditor? _editor;
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();
  final _searchScroll = ScrollController();
  final _topFadeExpand = ValueNotifier<double>(0);
  late SettingsGroup _group = _groups.contains(widget.initialGroup)
      ? widget.initialGroup
      : _groups.first;
  _Subpage? _subpage;
  String _query = '';

  String get _paneTrigger => _query.isNotEmpty
      ? 'search'
      : _subpage != null
      ? 'subpage:${_subpage!.title}'
      : 'group:${_group.name}';

  List<_SettingIndexEntry> _searchIndex() => [
    (
      group: SettingsGroup.appearance,
      title: tr('主题模式'),
      keywords: tr('浅色 深色 跟随系统 外观 主题'),
    ),
    (
      group: SettingsGroup.appearance,
      title: tr('纯黑深色'),
      keywords: tr('OLED 纯黑 深色 外观'),
    ),
    (
      group: SettingsGroup.appearance,
      title: tr('主题色'),
      keywords: tr('跟随系统取色 配色 颜色 外观'),
    ),
    (
      group: SettingsGroup.appearance,
      title: tr('语言'),
      keywords: tr('中文 English 界面与语言 翻译'),
    ),
    (
      group: SettingsGroup.appearance,
      title: tr('界面模式'),
      keywords: tr('窗口 平板 手机 电视 自动识别'),
    ),
    (
      group: SettingsGroup.appearance,
      title: tr('视频卡片大小'),
      keywords: tr('海报 封面 尺寸 网格 列数 密度 页面内容'),
    ),
    (
      group: SettingsGroup.appearance,
      title: tr('发现页横幅'),
      keywords: tr('继续观看 今日推荐 页面内容'),
    ),
    (
      group: SettingsGroup.appearance,
      title: tr('底栏显示历史'),
      keywords: tr('历史 侧栏 页面内容'),
    ),
    (
      group: SettingsGroup.playback,
      title: tr('默认倍速'),
      keywords: tr('播放 速度 长按倍速'),
    ),
    (
      group: SettingsGroup.playback,
      title: tr('默认清晰度'),
      keywords: tr('画质 1080P 720P 播放'),
    ),
    (
      group: SettingsGroup.playback,
      title: tr('默认画面比例'),
      keywords: tr('拉伸 铺满 原始 播放'),
    ),
    (
      group: SettingsGroup.playback,
      title: tr('解码方式'),
      keywords: tr('硬解 软解 兼容 播放'),
    ),
    if (Platform.isAndroid)
      (
        group: SettingsGroup.playback,
        title: tr('视频输出方式'),
        keywords: tr('绿边 绿线 硬解 直通 兼容 播放'),
      ),
    (
      group: SettingsGroup.playback,
      title: tr('自动播放下一集'),
      keywords: tr('连播 预加载 预开 播放'),
    ),
    (
      group: SettingsGroup.playback,
      title: tr('视频缓存上限'),
      keywords: tr('播放缓存 回看 容量 磁盘 空间'),
    ),
    (
      group: SettingsGroup.playback,
      title: tr('过滤 HLS 广告'),
      keywords: tr('去广告 切片 播放'),
    ),
    (
      group: SettingsGroup.playback,
      title: tr('点开剧集直接播放'),
      keywords: tr('跳过详情页 横屏视频竖屏看 播放'),
    ),
    (
      group: SettingsGroup.playback,
      title: tr('全屏显示时间与网速'),
      keywords: tr('时钟 网速 画面信息 播放'),
    ),
    (
      group: SettingsGroup.playback,
      title: tr('后台播放'),
      keywords: tr('最小化 退出后继续播放 播音'),
    ),
    (
      group: SettingsGroup.playback,
      title: tr('窗口置顶'),
      keywords: tr('小窗置顶 置顶 窗口'),
    ),
    (
      group: SettingsGroup.danmaku,
      title: tr('显示弹幕'),
      keywords: tr('弹幕 字号 透明度 速度 区域 屏蔽词'),
    ),
    (
      group: SettingsGroup.bindings,
      title: tr('播放器键位与鼠标控制'),
      keywords: tr('快捷键 键盘 鼠标 滚轮 恢复默认键位 控制'),
    ),
    (
      group: SettingsGroup.privacy,
      title: tr('无痕浏览'),
      keywords: tr('隐私 历史 搜索 缓存'),
    ),
    (
      group: SettingsGroup.privacy,
      title: tr('封面模糊'),
      keywords: tr('封面模糊按钮 全局模糊封面 开屏自动模糊 隐私'),
    ),
    (
      group: SettingsGroup.privacy,
      title: tr('老板键与小窗贴边隐藏'),
      keywords: tr('老板键 恢复窗口后继续播放 自动续播 贴边自动暂停 隐藏 隐私'),
    ),
    (
      group: SettingsGroup.download,
      title: tr('存储位置'),
      keywords: tr('下载 目录 文件夹 空间'),
    ),
    (
      group: SettingsGroup.download,
      title: tr('默认画质'),
      keywords: tr('下载 VIP 集 同时缓存弹幕'),
    ),
    (
      group: SettingsGroup.download,
      title: tr('同时下载数量'),
      keywords: tr('下载 并发 按站源分类保存'),
    ),
    (
      group: SettingsGroup.download,
      title: tr('同时处理任务数'),
      keywords: tr('下载 文件处理 并发 转换'),
    ),
    (
      group: SettingsGroup.network,
      title: tr('连接方式与代理'),
      keywords: tr('网络 代理 HTTP HTTPS SOCKS5 直连 站源'),
    ),
    (
      group: SettingsGroup.network,
      title: tr('目录并发数'),
      keywords: tr('网络 并发 站源'),
    ),
    (
      group: SettingsGroup.data,
      title: tr('WebDAV 同步'),
      keywords: tr('云同步 数据 局域网 自动同步'),
    ),
    (group: SettingsGroup.data, title: tr('导出与恢复备份'), keywords: tr('备份 恢复 数据')),
    (
      group: SettingsGroup.data,
      title: tr('缓存与删除全部数据'),
      keywords: tr('清理缓存 重置 数据'),
    ),
    (
      group: SettingsGroup.about,
      title: tr('检查更新'),
      keywords: tr('版本 启动时检查更新 匿名使用统计 关于'),
    ),
    (
      group: SettingsGroup.about,
      title: tr('应用日志'),
      keywords: tr('播放调试日记 日志 调试 诊断 闪退 导出 关于 GitHub Telegram'),
    ),
  ];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _editor ??= ResourceSettingsEditor(
      AppScope.of(context).repository,
      widget.store,
    )..load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocus.dispose();
    _searchScroll.dispose();
    _topFadeExpand.dispose();
    _editor?.dispose();
    super.dispose();
  }

  void _select(SettingsGroup group) {
    final hadQuery = _query.isNotEmpty;
    if (group == _group && _subpage == null && !hadQuery) return;
    if (hadQuery) _searchController.clear();
    _topFadeExpand.value = 0;
    setState(() {
      _group = group;
      _subpage = null;
      _query = '';
    });
  }

  void _open(String title, WidgetBuilder body) {
    _topFadeExpand.value = 0;
    setState(() => _subpage = (title: title, body: body));
  }

  void _closeSubpage() {
    _topFadeExpand.value = 0;
    setState(() => _subpage = null);
  }

  bool _onContentScroll(ScrollNotification notification) {
    if (_subpage == null &&
        notification.depth == 0 &&
        notification.metrics.axis == Axis.vertical) {
      final next = notification.metrics.pixels.clamp(
        0.0,
        _DesktopSettingsPaneHeader.extraFadeHeight,
      );
      if (_topFadeExpand.value != next) _topFadeExpand.value = next;
    }
    return false;
  }

  Widget _buildSearchBox(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final borderSide = BorderSide(color: desktopSettingsBorderColor(colors));
    final border = SmoothInputBorder(borderSide: borderSide);
    return SizedBox(
      height: 34,
      child: TextField(
        controller: _searchController,
        focusNode: _searchFocus,
        onChanged: (value) {
          final next = value.trim();
          if (next == _query) return;
          _topFadeExpand.value = 0;
          if (_searchScroll.hasClients) _searchScroll.jumpTo(0);
          setState(() => _query = next);
        },
        textAlignVertical: TextAlignVertical.center,
        style: const TextStyle(fontSize: 13),
        decoration: InputDecoration(
          hintText: tr('搜索设置项…'),
          hintStyle: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
          isDense: true,
          filled: true,
          fillColor: dark
              ? Colors.black.withValues(alpha: .22)
              : Colors.white.withValues(alpha: .85),
          hoverColor: Colors.transparent,
          enabledBorder: border,
          focusedBorder: border.copyWith(
            borderSide: BorderSide(
              color: colors.primary.withValues(alpha: .65),
            ),
          ),
          contentPadding: EdgeInsetsDirectional.only(
            end: _query.isNotEmpty ? 0 : 10,
          ),
          prefixIconConstraints: const BoxConstraints.tightFor(
            width: 32,
            height: 34,
          ),
          prefixIcon: Padding(
            padding: const EdgeInsetsDirectional.only(start: 10, end: 6),
            child: Icon(
              Icons.search_rounded,
              size: 16,
              color: colors.onSurfaceVariant,
            ),
          ),
          suffixIconConstraints: const BoxConstraints.tightFor(
            width: 30,
            height: 30,
          ),
          suffixIcon: _query.isNotEmpty
              ? IconButton(
                  tooltip: tr('清除'),
                  padding: EdgeInsets.zero,
                  icon: const Icon(Icons.cancel_rounded, size: 15),
                  color: colors.onSurfaceVariant,
                  onPressed: () {
                    _searchController.clear();
                    _topFadeExpand.value = 0;
                    setState(() => _query = '');
                    _searchFocus.requestFocus();
                  },
                )
              : null,
        ),
      ),
    );
  }

  Widget _buildSearchResults(BuildContext context) {
    final needle = _query.toLowerCase();
    final matches = [
      for (final entry in _searchIndex())
        if (entry.title.toLowerCase().contains(needle) ||
            entry.keywords.toLowerCase().contains(needle) ||
            entry.group.label.toLowerCase().contains(needle))
          entry,
    ];
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return FadeSwitcher(
      alignment: Alignment.topCenter,
      child: matches.isEmpty
          ? StaggerWave(
              key: const ValueKey('search-empty'),
              wave: 0,
              child: Center(
                child: Text(
                  tr('未找到相关设置'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            )
          : SingleChildScrollView(
              key: const ValueKey('search-matches'),
              controller: _searchScroll,
              padding: const EdgeInsets.fromLTRB(26, 73, 28, 54),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 10,
                children: [
                  StaggerWave(
                    wave: 0,
                    child: SettingsCard(
                      children: [
                        for (final entry in matches)
                          SettingsTile(
                            icon: entry.group.icon,
                            title: entry.title,
                            value: entry.group.label,
                            onTap: () => _select(entry.group),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final leftSurface = desktopSettingsLeftSurface(colors);
    final rightSurface = desktopSettingsRightSurface(colors);
    final dividerColor = desktopSettingsDividerColor(colors);
    final version = formatDisplayVersion(AppScope.of(context).version);
    final subpage = _subpage;

    return PopScope(
      canPop: subpage == null && _query.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_query.isNotEmpty) {
          _searchController.clear();
          _topFadeExpand.value = 0;
          setState(() => _query = '');
        } else if (_subpage != null) {
          _closeSubpage();
        }
      },
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 40, vertical: 32),
        backgroundColor: rightSurface,
        elevation: 24,
        shadowColor: Colors.black.withValues(alpha: dark ? .65 : .22),
        surfaceTintColor: Colors.transparent,
        shape: smoothShape(
          AppRadius.card,
          side: BorderSide(
            color: (dark ? Colors.white : Colors.black).withValues(
              alpha: dark ? .10 : .08,
            ),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = math.min(880.0, constraints.maxWidth);
            final height = math.min(620.0, constraints.maxHeight);
            return SizedBox(
              width: width,
              height: height,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 224,
                    child: ColoredBox(
                      color: leftSurface,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 22, 16, 22),
                            child: Semantics(
                              header: true,
                              child: Text(
                                tr('设置'),
                                style: theme.textTheme.headlineSmall?.copyWith(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                            child: _buildSearchBox(context),
                          ),
                          Expanded(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
                              child: Stack(
                                children: [
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      for (final group in _groups)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            bottom: _SettingsNavMetrics.gap,
                                          ),
                                          child: _DesktopSettingsNavItem(
                                            key: ValueKey(
                                              'settings-${group.name}',
                                            ),
                                            group: group,
                                            selected:
                                                _query.isEmpty &&
                                                group == _group,
                                            onTap: () => _select(group),
                                          ),
                                        ),
                                    ],
                                  ),
                                  _SettingsNavIndicator(
                                    index: _groups.indexOf(_group),
                                    visible: _query.isEmpty,
                                    color: colors.primary,
                                  ),
                                ],
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
                            child: _SettingsFooterButton(
                              version: version,
                              onTap: () => _select(SettingsGroup.about),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  VerticalDivider(width: 1, thickness: 1, color: dividerColor),
                  Expanded(
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: NotificationListener<ScrollNotification>(
                            onNotification: _onContentScroll,
                            child: StaggerScope(
                              trigger: _paneTrigger,
                              maxWave: 7,
                              offsetY: 16,
                              followEntrance: false,
                              child: _query.isNotEmpty
                                  ? KeyedSubtree(
                                      key: const ValueKey('search-results'),
                                      child: _buildSearchResults(context),
                                    )
                                  : subpage != null
                                  ? Padding(
                                      key: ValueKey('subpage-${subpage.title}'),
                                      padding: const EdgeInsets.fromLTRB(
                                        18,
                                        73,
                                        18,
                                        44,
                                      ),
                                      child: subpage.body(context),
                                    )
                                  : SingleChildScrollView(
                                      key: ValueKey('group-${_group.name}'),
                                      padding: const EdgeInsets.fromLTRB(
                                        26,
                                        68,
                                        28,
                                        54,
                                      ),
                                      child: SettingsSection(
                                        group: _group,
                                        store: widget.store,
                                        editor: _editor!,
                                        open: _open,
                                      ),
                                    ),
                            ),
                          ),
                        ),
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: _DesktopSettingsPaneHeader(
                            title: _query.isNotEmpty
                                ? tr('搜索结果')
                                : subpage != null
                                ? subpage.title
                                : _group.label,
                            fadeExpand: _topFadeExpand,
                            onBack: subpage != null ? _closeSubpage : null,
                            onClose: () => Navigator.pop(context),
                          ),
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: _DesktopSettingsPaneHeader.bottomFadeHeight,
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: ShapeDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.bottomCenter,
                                  end: Alignment.topCenter,
                                  colors: [
                                    desktopSettingsRightSurface(colors),
                                    desktopSettingsRightSurface(
                                      colors,
                                    ).withValues(alpha: 0),
                                  ],
                                ),
                                shape: smoothShape(0),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _DesktopSettingsPaneHeader extends StatefulWidget {
  const _DesktopSettingsPaneHeader({
    required this.title,
    required this.onClose,
    required this.fadeExpand,
    this.onBack,
  });

  static const double topPadding = 22;
  static const double titleHeight = 30;
  static const double solidHeight = topPadding + titleHeight;
  static const double restFadeHeight = 20;
  static const double fadeHeight = 32;
  static const double extraFadeHeight = fadeHeight - restFadeHeight;
  static const double bottomFadeHeight = 28;
  static const double height = solidHeight + fadeHeight;

  final String title;
  final VoidCallback onClose;
  final ValueListenable<double> fadeExpand;
  final VoidCallback? onBack;

  @override
  State<_DesktopSettingsPaneHeader> createState() =>
      _DesktopSettingsPaneHeaderState();
}

class _DesktopSettingsPaneHeaderState
    extends State<_DesktopSettingsPaneHeader> {
  VoidCallback? _lastBack;

  @override
  void initState() {
    super.initState();
    _lastBack = widget.onBack;
  }

  @override
  void didUpdateWidget(covariant _DesktopSettingsPaneHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onBack != null) _lastBack = widget.onBack;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final surface = desktopSettingsRightSurface(colors);
    final hasBack = widget.onBack != null;
    final backTarget = hasBack ? 1.0 : 0.0;
    final titleKey = ValueKey(widget.title);
    return SizedBox(
      height: _DesktopSettingsPaneHeader.height,
      child: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: ValueListenableBuilder<double>(
                valueListenable: widget.fadeExpand,
                builder: (context, expand, _) {
                  final fadeEnd =
                      _DesktopSettingsPaneHeader.solidHeight +
                      _DesktopSettingsPaneHeader.restFadeHeight +
                      expand;
                  return DecoratedBox(
                    decoration: ShapeDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          surface,
                          surface,
                          surface.withValues(alpha: 0),
                        ],
                        stops: [
                          0,
                          _DesktopSettingsPaneHeader.solidHeight /
                              _DesktopSettingsPaneHeader.height,
                          fadeEnd / _DesktopSettingsPaneHeader.height,
                        ],
                      ),
                      shape: smoothShape(0),
                    ),
                  );
                },
              ),
            ),
          ),
          Positioned(
            top: _DesktopSettingsPaneHeader.topPadding,
            left: 26,
            right: 28,
            height: _DesktopSettingsPaneHeader.titleHeight,
            child: Row(
              children: [
                TweenAnimationBuilder<double>(
                  tween: Tween(begin: backTarget, end: backTarget),
                  duration: Motion.of(
                    context,
                    const Duration(milliseconds: 180),
                  ),
                  curve: Curves.easeOutCubic,
                  builder: (context, visibility, child) {
                    if (visibility == 0) return const SizedBox.shrink();
                    return ClipRect(
                      child: Align(
                        widthFactor: visibility,
                        alignment: AlignmentDirectional.centerStart,
                        child: Opacity(opacity: visibility, child: child),
                      ),
                    );
                  },
                  child: ExcludeFocus(
                    excluding: !hasBack,
                    child: IgnorePointer(
                      ignoring: !hasBack,
                      child: ExcludeSemantics(
                        excluding: !hasBack,
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(end: 8),
                          child: Tooltip(
                            message: tr('返回'),
                            child: DesktopToolbarButton(
                              onPressed: widget.onBack ?? _lastBack,
                              horizontalPadding: 0,
                              child: const Icon(
                                Icons.arrow_back_rounded,
                                size: 18,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: Motion.of(
                      context,
                      const Duration(milliseconds: 200),
                    ),
                    reverseDuration: Motion.of(
                      context,
                      const Duration(milliseconds: 110),
                    ),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeIn,
                    layoutBuilder: (current, previous) => Stack(
                      alignment: AlignmentDirectional.centerStart,
                      clipBehavior: Clip.none,
                      children: [
                        for (final child in previous)
                          KeyedSubtree(
                            key: child.key,
                            child: ExcludeFocus(
                              child: IgnorePointer(
                                child: ExcludeSemantics(child: child),
                              ),
                            ),
                          ),
                        ?current,
                      ],
                    ),
                    transitionBuilder: (child, animation) {
                      if (child.key != titleKey) {
                        return FadeTransition(opacity: animation, child: child);
                      }
                      return FadeTransition(
                        opacity: animation,
                        child: AnimatedBuilder(
                          animation: animation,
                          child: child,
                          builder: (context, content) => Transform.translate(
                            offset: Offset(0, 6 * (1 - animation.value)),
                            child: content,
                          ),
                        ),
                      );
                    },
                    child: Semantics(
                      key: titleKey,
                      header: true,
                      child: Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Tooltip(
                  message: tr('关闭'),
                  child: DesktopToolbarButton(
                    onPressed: widget.onClose,
                    horizontalPadding: 0,
                    color: colors.onSurfaceVariant,
                    child: const Icon(Icons.close_rounded, size: 18),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsFooterButton extends StatefulWidget {
  const _SettingsFooterButton({required this.version, required this.onTap});

  final String version;
  final VoidCallback onTap;

  @override
  State<_SettingsFooterButton> createState() => _SettingsFooterButtonState();
}

class _SettingsFooterButtonState extends State<_SettingsFooterButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final shape = smoothShape(AppRadius.control);
    final fill = _pressed
        ? colors.onSurface.withValues(alpha: .12)
        : _hovered
        ? colors.onSurface.withValues(alpha: .06)
        : colors.onSurface.withAlpha(0);
    final duration = Motion.of(
      context,
      _pressed
          ? const Duration(milliseconds: 90)
          : const Duration(milliseconds: 170),
    );
    return FocusRing(
      radius: AppRadius.control,
      child: AnimatedContainer(
        duration: duration,
        curve: Curves.easeOutCubic,
        decoration: ShapeDecoration(color: fill, shape: shape),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: widget.onTap,
            onHover: (value) {
              if (_hovered != value) setState(() => _hovered = value);
            },
            onHighlightChanged: (value) {
              if (_pressed != value) setState(() => _pressed = value);
            },
            customBorder: shape,
            splashFactory: NoSplash.splashFactory,
            overlayColor: const WidgetStatePropertyAll(Colors.transparent),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                spacing: 8,
                children: [
                  Flexible(
                    child: Text(
                      appName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (widget.version.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: ShapeDecoration(
                        color: colors.onSurface.withValues(
                          alpha: dark ? .08 : .06,
                        ),
                        shape: smoothShape(AppRadius.tag),
                      ),
                      child: Text(
                        'v${widget.version}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 10.5,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

abstract final class _SettingsNavMetrics {
  static const double itemHeight = 40;
  static const double gap = 3;
  static const double extent = itemHeight + gap;
  static const double indicatorHeight = 18;
  static const double indicatorWidth = 3;

  static (double, double) indicatorSpan(int index) {
    final center = index * extent + itemHeight / 2;
    return (center - indicatorHeight / 2, center + indicatorHeight / 2);
  }
}

typedef _NavSpan = ({double top, double bottom});

class _SettingsNavIndicator extends StatefulWidget {
  const _SettingsNavIndicator({
    required this.index,
    required this.visible,
    required this.color,
  });

  final int index;
  final bool visible;
  final Color color;

  @override
  State<_SettingsNavIndicator> createState() => _SettingsNavIndicatorState();
}

class _SettingsNavIndicatorState extends State<_SettingsNavIndicator>
    with SingleTickerProviderStateMixin {
  static const _lead = Interval(0.0, 0.64, curve: Curves.easeInOutCubic);
  static const _trail = Interval(0.28, 1.0, curve: Curves.easeInOutCubic);

  AnimationController? _controller;
  late _NavSpan _from = _spanFor(widget.index);
  late _NavSpan _to = _from;
  bool _animating = false;

  _NavSpan _spanFor(int index) {
    final (top, bottom) = _SettingsNavMetrics.indicatorSpan(
      index < 0 ? 0 : index,
    );
    return (top: top, bottom: bottom);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_animating && Motion.reduced(context)) {
      _finish();
    }
  }

  @override
  void didUpdateWidget(covariant _SettingsNavIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.visible) {
      final frozen = _currentSpan();
      _finish();
      _from = frozen;
      _to = frozen;
      return;
    }
    final target = _spanFor(widget.index);
    if (!oldWidget.visible) {
      _finish();
      _from = target;
      _to = target;
      return;
    }
    if (widget.index != oldWidget.index) {
      _start(target);
    }
  }

  _NavSpan _currentSpan() {
    if (!_animating) return _to;
    final t = (_controller?.value ?? 1.0).clamp(0.0, 1.0);
    final down = _to.top >= _from.top;
    final topFactor = (down ? _trail : _lead).transform(t);
    final bottomFactor = (down ? _lead : _trail).transform(t);
    final rawTop = lerpDouble(_from.top, _to.top, topFactor)!;
    final rawBottom = lerpDouble(_from.bottom, _to.bottom, bottomFactor)!;
    const maxHeight = _SettingsNavMetrics.indicatorHeight + 112.0;
    double top = rawTop;
    double bottom = rawBottom;
    if (bottom - top > maxHeight) {
      if (down) {
        top = bottom - maxHeight;
      } else {
        bottom = top + maxHeight;
      }
    }
    return (top: top, bottom: bottom);
  }

  void _start(_NavSpan target) {
    final current = _currentSpan();
    final distance = (target.top - current.top).abs();
    final ms = (340 + (distance * 0.16).round()).clamp(340, 440);
    final duration = Motion.of(context, Duration(milliseconds: ms));
    if (duration == Duration.zero || distance < 0.5) {
      _finish();
      _from = target;
      _to = target;
      return;
    }
    _from = current;
    _to = target;
    _animating = true;
    final controller = _controller ??= (AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed || !_animating) return;
        _finish();
        if (mounted) setState(() {});
      }));
    controller.duration = duration;
    unawaited(controller.forward(from: 0));
  }

  void _finish() {
    _animating = false;
    _controller?.stop();
    _from = _to;
  }

  @override
  void dispose() {
    _animating = false;
    _controller?.dispose();
    _controller = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fadeDuration = Motion.of(context, const Duration(milliseconds: 160));
    return Positioned.fill(
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: _animating && _controller != null
              ? _controller!
              : kAlwaysCompleteAnimation,
          builder: (context, _) {
            final span = _currentSpan();
            final height = math.max(2.0, span.bottom - span.top);
            return Stack(
              children: [
                Positioned(
                  left: 0,
                  top: span.top,
                  width: _SettingsNavMetrics.indicatorWidth,
                  height: height,
                  child: AnimatedOpacity(
                    opacity: widget.visible ? 1.0 : 0.0,
                    duration: fadeDuration,
                    curve: Curves.easeOutCubic,
                    child: AnimatedScale(
                      scale: widget.visible ? 1.0 : 0.45,
                      duration: fadeDuration,
                      curve: Curves.easeOutCubic,
                      child: DecoratedBox(
                        key: const ValueKey('settings-nav-indicator'),
                        decoration: ShapeDecoration(
                          color: widget.color,
                          shape: smoothShape(2),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _DesktopSettingsNavItem extends StatefulWidget {
  const _DesktopSettingsNavItem({
    super.key,
    required this.group,
    required this.selected,
    required this.onTap,
  });

  final SettingsGroup group;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_DesktopSettingsNavItem> createState() =>
      _DesktopSettingsNavItemState();
}

class _DesktopSettingsNavItemState extends State<_DesktopSettingsNavItem> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final group = widget.group;
    final selected = widget.selected;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final shape = smoothShape(AppRadius.item);
    final selectedColor = colors.primary.withValues(alpha: dark ? .16 : .10);
    final baseColor = selected ? selectedColor : selectedColor.withAlpha(0);
    final fillColor = _pressed
        ? Color.alphaBlend(colors.onSurface.withValues(alpha: .12), baseColor)
        : _hovered
        ? Color.alphaBlend(colors.onSurface.withValues(alpha: .06), baseColor)
        : baseColor;
    final iconColor = selected
        ? colors.primary
        : _hovered
        ? Color.lerp(colors.onSurfaceVariant, colors.onSurface, .65)!
        : colors.onSurfaceVariant;
    final labelColor = selected || _hovered
        ? colors.onSurface
        : colors.onSurface.withValues(alpha: .82);
    final colorDuration = Motion.of(
      context,
      _pressed
          ? const Duration(milliseconds: 90)
          : const Duration(milliseconds: 170),
    );
    final pressDuration = Motion.of(context, const Duration(milliseconds: 90));
    final iconData = selected ? group.selectedIcon ?? group.icon : group.icon;
    final hasDistinctIcon =
        group.selectedIcon != null && group.selectedIcon != group.icon;
    final iconWidget = AnimatedScale(
      scale: _pressed ? 0.92 : 1.0,
      duration: pressDuration,
      curve: Curves.easeOutCubic,
      child: TweenAnimationBuilder<Color?>(
        tween: ColorTween(end: iconColor),
        duration: colorDuration,
        curve: Curves.easeOut,
        builder: (context, color, _) {
          final glyph = Icon(
            iconData,
            key: hasDistinctIcon ? ValueKey(selected) : null,
            size: 18,
            color: color,
          );
          if (!hasDistinctIcon) return glyph;
          return AnimatedSwitcher(
            duration: Motion.of(context, const Duration(milliseconds: 180)),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeOut,
            transitionBuilder: (child, animation) => ScaleTransition(
              scale: Tween(begin: 0.86, end: 1.0).animate(animation),
              child: FadeTransition(opacity: animation, child: child),
            ),
            child: glyph,
          );
        },
      ),
    );
    return Semantics(
      selected: selected,
      button: true,
      child: FocusRing(
        radius: AppRadius.item,
        child: AnimatedContainer(
          duration: colorDuration,
          curve: Curves.easeOutCubic,
          height: _SettingsNavMetrics.itemHeight,
          decoration: ShapeDecoration(color: fillColor, shape: shape),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: widget.onTap,
              onHover: (value) {
                if (_hovered != value) setState(() => _hovered = value);
              },
              onHighlightChanged: (value) {
                if (_pressed != value) setState(() => _pressed = value);
              },
              customBorder: shape,
              splashFactory: NoSplash.splashFactory,
              overlayColor: const WidgetStatePropertyAll(Colors.transparent),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  spacing: 11,
                  children: [
                    iconWidget,
                    Expanded(
                      child: Transform.translate(
                        offset: const Offset(0, -1.0),
                        child: AnimatedDefaultTextStyle(
                          duration: colorDuration,
                          curve: Curves.easeOut,
                          style: theme.textTheme.bodyMedium!.copyWith(
                            fontSize: 13.5,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: labelColor,
                          ),
                          child: Text(
                            group.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

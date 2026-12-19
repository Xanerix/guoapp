import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../app_update.dart';
import '../../local_store.dart';
import '../../resource_settings_editor.dart';
import '../app_scope.dart';
import '../shell/app_shell.dart';
import '../shell/page_transition.dart';
import '../../page_animation.dart';
import '../users/users_view.dart';
import '../widgets/bar_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import 'appearance_settings.dart';
import 'settings_rows.dart';
import 'settings_sections.dart';

Future<void> openSettings(BuildContext context, LocalStore store) =>
    Navigator.of(
      context,
      rootNavigator: true,
    ).push<void>(MaterialPageRoute(builder: (_) => SettingsPage(store: store)));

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
    openPage<void>(context, (_) => _NetworkSettingsPage(store: store));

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
    body: ListView(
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
  );
}

void _openFullPage(BuildContext context, String title, WidgetBuilder body) =>
    openPage<void>(
      context,
      (context) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: body(context),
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
        builder: (context, _) => ListView(
          dragStartBehavior: AppScope.dragStartOf(context),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            GroupCard(
              children: [
                for (final group in SettingsGroup.values)
                  if (group.visibleFor(television: television))
                    SettingsTile(
                      icon: group.icon,
                      title: group.label,
                      subtitle: _summary(group),
                      onTap: () => _openGroup(group),
                    ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _openGroup(SettingsGroup group) => openPage<void>(
    context,
    (context) => Scaffold(
      appBar: AppBar(title: Text(group.label)),
      body: ListView(
        dragStartBehavior: AppScope.dragStartOf(context),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [_section(group)],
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
                  length: groups.length,
                  initialIndex: groups.indexOf(_group),
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final scale =
                          MediaQuery.textScalerOf(context).scale(14) / 14;
                      final labelWidth = (englishActive ? 94 : 32) * scale;
                      final compact =
                          box.maxWidth < groups.length * (labelWidth + 52);
                      final radius = BorderRadius.circular(14);
                      const inset = 4.0;
                      const weight = 2.0;
                      final scrollable =
                          box.maxWidth < groups.length * (labelWidth + 16);
                      return TabBar(
                        splashBorderRadius: radius,
                        overlayColor: WidgetStateProperty.resolveWith(
                          (states) => states.contains(WidgetState.focused)
                              ? colors.primary.withValues(alpha: .10)
                              : Colors.transparent,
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
                        indicator: BoxDecoration(
                          color: colors.primaryContainer,
                          borderRadius: radius,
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
                                radius: radius,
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
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: subpage != null,
          child: ExcludeFocus(
            excluding: subpage != null,
            child: AnimatedPageStack(
              animation: television
                  ? PageAnimation.none
                  : PageAnimationScope.of(context),
              keepAlive: false,
              fullWidthSlide:
                  AppScope.formFactorOf(context) == FormFactor.window,
              index: _group.index,
              children: [
                for (final group in SettingsGroup.values)
                  Builder(
                    builder: (_) => Column(
                      key: ValueKey(group),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _DetailHeader(
                          title: group.label,
                          top: top,
                          right: right,
                        ),
                        Expanded(child: content(group)),
                      ],
                    ),
                  ),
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
    );
  }
}

class _SettingsTabLabel extends StatefulWidget {
  const _SettingsTabLabel({
    required this.group,
    required this.selected,
    required this.compact,
    required this.scrollable,
    required this.radius,
  });

  final SettingsGroup group;
  final bool selected;
  final bool compact;
  final bool scrollable;
  final BorderRadius radius;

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
      child: Container(
        width: widget.scrollable ? null : double.infinity,
        height: double.infinity,
        padding: EdgeInsets.symmetric(horizontal: widget.scrollable ? 10 : 0),
        decoration: BoxDecoration(
          color: _hovered && !widget.selected
              ? colors.onSurface.withValues(alpha: .08)
              : null,
          borderRadius: widget.radius,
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

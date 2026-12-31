import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../download_converter.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import '../detail/detail_page.dart';
import '../downloads/downloads_page.dart';
import '../history/history_page.dart';
import '../modules/modules_page.dart';
import '../shell/app_shell.dart';
import '../settings/settings_page.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/list_motion.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/group_card.dart';

class MinePage extends StatelessWidget {
  const MinePage({
    super.key,
    required this.store,
    required this.downloads,
    required this.converter,
    required this.merges,
    required this.entryFocus,
    required this.onExitUp,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final DownloadConverter converter;
  final MergeQueue merges;
  final FocusNode entryFocus;
  final VoidCallback onExitUp;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: StaggerScope(
        maxWave: 6,
        offsetY: 16,
        child: ListenableBuilder(
          listenable: store,
          builder: (context, _) => switch (AppScope.formFactorOf(context)) {
            FormFactor.phone => _phone(context),
            FormFactor.pad || FormFactor.window => _wide(context),
            FormFactor.television => _television(context),
          },
        ),
      ),
    ),
  );

  void _openHistory(BuildContext context) =>
      openPage<void>(context, (_) => HistoryPage(store: store));

  void _openDownloads(BuildContext context) => openPage<void>(
    context,
    (context) => DownloadsPage(
      store: store,
      downloads: downloads,
      showDownloaded:
          AppScope.of(context).television &&
          downloads.counts.pending == 0 &&
          downloads.completed > 0,
      converter: converter,
      merges: merges,
    ),
  );

  Widget _userCard(BuildContext context) =>
      _UserCard(store: store, onTap: () => openUsers(context, store));

  void _openModules(BuildContext context) =>
      openPage<void>(context, (_) => ModulesPage(store: store));

  void _openSettings(BuildContext context) => openSettings(context, store);

  Widget _entries(BuildContext context) => GroupCard(
    children: [
      if (store.canDownload)
        SettingsTile(
          icon: Icons.download_rounded,
          title: tr('下载'),
          onTap: () => _openDownloads(context),
        ),
      if (store.profile.admin)
        SettingsTile(
          icon: Icons.extension_outlined,
          title: tr('模块'),
          onTap: () => _openModules(context),
        ),
      SettingsTile(
        icon: Icons.settings_outlined,
        title: tr('设置'),
        onTap: () => _openSettings(context),
      ),
    ],
  );

  Widget _poster(
    BuildContext context,
    WatchEntry entry,
    double? width, {
    FocusNode? focusNode,
  }) {
    final drama = entry.drama;
    final total = drama.episodes;
    return ProgressPoster(
      drama: drama,
      width: width,
      focusNode: focusNode,
      progress: total > 0 ? entry.episode / total : 0,
      caption: total > 0 && entry.episode >= total && entry.finished
          ? tr('已看完')
          : tr('看到第 {0} 集', [entry.episode]),
      tag: SourceSite.byId(drama.source).name,
      onTap: () => openDramaDetail(context, store, drama),
    );
  }

  Widget _phone(BuildContext context) {
    const width = 100.0;
    final history = store.history.take(20).toList();
    return ListView(
      dragStartBehavior: AppScope.dragStartOf(context),
      padding: EdgeInsets.only(
        bottom: MediaQuery.paddingOf(context).bottom + 24,
      ),
      children: [
        PageHeader(title: tr('我的')),
        StaggerWave(
          wave: 0,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _userCard(context),
          ),
        ),
        StaggerWave(
          wave: 1,
          child: SectionHeader(
            title: tr('最近观看'),
            action: tr('全部'),
            onAction: () => _openHistory(context),
          ),
        ),
        const SizedBox(height: 6),
        if (history.isEmpty)
          const StaggerWave(
            wave: 2,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: _EmptyHistory(height: 150),
            ),
          )
        else
          SizedBox(
            height: ProgressPoster.extentFor(context, width),
            child: ListMotion(
              ids: history.map((entry) => entry.drama.id),
              filter: store.profile.id,
              builder: (changes) => ListView.separated(
                findItemIndexCallback: changes.indexOf,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: history.length,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (context, index) => changes.item(
                  StaggerWave(
                    key: ValueKey(history[index].drama.id),
                    wave: 2 + index,
                    child: _poster(context, history[index], width),
                  ),
                  position: (i) => Offset(i * (width + 10), 0),
                ),
              ),
            ),
          ),
        const SizedBox(height: 16),
        StaggerWave(
          wave: 3,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _entries(context),
          ),
        ),
      ],
    );
  }

  Widget _wide(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final side = desktop ? 360.0 : 340.0;
    final gap = desktop ? 32.0 : 28.0;
    final minimum = desktop ? 140.0 : 120.0;
    final columnGap = desktop ? 18.0 : 16.0;
    final body = _MineWideBody(
      page: this,
      desktop: desktop,
      side: side,
      gap: gap,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - 48;
        final split = width >= side + gap + 400;
        final gridWidth = split ? width - side - gap : width;
        final columns = ((gridWidth + columnGap) / (minimum + columnGap))
            .floor()
            .clamp(1, 99);
        return _MineLayoutScope(split: split, columns: columns, child: body);
      },
    );
  }

  Widget _television(BuildContext context) {
    const columns = 7;
    const gap = 20.0;
    const padding = EdgeInsets.fromLTRB(
      televisionInset,
      14,
      televisionInset,
      27,
    );
    final history = store.history;
    final recent = history.take(columns - 1).toList();
    return LayoutBuilder(
      builder: (context, constraints) {
        var entryWave = 2;
        final tile =
            (constraints.maxWidth - padding.horizontal - gap * (columns - 1)) /
            columns;
        final page = SingleChildScrollView(
          padding: padding,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight - padding.vertical,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              spacing: 22,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 14,
                  children: [
                    StaggerWave(
                      wave: 0,
                      child: Semantics(
                        header: true,
                        child: Text(
                          tr('最近观看'),
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    if (recent.isEmpty)
                      const StaggerWave(
                        wave: 1,
                        child: _EmptyHistory(height: 200),
                      )
                    else
                      ListMotion(
                        ids: recent.map((entry) => entry.drama.id),
                        filter: store.profile.id,
                        builder: (changes) => Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: gap,
                          children: [
                            for (final (index, entry) in recent.indexed)
                              changes.item(
                                StaggerWave(
                                  key: ValueKey(entry.drama.id),
                                  wave: 1 + index,
                                  child: _poster(
                                    context,
                                    entry,
                                    tile,
                                    focusNode: index == 0 ? entryFocus : null,
                                  ),
                                ),
                                position: (i) => Offset(i * (tile + gap), 0),
                              ),
                            StaggerWave(
                              wave: 1 + recent.length,
                              child: SizedBox(
                                width: tile,
                                child: _AllHistoryTile(
                                  count: history.length,
                                  onTap: () => _openHistory(context),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                Row(
                  spacing: 20,
                  children: [
                    Expanded(
                      child: StaggerWave(
                        wave: 2,
                        child: _TelevisionEntry(
                          icon: Icons.person_rounded,
                          primary: true,
                          focusNode: recent.isEmpty ? entryFocus : null,
                          title: store.profile.name,
                          subtitle: tr('切换用户'),
                          onTap: () => openUsers(context, store),
                        ),
                      ),
                    ),
                    if (downloads.available)
                      Expanded(
                        child: StaggerWave(
                          wave: ++entryWave,
                          child: ListenableBuilder(
                            listenable: downloads,
                            builder: (context, _) => _TelevisionEntry(
                              icon: Icons.download_rounded,
                              title: tr('下载'),
                              subtitle: downloads.active > 0
                                  ? tr('{0} 集下载中', [downloads.active])
                                  : downloads.counts.pending > 0
                                  ? tr('未完成 {0} 集', [downloads.counts.pending])
                                  : downloads.completed > 0
                                  ? tr('已下载 {0} 集', [downloads.completed])
                                  : tr('离线管理'),
                              onTap: () => _openDownloads(context),
                            ),
                          ),
                        ),
                      ),
                    if (store.profile.admin)
                      Expanded(
                        child: StaggerWave(
                          wave: ++entryWave,
                          child: _TelevisionEntry(
                            icon: Icons.extension_outlined,
                            title: tr('模块'),
                            subtitle: tr('管理站源'),
                            onTap: () => _openModules(context),
                          ),
                        ),
                      ),
                    Expanded(
                      child: StaggerWave(
                        wave: ++entryWave,
                        child: _TelevisionEntry(
                          icon: Icons.settings_outlined,
                          title: tr('设置'),
                          subtitle: tr('外观与播放'),
                          onTap: () => _openSettings(context),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
        return Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) {
            if (event is KeyUpEvent ||
                event.logicalKey != LogicalKeyboardKey.arrowUp) {
              return KeyEventResult.ignored;
            }
            final moved = FocusManager.instance.primaryFocus?.focusInDirection(
              TraversalDirection.up,
            );
            if (moved != true) onExitUp();
            return KeyEventResult.handled;
          },
          child: page,
        );
      },
    );
  }

  Widget _historyGrid(
    BuildContext context,
    int columns, {
    required bool desktop,
  }) {
    final columnGap = desktop ? 18.0 : 16.0;
    final rowGap = desktop ? 22.0 : 20.0;
    final history = store.history.take(columns * 2).toList();
    if (history.isEmpty) {
      return const StaggerWave(wave: 2, child: _EmptyHistory(height: 240));
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final stride = (constraints.maxWidth + columnGap) / columns;
        final rowStride =
            ProgressPoster.extentFor(context, stride - columnGap) + rowGap;
        Offset position(int i) =>
            Offset((i % columns) * stride, (i ~/ columns) * rowStride);
        return ListMotion(
          ids: history.map((entry) => entry.drama.id),
          filter: (store.profile.id, columns),
          builder: (changes) => Column(
            spacing: rowGap,
            children: [
              for (var start = 0; start < history.length; start += columns)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: columnGap,
                  children: [
                    for (var index = start; index < start + columns; index++)
                      Expanded(
                        child: index < history.length
                            ? changes.item(
                                StaggerWave(
                                  key: ValueKey(history[index].drama.id),
                                  wave:
                                      1 +
                                      (index ~/ columns) +
                                      (index % columns),
                                  child: _poster(context, history[index], null),
                                ),
                                position: position,
                              )
                            : const SizedBox.shrink(),
                      ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }
}

class _MineLayoutScope extends InheritedWidget {
  const _MineLayoutScope({
    required this.split,
    required this.columns,
    required super.child,
  });
  final bool split;
  final int columns;

  static _MineLayoutScope of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_MineLayoutScope>()!;

  @override
  bool updateShouldNotify(_MineLayoutScope oldWidget) =>
      split != oldWidget.split || columns != oldWidget.columns;
}

class _MineWideBody extends StatelessWidget {
  const _MineWideBody({
    required this.page,
    required this.desktop,
    required this.side,
    required this.gap,
  });
  final MinePage page;
  final bool desktop;
  final double side;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final layout = _MineLayoutScope.of(context);
    final split = layout.split;
    const sectionPadding = EdgeInsets.fromLTRB(4, 12, 0, 0);
    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StaggerWave(wave: 0, child: page._userCard(context)),
        const SizedBox(height: 16),
        StaggerWave(wave: 1, child: page._entries(context)),
      ],
    );
    final recent = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StaggerWave(
          wave: split ? 0 : 2,
          child: SectionHeader(
            title: tr('最近观看'),
            action: tr('全部'),
            onAction: () => page._openHistory(context),
            padding: split ? const EdgeInsets.only(left: 4) : sectionPadding,
          ),
        ),
        const SizedBox(height: 10),
        page._historyGrid(context, layout.columns, desktop: desktop),
      ],
    );
    return ListView(
      padding: const EdgeInsets.only(bottom: 32),
      children: [
        PageHeader(title: tr('我的')),
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 8, 32, 0),
          child: split
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: gap,
                  children: [
                    SizedBox(width: side, child: summary),
                    Expanded(child: recent),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [summary, recent],
                ),
        ),
      ],
    );
  }
}

class _UserCard extends StatelessWidget {
  const _UserCard({required this.store, required this.onTap});
  final LocalStore store;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final profile = store.profile;
    return FocusRing(
      radius: AppRadius.card,
      child: Material(
        color: colors.surfaceContainer,
        shape: smoothShape(AppRadius.card),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              spacing: 14,
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: ShapeDecoration(
                    color: colors.primary,
                    shape: smoothShape(AppRadius.item),
                  ),
                  child: Icon(
                    Icons.person_rounded,
                    size: 26,
                    color: colors.onPrimary,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 2,
                    children: [
                      Text(
                        profile.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        tr('{0} · 轻点切换用户', [
                          profile.admin ? tr('管理员') : tr('普通用户'),
                        ]),
                        style: TextStyle(
                          fontSize: 13,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AllHistoryTile extends StatelessWidget {
  const _AllHistoryTile({required this.count, required this.onTap});
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FocusRing(
      radius: AppRadius.item,
      child: Material(
        color: colors.surfaceContainer,
        shape: smoothShape(AppRadius.item),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: AspectRatio(
            aspectRatio: 2 / 3,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: colors.secondaryContainer,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.chevron_right_rounded,
                    color: colors.onSecondaryContainer,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  tr('全部'),
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  tr('{0} 部', [count]),
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TelevisionEntry extends StatelessWidget {
  const _TelevisionEntry({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.primary = false,
    this.focusNode,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool primary;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FocusRing(
      radius: AppRadius.card,
      scale: 1,
      child: Material(
        color: colors.surfaceContainer,
        shape: smoothShape(AppRadius.card),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          focusNode: focusNode,
          focusColor: Colors.transparent,
          onTap: onTap,
          child: SizedBox(
            height: 84,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                spacing: 12,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: primary
                          ? colors.primaryContainer
                          : colors.secondaryContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      icon,
                      size: primary ? 26 : 24,
                      color: primary
                          ? colors.onPrimaryContainer
                          : colors.onSecondaryContainer,
                    ),
                  ),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 2,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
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

class _EmptyHistory extends StatelessWidget {
  const _EmptyHistory({required this.height});
  final double height;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      height: height,
      decoration: ShapeDecoration(
        shape: smoothShape(AppRadius.card),
        color: colors.surfaceContainer,
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 8,
        children: [
          Icon(Icons.history_rounded, size: 32, color: colors.onSurfaceVariant),
          Text(
            tr('还没有观看记录'),
            style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

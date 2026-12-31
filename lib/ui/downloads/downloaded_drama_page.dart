import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../download_collections.dart';
import '../../download_export.dart';
import '../../download_merge.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../media_pipeline.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../player/docked_playback_bar.dart';
import '../player/playback_handle.dart';
import '../player/playback_page.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/bar_button.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/list_motion.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/motion/playback_route.dart';
import '../widgets/status_view.dart';
import 'download_actions.dart';
import 'merge_actions.dart';

class DownloadedDramaPage extends StatefulWidget {
  const DownloadedDramaPage({
    super.key,
    required this.store,
    required this.downloads,
    required this.merges,
    required this.drama,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final MergeQueue merges;
  final Drama drama;

  @override
  State<DownloadedDramaPage> createState() => _DownloadedDramaPageState();
}

class _DownloadedDramaPageState extends State<DownloadedDramaPage> {
  DownloadCollectionUpdater? _updater;
  Set<String>? _selection;
  bool _busy = false;
  bool _playing = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updater ??= DownloadCollectionUpdater(
      AppScope.of(context).repository,
      widget.store,
    );
  }

  @override
  void dispose() {
    _updater?.dispose();
    super.dispose();
  }

  Future<void> _fill(Drama drama) async {
    final updater = _updater!;
    final inspection = updater.inspect(drama, widget.downloads.jobs)..ignore();
    final plan = await showDialog<DownloadFill>(
      context: context,
      builder: (context) => _FillDialog(inspection: inspection),
    );
    if (plan == null || !mounted) return;
    await updater.fill(plan);
    if (!mounted) return;
    showMessage(context, updater.error ?? updater.status);
    await widget.downloads.refresh();
  }

  Future<void> _remove(DownloadedDrama item, Set<String> ids) async {
    if (ids.isEmpty ||
        !await confirmRemoval(
          context,
          title: tr('删除 {0} 集？', [ids.length]),
          message: tr('视频文件会一起删除。'),
          action: tr('删除'),
        ) ||
        !mounted) {
      return;
    }
    setState(() => _busy = true);
    final removed = await removeDownloads(
      context,
      ids.toList(),
      done: tr('已删除'),
    );
    await widget.downloads.refresh();
    if (!mounted) return;
    if (removed && ids.length == item.episodes.length) {
      Navigator.pop(context);
    } else {
      setState(() {
        _busy = false;
        _selection = null;
      });
    }
  }

  Future<void> _merge(DownloadedDrama item, Set<String> ids) async {
    setState(() => _busy = true);
    final queued = await enqueueMerges(context, widget.merges, [
      [
        for (final job in item.episodes)
          if (ids.contains(job.id)) job,
      ],
    ]);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (queued) _selection = null;
    });
  }

  Future<void> _export(DownloadedDrama item, Set<String> ids) async {
    final repository = AppScope.of(context).repository;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context, rootNavigator: true);
    final jobs = [
      for (final job in item.episodes)
        if (ids.contains(job.id)) job,
    ];
    try {
      if (!await AppDevice.requestVideoExport()) {
        throw AppFailure(tr('未获得存储权限，无法导出'));
      }
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('$error')));
      return;
    }
    if (!mounted) return;
    final delete = widget.store.deleteAfterManualExport;
    final exported = ValueNotifier(0);
    setState(() => _busy = true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(tr('导出到 Movies')),
          content: ValueListenableBuilder(
            valueListenable: exported,
            builder: (context, count, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                Text(tr('已导出 {0} / {1} 集', [count, jobs.length])),
                LinearProgressIndicator(value: count / jobs.length),
              ],
            ),
          ),
        ),
      ),
    );
    final failures = <String>[];
    for (final job in jobs) {
      try {
        await exportDownload(repository, job, delete: delete);
        exported.value++;
      } catch (error) {
        failures.add('$error');
      }
    }
    navigator.pop();
    await widget.downloads.refresh();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          failures.isEmpty
              ? tr('已导出到 Movies/{0}', [safeFileName(item.drama.title)])
              : tr('{0} 集未能导出：{1}', [failures.length, failures.first]),
        ),
      ),
    );
    if (!mounted) return;
    if (delete && exported.value == item.episodes.length) {
      Navigator.pop(context);
    } else {
      setState(() {
        _busy = false;
        _selection = null;
      });
    }
  }

  Future<void> _cacheSelectedDanmaku(
    DownloadedDrama item,
    Set<String> ids,
  ) async {
    final jobs = [
      for (final job in item.episodes)
        if (ids.contains(job.id)) job,
    ];
    if (jobs.isEmpty) return;
    await _cacheDanmakuJobs(item, jobs);
  }

  Future<int> _resolveJobDurationMs(
    AppRepository repository,
    MediaExecutor executor,
    DownloadJob job,
  ) async {
    if (job.durationMs > 0) return job.durationMs;
    final plan = await repository.localPlayback(job.drama, job.episode);
    if (plan == null || !plan.local) {
      throw AppFailure(tr('第 {0} 集本地文件不可用', [job.episode.number]));
    }
    try {
      final probe = await executor.probe(plan.url);
      if (probe.duration.isFinite && probe.duration > 0) {
        return (probe.duration * 1000).round();
      }
      throw AppFailure(tr('无法读取第 {0} 集时长', [job.episode.number]));
    } finally {
      if (plan.session.isNotEmpty) {
        unawaited(repository.release(plan.session));
      }
    }
  }

  Future<void> _cacheDanmakuJobs(
    DownloadedDrama item,
    List<DownloadJob> jobs,
  ) async {
    final repository = AppScope.of(context).repository;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context, rootNavigator: true);
    final executor = FFmpegExecutor();
    final progress = ValueNotifier(0);
    var stopped = false;
    setState(() => _busy = true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(tr('缓存弹幕')),
          content: ValueListenableBuilder(
            valueListenable: progress,
            builder: (context, count, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                Text(tr('已处理 {0} / {1} 集', [count, jobs.length])),
                LinearProgressIndicator(value: count / jobs.length),
              ],
            ),
          ),
          actions: [
            FocusRing(
              child: TextButton(
                onPressed: () => stopped = true,
                child: Text(tr('停止')),
              ),
            ),
          ],
        ),
      ),
    );
    var succeeded = 0;
    var totalItems = 0;
    final failures = <String>[];
    for (final job in jobs) {
      if (stopped) break;
      try {
        final durationMs = await _resolveJobDurationMs(
          repository,
          executor,
          job,
        );
        if (stopped) break;
        totalItems += await repository.cacheDownloadDanmaku(
          job.id,
          durationMs: durationMs,
        );
        succeeded++;
      } catch (error) {
        failures.add('$error');
      }
      progress.value++;
    }
    navigator.pop();
    progress.dispose();
    await widget.downloads.refresh();
    final summary = stopped
        ? tr('已停止，已缓存 {0} 集弹幕（共 {1} 条）', [succeeded, totalItems])
        : failures.isEmpty
        ? tr('已缓存 {0} 集弹幕，共 {1} 条', [succeeded, totalItems])
        : tr('已缓存 {0} 集，{1} 集失败：{2}', [
            succeeded,
            failures.length,
            failures.first,
          ]);
    messenger.showSnackBar(SnackBar(content: Text(summary)));
    if (!mounted) return;
    setState(() {
      _busy = false;
      _selection = null;
    });
  }

  Future<void> _play(DownloadedDrama item, int index) async {
    if (_playing) return;
    _playing = true;
    final episode = item.episodes[index].episode;
    final watch = widget.store.watched(item.drama.id);
    final position = watch?.episode == episode.number && !watch!.finished
        ? watch.position
        : 0.0;
    final background = AppScope.of(context).backgroundPlayback;
    final docked = background?.takeMatching(
      item.drama.id,
      episodeCount: item.episodes.length,
      index: index,
      episodeNumber: episode.number,
    );
    final PlaybackHandle handle;
    if (docked != null) {
      handle = docked;
      if (index != handle.session.index) {
        handle.session.start(index, position: position);
      } else if (handle.session.paused) {
        handle.session.setPlaying(true);
      }
    } else {
      background?.stop();
      handle = PlaybackHandle(
        repository: AppScope.of(context).repository,
        store: widget.store,
        detail: DramaDetail(item.drama, [
          for (final job in item.episodes) job.episode,
        ]),
        index: index,
        position: position,
        preopen: widget.store.playbackPreferences.preopens(
          television: AppScope.of(context).television,
        ),
        television: AppScope.of(context).television,
      );
      handle.session.start(index, position: position);
    }
    await Navigator.of(context, rootNavigator: true).push(
      buildPlaybackRoute<void>(
        context,
        builder: (_) => PlaybackPage(store: widget.store, handle: handle),
      ),
    );
    _playing = false;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.store, widget.downloads, _updater]),
    builder: (context, _) {
      final item = widget.downloads.groups
          .where((entry) => entry.drama.id == widget.drama.id)
          .firstOrNull;
      final selection = item == null
          ? null
          : _selection?.intersection({for (final job in item.episodes) job.id});
      final phone = AppScope.formFactorOf(context) == FormFactor.phone;
      return PopScope(
        canPop: _selection == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _selection = null);
        },
        child: phone
            ? _phone(context, item, selection)
            : _wide(context, item, selection),
      );
    },
  );

  Widget _textButton(String label, VoidCallback? onPressed, {IconData? icon}) {
    if (AppScope.of(context).television && icon != null) {
      return BarButton(icon: icon, tooltip: label, onPressed: onPressed);
    }
    return FocusRing(
      child: icon == null
          ? TextButton(onPressed: onPressed, child: Text(label))
          : TextButton.icon(
              onPressed: onPressed,
              icon: Icon(icon, size: 18),
              label: Text(label),
            ),
    );
  }

  Widget _fillButton(Drama drama, {bool icon = true}) => _textButton(
    tr('补齐缺集'),
    _updater!.busy || _busy ? null : () => _fill(drama),
    icon: icon ? Icons.refresh_rounded : null,
  );

  void _openDetail(Drama drama) =>
      openDramaDetail(context, widget.store, drama);

  Widget _editButton(DownloadedDrama? item, {bool icon = true}) => _textButton(
    tr('编辑'),
    item == null ? null : () => setState(() => _selection = {}),
    icon: icon ? Icons.check_box_outlined : null,
  );

  Widget _selectAll(DownloadedDrama item, Set<String> selection) {
    final all = {for (final job in item.episodes) job.id};
    final everything = selection.length == all.length;
    return _textButton(
      everything ? tr('取消全选') : tr('全选'),
      () => setState(() => _selection = everything ? {} : all),
    );
  }

  Widget _mergeButton(
    DownloadedDrama item,
    Set<String> selection, {
    bool compact = false,
  }) => FocusRing(
    child: FilledButton.tonalIcon(
      style: compact
          ? FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6),
            )
          : null,
      onPressed: selection.length < 2 || _busy
          ? null
          : () => _merge(item, selection),
      icon: Icon(Icons.merge_rounded, size: compact ? 16 : 18),
      label: Text(tr('合并'), maxLines: 1, softWrap: false),
    ),
  );

  Widget _danmakuButton(
    DownloadedDrama item,
    Set<String> selection, {
    bool compact = false,
  }) => FocusRing(
    child: FilledButton.tonalIcon(
      style: compact
          ? FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6),
            )
          : null,
      onPressed: selection.isEmpty || _busy
          ? null
          : () => _cacheSelectedDanmaku(item, selection),
      icon: Icon(Icons.subtitles_outlined, size: compact ? 16 : 18),
      label: Text(tr('弹幕'), maxLines: 1, softWrap: false),
    ),
  );

  Widget _exportButton(
    DownloadedDrama item,
    Set<String> selection, {
    bool compact = false,
  }) => FocusRing(
    child: FilledButton.tonalIcon(
      style: compact
          ? FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6),
            )
          : null,
      onPressed: selection.isEmpty || _busy
          ? null
          : () => _export(item, selection),
      icon: Icon(Icons.drive_folder_upload_outlined, size: compact ? 16 : 18),
      label: Text(tr('导出'), maxLines: 1, softWrap: false),
    ),
  );

  Widget _deleteButton(
    DownloadedDrama item,
    Set<String> selection, {
    bool compact = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    return FocusRing(
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
          padding: compact ? const EdgeInsets.symmetric(horizontal: 6) : null,
        ),
        onPressed: selection.isEmpty || _busy
            ? null
            : () => _remove(item, selection),
        icon: Icon(Icons.delete_outline_rounded, size: compact ? 16 : 18),
        label: Text(tr('删除'), maxLines: 1, softWrap: false),
      ),
    );
  }

  Widget _phone(
    BuildContext context,
    DownloadedDrama? item,
    Set<String>? selection,
  ) {
    final drama = item?.drama ?? widget.drama;
    return Scaffold(
      appBar: selection == null || item == null
          ? AppBar(
              title: Text(drama.title),
              actions: [
                _textButton(tr('详情'), () => _openDetail(drama)),
                _editButton(item, icon: false),
                const SizedBox(width: 8),
              ],
            )
          : AppBar(
              leading: IconButton(
                tooltip: tr('退出编辑'),
                onPressed: () => setState(() => _selection = null),
                icon: const Icon(Icons.close_rounded),
              ),
              title: Text(tr('已选择 {0} 集', [selection.length])),
              actions: [
                _fillButton(drama, icon: false),
                _selectAll(item, selection),
                const SizedBox(width: 8),
              ],
            ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: _content(context, item, selection, inset: 16),
      ),
      bottomNavigationBar: selection == null || item == null
          ? DockedPlaybackBar(store: widget.store, bottomInset: true)
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DockedPlaybackBar(store: widget.store),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: SizedBox(
                      height: 48,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 8,
                        children: [
                          Expanded(
                            child: _mergeButton(item, selection, compact: true),
                          ),
                          if (SourceSite.byId(item.drama.source).danmaku)
                            Expanded(
                              child: _danmakuButton(
                                item,
                                selection,
                                compact: true,
                              ),
                            ),
                          if (Platform.isAndroid)
                            Expanded(
                              child: _exportButton(
                                item,
                                selection,
                                compact: true,
                              ),
                            ),
                          Expanded(
                            child: _deleteButton(
                              item,
                              selection,
                              compact: true,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _wide(
    BuildContext context,
    DownloadedDrama? item,
    Set<String>? selection,
  ) {
    final drama = item?.drama ?? widget.drama;
    final editing = selection != null && item != null;
    final television = AppScope.of(context).television;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: television
                  ? const EdgeInsets.fromLTRB(
                      televisionInset,
                      27,
                      televisionInset,
                      0,
                    )
                  : const EdgeInsets.fromLTRB(12, 8, 24, 8),
              child: SizedBox(
                height: 48,
                child: Row(
                  spacing: 8,
                  children: [
                    if (!television)
                      ToggleIconSwitcher(
                        child: editing
                            ? IconButton(
                                key: const ValueKey('close'),
                                tooltip: tr('退出编辑'),
                                onPressed: () =>
                                    setState(() => _selection = null),
                                icon: const Icon(Icons.close_rounded),
                              )
                            : const BackButton(key: ValueKey('back')),
                      ),
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: FadeSwitcher(
                          duration: Motion.short,
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            editing
                                ? tr('已选择 {0} 集', [selection.length])
                                : drama.title,
                            key: ValueKey(editing),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: television ? 22 : 28,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                    ),
                    FadeSwitcher(
                      duration: Motion.short,
                      alignment: AlignmentDirectional.centerEnd,
                      child: editing
                          ? Row(
                              key: const ValueKey('editing'),
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                _fillButton(drama),
                                _selectAll(item, selection),
                                _mergeButton(item, selection),
                                if (SourceSite.byId(item.drama.source).danmaku)
                                  _danmakuButton(item, selection),
                                if (Platform.isAndroid)
                                  _exportButton(item, selection),
                                _deleteButton(item, selection),
                                _textButton(
                                  tr('完成'),
                                  () => setState(() => _selection = null),
                                ),
                              ],
                            )
                          : Row(
                              key: const ValueKey('normal'),
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                _textButton(
                                  tr('详情'),
                                  () => _openDetail(drama),
                                  icon: Icons.info_outline_rounded,
                                ),
                                _editButton(item),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: _content(
                context,
                item,
                selection,
                inset: television ? televisionInset : 24,
                lead: television ? null : 68,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _content(
    BuildContext context,
    DownloadedDrama? item,
    Set<String>? selection, {
    required double inset,
    double? lead,
  }) {
    final colors = Theme.of(context).colorScheme;
    final updater = _updater!;
    final danmakuSupported =
        item != null && SourceSite.byId(item.drama.source).danmaku;
    final danmakuCached = item == null
        ? 0
        : item.episodes.where((job) => job.danmakuCached).length;
    final header = <Widget>[
      if (item != null)
        Padding(
          padding: EdgeInsets.fromLTRB(lead ?? inset, 4, inset, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SourceTag(item.drama.source),
              Text(
                [
                  tr('已下载 {0} 集', [item.episodes.length]),
                  formatBytes(item.bytes),
                  if (danmakuSupported)
                    tr('弹幕 {0}/{1}', [danmakuCached, item.episodes.length]),
                  if (item.pending > 0) tr('另有 {0} 集在下载中', [item.pending]),
                ].join(' · '),
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
            ],
          ),
        ),
      if (updater.busy)
        Padding(
          padding: EdgeInsets.fromLTRB(inset, 8, inset, 0),
          child: Material(
            color: colors.secondaryContainer,
            shape: smoothShape(AppRadius.control),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
              child: Row(
                spacing: 12,
                children: [
                  Expanded(
                    child: Text(
                      updater.status,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.onSecondaryContainer,
                      ),
                    ),
                  ),
                  _textButton(tr('停止'), updater.cancel),
                ],
              ),
            ),
          ),
        ),
    ];
    return FadeSwitcher(
      scale: true,
      child: KeyedSubtree(
        key: ValueKey(item == null),
        child: _contentBody(context, item, selection, header, inset),
      ),
    );
  }

  Widget _contentBody(
    BuildContext context,
    DownloadedDrama? item,
    Set<String>? selection,
    List<Widget> header,
    double inset,
  ) {
    if (item == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...header,
          Expanded(
            child: StatusView(
              title: tr('没有已下载的剧集'),
              icon: Icons.download_done_rounded,
            ),
          ),
        ],
      );
    }
    return _EpisodeList(
      header: header,
      episodes: item.episodes,
      watched: widget.store.watched(item.drama.id)?.episode,
      selection: selection,
      inset: inset,
      touch: AppScope.formFactorOf(context) != FormFactor.window,
      onSelect: (selection) => setState(() => _selection = selection),
      onPlay: (index) => _play(item, index),
    );
  }
}

const _cardHeight = 64.0;
const _cardGap = 12.0;
const _rowExtent = _cardHeight + _cardGap;
const _gridTop = 12.0;

class _EpisodeList extends StatefulWidget {
  const _EpisodeList({
    required this.header,
    required this.episodes,
    required this.watched,
    required this.selection,
    required this.inset,
    required this.touch,
    required this.onSelect,
    required this.onPlay,
  });
  final List<Widget> header;
  final List<DownloadJob> episodes;
  final int? watched;
  final Set<String>? selection;
  final double inset;
  final bool touch;
  final ValueChanged<Set<String>> onSelect;
  final ValueChanged<int> onPlay;

  @override
  State<_EpisodeList> createState() => _EpisodeListState();
}

class _EpisodeListState extends State<_EpisodeList> {
  final _scroll = ScrollController();
  final _headerKey = GlobalKey();
  bool? _dragAdds;
  bool _marked = false;
  bool _swallowTap = false;
  int _dragAnchor = 0;
  Set<String> _dragBase = const {};
  Offset? _dragPoint;
  Timer? _autoScroll;
  double _width = 0;
  double _height = 0;
  int _columns = 1;

  List<DownloadJob> get _episodes => widget.episodes;

  @override
  void didUpdateWidget(_EpisodeList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selection == null) _dragEnd();
  }

  @override
  void dispose() {
    _autoScroll?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  double get _top => (_headerKey.currentContext?.size?.height ?? 0) + _gridTop;

  double get _cardWidth =>
      (_width - widget.inset * 2 - _cardGap * (_columns - 1)) / _columns;

  int? _hit(Offset point, {bool exact = false}) {
    if (_episodes.isEmpty || !_scroll.hasClients) return null;
    final pitch = _cardWidth + _cardGap;
    final x = point.dx - widget.inset;
    final y = point.dy + _scroll.offset - _top;
    if (exact &&
        (x < 0 ||
            y < 0 ||
            x >= pitch * _columns ||
            x % pitch > _cardWidth ||
            y % _rowExtent > _cardHeight)) {
      return null;
    }
    final rows = (_episodes.length / _columns).ceil();
    final column = (x / pitch).floor().clamp(0, _columns - 1);
    final row = (y / _rowExtent).floor().clamp(0, rows - 1);
    final index = row * _columns + column;
    if (index < _episodes.length) return index;
    return exact ? null : _episodes.length - 1;
  }

  void _mark(int index) {
    final adds = _dragAdds;
    if (adds == null) return;
    _marked = true;
    final range = {
      for (
        var item = min(index, _dragAnchor);
        item <= max(index, _dragAnchor);
        item++
      )
        _episodes[item].id,
    };
    widget.onSelect(
      adds ? _dragBase.union(range) : _dragBase.difference(range),
    );
  }

  void _toggle(int index) {
    if (_swallowTap) return;
    final selection = {...?widget.selection};
    final id = _episodes[index].id;
    if (!selection.remove(id)) selection.add(id);
    widget.onSelect(selection);
  }

  void _dragStart(Offset point) {
    final selection = widget.selection;
    final index = _hit(point, exact: true);
    if (selection == null || index == null) return;
    _dragAdds = !selection.contains(_episodes[index].id);
    _dragAnchor = index;
    _dragBase = Set.of(selection);
    _dragPoint = point;
    if (widget.touch) _mark(index);
  }

  void _longPressStart(Offset point) {
    final index = _hit(point, exact: true);
    if (index == null) return;
    unawaited(HapticFeedback.selectionClick());
    final selection = widget.selection ?? const <String>{};
    _dragAdds = !selection.contains(_episodes[index].id);
    _dragAnchor = index;
    _dragBase = Set.of(selection);
    _dragPoint = point;
    _mark(index);
  }

  void _dragMove(Offset point) {
    if (_dragAdds == null) return;
    _dragPoint = point;
    final index = _hit(point);
    if (index != null && (_marked || index != _dragAnchor)) _mark(index);
    if (_marked && _edgeSpeed(point.dy) != 0) {
      _autoScroll ??= Timer.periodic(
        const Duration(milliseconds: 16),
        (_) => _autoScrollTick(),
      );
    }
  }

  void _pointerUp() {
    _swallowTap = _marked;
    scheduleMicrotask(() => _swallowTap = false);
    _dragEnd();
  }

  void _dragEnd() {
    _dragAdds = null;
    _dragPoint = null;
    _marked = false;
    _autoScroll?.cancel();
    _autoScroll = null;
  }

  double _edgeSpeed(double y) {
    const zone = 64.0;
    final depth = y < zone
        ? y - zone
        : y > _height - zone
        ? y - (_height - zone)
        : 0.0;
    if (depth == 0) return 0;
    final t = (depth.abs() / zone).clamp(0.0, 2.0) / 2;
    return depth.sign * (120 + 1700 * t * t);
  }

  void _autoScrollTick() {
    final point = _dragPoint;
    final speed = point == null ? 0.0 : _edgeSpeed(point.dy);
    if (speed == 0 || !_scroll.hasClients) {
      _autoScroll?.cancel();
      _autoScroll = null;
      return;
    }
    final position = _scroll.position;
    final next = (position.pixels + speed * .016).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next == position.pixels) return;
    _scroll.jumpTo(next);
    final index = _hit(point!);
    if (index != null) _mark(index);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      _width = constraints.maxWidth;
      _height = constraints.maxHeight;
      final minWidth = AppScope.of(context).television
          ? 260
          : widget.inset == 16
          ? 160
          : 220;
      _columns =
          ((_width - widget.inset * 2 + _cardGap) / (minWidth + _cardGap))
              .floor()
              .clamp(1, 99);
      final selection = widget.selection;
      final selecting = selection != null;
      final list = CustomScrollView(
        controller: _scroll,
        slivers: [
          SliverToBoxAdapter(
            child: KeyedSubtree(
              key: _headerKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: widget.header,
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              widget.inset,
              _gridTop,
              widget.inset,
              32,
            ),
            sliver: ListMotion(
              ids: _episodes.map((job) => job.id),
              filter: _columns,
              builder: (changes) => SliverGrid.builder(
                findChildIndexCallback: changes.indexOf,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: _columns,
                  crossAxisSpacing: _cardGap,
                  mainAxisSpacing: _cardGap,
                  mainAxisExtent: _cardHeight,
                ),
                itemCount: _episodes.length,
                itemBuilder: (context, index) {
                  final job = _episodes[index];
                  return changes.item(
                    _EpisodeCard(
                      key: ValueKey(job.id),
                      autofocus: index == 0 && AppScope.of(context).television,
                      job: job,
                      watching:
                          !selecting && job.episode.number == widget.watched,
                      selected: selection?.contains(job.id),
                      onTap: selecting
                          ? () => _toggle(index)
                          : () => widget.onPlay(index),
                      onLongPress: widget.touch || selecting
                          ? null
                          : () => widget.onSelect({job.id}),
                    ),
                    position: (i) => Offset(
                      (i % _columns) * (_cardWidth + _cardGap),
                      (i ~/ _columns) * _rowExtent,
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      );
      if (widget.touch) {
        return GestureDetector(
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: selecting
              ? (details) => _dragStart(details.localPosition)
              : null,
          onHorizontalDragUpdate: selecting
              ? (details) => _dragMove(details.localPosition)
              : null,
          onHorizontalDragEnd: selecting ? (_) => _dragEnd() : null,
          onHorizontalDragCancel: selecting ? _dragEnd : null,
          onLongPressStart: (details) => _longPressStart(details.localPosition),
          onLongPressMoveUpdate: (details) => _dragMove(details.localPosition),
          onLongPressEnd: (_) => _dragEnd(),
          onLongPressCancel: _dragEnd,
          child: list,
        );
      }
      return Listener(
        onPointerDown: selecting
            ? (event) => _dragStart(event.localPosition)
            : null,
        onPointerMove: selecting
            ? (event) => _dragMove(event.localPosition)
            : null,
        onPointerUp: (_) => _pointerUp(),
        onPointerCancel: (_) => _dragEnd(),
        child: list,
      );
    },
  );
}

class _FillDialog extends StatelessWidget {
  const _FillDialog({required this.inspection});
  final Future<DownloadFill> inspection;

  Widget _button(
    BuildContext context,
    String label, {
    DownloadFill? result,
    bool primary = false,
  }) => FocusRing(
    child: primary
        ? FilledButton(
            onPressed: () => Navigator.pop(context, result),
            child: Text(label),
          )
        : TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, result),
            child: Text(label),
          ),
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<DownloadFill>(
    future: inspection,
    builder: (context, snapshot) {
      final plan = snapshot.data;
      final Widget content;
      final List<Widget> actions;
      if (snapshot.hasError) {
        content = Text('${snapshot.error}');
        actions = [_button(context, tr('关闭'))];
      } else if (plan == null) {
        content = Row(
          spacing: 16,
          children: [
            SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            Text(tr('正在读取最新分集…')),
          ],
        );
        actions = [_button(context, tr('取消'))];
      } else {
        final vip = plan.skippedVip > 0
            ? tr('\n另有 {0} 集 VIP，下载设置里没有包含 VIP 集，不会加入。', [plan.skippedVip])
            : '';
        content = Text(
          plan.missing == 0
              ? tr('本剧已全部下载，没有需要补齐的集。{0}', [vip])
              : tr('本剧还有 {0} 集没有下载，确认后加入下载。{1}', [plan.missing, vip]),
        );
        actions = plan.missing == 0
            ? [_button(context, tr('知道了'))]
            : [
                _button(context, tr('取消')),
                _button(
                  context,
                  tr('补齐 {0} 集', [plan.missing]),
                  result: plan,
                  primary: true,
                ),
              ];
      }
      final state = snapshot.hasError ? 2 : (plan == null ? 0 : 1);
      return AlertDialog(
        title: Text(tr('补齐缺集')),
        content: AnimatedSize(
          duration: Motion.of(context, Motion.medium),
          curve: Motion.standard,
          alignment: Alignment.topLeft,
          child: FadeSwitcher(
            duration: Motion.short,
            alignment: AlignmentDirectional.topStart,
            child: KeyedSubtree(key: ValueKey(state), child: content),
          ),
        ),
        actions: actions,
      );
    },
  );
}

class _EpisodeCard extends StatelessWidget {
  const _EpisodeCard({
    super.key,
    required this.job,
    required this.watching,
    required this.autofocus,
    required this.selected,
    required this.onTap,
    this.onLongPress,
  });
  final DownloadJob job;
  final bool watching;
  final bool autofocus;
  final bool? selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final episode = job.episode;
    final meta = [
      if (job.actualQuality > 0) '${job.actualQuality}P',
      formatBytes(job.bytes),
      if (job.danmakuCached)
        job.danmakuCount > 0 ? tr('弹幕 {0}', [job.danmakuCount]) : tr('无弹幕'),
    ].join(' · ');
    return Semantics(
      button: true,
      checked: selected,
      label: [
        tr('第 {0} 集', [episode.number]),
        if (episode.vip) 'VIP',
        if (watching) tr('看到这里'),
        meta,
      ].join(tr('，')),
      excludeSemantics: true,
      child: FocusRing(
        radius: 14,
        child: Material(
          color: colors.surfaceContainer,
          shape: smoothShape(
            AppRadius.item,
            side: selected == true
                ? BorderSide(color: colors.primary, width: 2)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            autofocus: autofocus,
            onTap: onTap,
            onLongPress: onLongPress,
            child: Padding(
              padding: EdgeInsets.fromLTRB(selected == null ? 16 : 8, 8, 12, 8),
              child: Row(
                spacing: 8,
                children: [
                  if (selected case final selected?)
                    ExcludeFocus(
                      excluding: AppScope.of(context).television,
                      child: Checkbox(
                        value: selected,
                        onChanged: (_) => onTap(),
                      ),
                    ),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Row(
                          spacing: 6,
                          children: [
                            Text(
                              tr('第 {0} 集', [episode.number]),
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (episode.vip) const VipBadge(),
                            if (watching)
                              Flexible(
                                child: Text(
                                  tr('看到这里'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: colors.primary,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        Text(
                          meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (selected == null)
                    Container(
                      width: 36,
                      height: 36,
                      decoration: ShapeDecoration(
                        color: colors.surfaceContainerHighest,
                        shape: AppScope.of(context).television
                            ? smoothShape(AppRadius.control)
                            : const CircleBorder(),
                      ),
                      child: Icon(
                        Icons.play_arrow_rounded,
                        size: 20,
                        color: colors.onSurface,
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

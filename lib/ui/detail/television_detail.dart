import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../content_translation.dart';
import '../../download_collections.dart';
import '../../drama_details.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../downloads/download_actions.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/translated_text.dart';
import 'poster_glow.dart';

const _background = Color(0xFF101015);
const _accent = Color(0xFF8C7BFF);
const _focusText = Color(0xFF121216);
const _scoreColor = Color(0xFFF5C451);
const _inset = 48.0;
const _columns = 10;
const _cellHeight = 48.0;
const _rowGap = 10.0;
const _columnGap = 8.0;
const _rowExtent = _cellHeight + _rowGap;
const _focusShadow = [
  BoxShadow(color: Color(0x80000000), blurRadius: 22, offset: Offset(0, 8)),
];
final _yearPattern = RegExp(r'^\d{4}');
final _arrows = {
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
};

TextStyle _text(
  double size,
  double line,
  Color color, [
  FontWeight weight = FontWeight.w400,
]) => TextStyle(
  fontSize: size,
  height: line / size,
  color: color,
  fontWeight: weight,
);

(List<double>, List<Color>) _eased(Color color, List<(double, double)> keys) {
  const steps = 8;
  final stops = <double>[];
  final colors = <Color>[];
  for (var i = 0; i + 1 < keys.length; i++) {
    final (from, fromAlpha) = keys[i];
    final (to, toAlpha) = keys[i + 1];
    for (var step = 0; step < steps; step++) {
      final t = step / steps;
      stops.add(from + (to - from) * t);
      colors.add(
        color.withValues(
          alpha: fromAlpha + (toAlpha - fromAlpha) * t * t * (3 - 2 * t),
        ),
      );
    }
  }
  final (last, lastAlpha) = keys.last;
  stops.add(last);
  colors.add(color.withValues(alpha: lastAlpha));
  return (stops, colors);
}

enum _Row { actions, seasons, ranges, grid }

class _DownloadSelection {
  final selected = <int>{};
  final selectable = <int>{};
  Set<int> downloaded = const {};
  Set<int> queued = const {};
  bool loading = true;
  bool submitting = false;

  bool available(int number) =>
      !downloaded.contains(number) && !queued.contains(number);
}

class TelevisionDetail extends StatefulWidget {
  const TelevisionDetail({
    super.key,
    required this.details,
    required this.store,
    required this.status,
    required this.onResume,
    required this.onEpisode,
    required this.onSeason,
    required this.onDescription,
    this.onOtherFollows,
    this.downloadDetail,
  });
  final DramaDetails details;
  final LocalStore store;
  final Widget status;
  final VoidCallback? onResume;
  final ValueChanged<int> onEpisode;
  final ValueChanged<DramaSeason> onSeason;
  final VoidCallback onDescription;
  final VoidCallback? onOtherFollows;
  final DramaDetail? downloadDetail;

  @override
  State<TelevisionDetail> createState() => TelevisionDetailState();
}

class TelevisionDetailState extends State<TelevisionDetail> {
  final _focus = FocusNode();
  final _statusFocus = FocusNode(canRequestFocus: false, skipTraversal: true);
  final _actionKeys = <GlobalKey>[];
  final _seasonStripKey = GlobalKey();
  final _seasonKeys = <GlobalKey>[];
  final _rangeKeys = <GlobalKey>[];
  _Row _row = _Row.actions;
  int _action = 0;
  _DownloadSelection? _selection;
  int? _season;
  int _range = 0;
  Offset _rangeEntry = Offset.zero;
  int _top = 0;
  int? _cell;
  Object? _located;
  Timer? _repeat;
  LogicalKeyboardKey? _held;

  DramaDetails get _details => widget.details;
  List<Episode> get _episodes => _details.episodes;
  bool get _seasoned => _details.seasons.length > 1;
  bool get _ranged => _episodes.length > 40;

  int get _rangeSize {
    final count = _episodes.length;
    if (count <= 40) return math.max(count, 1);
    if (count <= 200) return 20;
    return math.max(100, (count / 1000).ceil() * 100);
  }

  int get _rangeCount => (_episodes.length / _rangeSize).ceil();
  int get _start => _range * _rangeSize;
  int get _end => math.min(_start + _rangeSize, _episodes.length);
  int get _rows => ((_end - _start) / _columns).ceil();
  int get _maxTop => math.max(0, _rows - 2);
  int get _actionCount => _selection != null
      ? 3
      : 2 +
            (widget.onOtherFollows == null ? 0 : 1) +
            (_details.drama.description.isEmpty ? 0 : 1) +
            (widget.downloadDetail == null ? 0 : 1);

  int get _selectedSeason => _details.seasons.indexWhere(
    (season) => season.drama.id == _details.drama.id,
  );
  int get _seasonIndex => _season ?? math.max(0, _selectedSeason);

  List<_Row> get _available => [
    _Row.actions,
    if (_seasoned && _selection == null) _Row.seasons,
    if (_ranged) _Row.ranges,
    if (_episodes.isNotEmpty) _Row.grid,
  ];

  @override
  void dispose() {
    _stopRepeat();
    _focus.dispose();
    _statusFocus.dispose();
    super.dispose();
  }

  void focusPlay() => _move(() {
    _row = _Row.actions;
    _action = 0;
  });

  void focusEpisode(int index) {
    _locate();
    if (index < 0 || index >= _episodes.length) return;
    _move(() {
      _row = _Row.grid;
      _show(index);
      _cell = index;
    });
  }

  void _locate() {
    final key = (_details.drama.id, _episodes.length);
    if (key == _located) return;
    _located = key;
    _selection = null;
    _cell = null;
    _season = null;
    _show(_details.currentIndex ?? 0);
    _rangeEntry = Offset.zero;
  }

  void _setRange(int range, {bool down = false}) {
    if (range == _range) return;
    _rangeEntry = down
        ? const Offset(0, 10)
        : Offset(range > _range ? 16 : -16, 0);
    _range = range;
  }

  void _show(int index) {
    _setRange(index ~/ _rangeSize);
    _keep(index);
  }

  void _keep(int index) {
    final row = (index - _start) ~/ _columns;
    _top =
        (row < _top
                ? row
                : row > _top + 1
                ? row - 1
                : _top)
            .clamp(0, _maxTop);
  }

  bool _visible(int index) {
    if (index < _start || index >= _end) return false;
    final row = (index - _start) ~/ _columns;
    return row == _top || row == _top + 1;
  }

  void _move(VoidCallback change) {
    setState(change);
    _focus.requestFocus();
    _reveal();
  }

  void _stopRepeat() {
    _repeat?.cancel();
    _repeat = null;
    _held = null;
  }

  KeyEventResult _onKey(KeyEvent event) {
    final key = event.logicalKey;
    if (!_arrows.contains(key) || !_focus.hasPrimaryFocus) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      if (key == _held) _stopRepeat();
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent) {
      return key == _held ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    _stopRepeat();
    if (!_step(key)) return KeyEventResult.ignored;
    _held = key;
    _repeat = Timer(
      const Duration(milliseconds: 400),
      () => _accelerate(key, 0),
    );
    return KeyEventResult.handled;
  }

  void _accelerate(LogicalKeyboardKey key, int count) {
    if (!mounted || !_focus.hasPrimaryFocus || !_step(key)) {
      _stopRepeat();
      return;
    }
    _repeat = Timer(
      Duration(milliseconds: math.max(50, 150 - count * 10)),
      () => _accelerate(key, count + 1),
    );
  }

  bool _step(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      final down = key == LogicalKeyboardKey.arrowDown;
      if (_row != _Row.grid || !_gridStep(down ? _columns : -_columns)) {
        final rows = _available;
        final next = rows.indexOf(_row) + (down ? 1 : -1);
        if (next >= rows.length) {
          if (_episodes.isEmpty) {
            _statusFocus.descendants
                .where((node) => node.canRequestFocus && !node.skipTraversal)
                .firstOrNull
                ?.requestFocus();
          }
          return true;
        }
        if (next < 0) return true;
        _enter(rows[next]);
      }
    } else {
      _sideStep(key == LogicalKeyboardKey.arrowRight ? 1 : -1);
    }
    _move(() {});
    return true;
  }

  bool _gridStep(int delta) {
    final cell = _cell!;
    final row = (cell - _start) ~/ _columns;
    if (delta < 0) {
      if (row == 0) return false;
      _cell = cell + delta;
    } else if (row + 1 < _rows) {
      _cell = math.min(cell + delta, _end - 1);
    } else if (_range + 1 < _rangeCount) {
      final column = (cell - _start) % _columns;
      _setRange(_range + 1, down: true);
      _top = 0;
      _cell = math.min(_start + column, _end - 1);
    }
    _keep(_cell!);
    return true;
  }

  void _sideStep(int delta) {
    switch (_row) {
      case _Row.actions:
        _action = (_action + delta).clamp(0, _actionCount - 1);
      case _Row.seasons:
        _season = (_seasonIndex + delta).clamp(0, _details.seasons.length - 1);
      case _Row.ranges:
        final range = (_range + delta).clamp(0, _rangeCount - 1);
        if (range != _range) {
          _setRange(range);
          _top = 0;
        }
      case _Row.grid:
        final cell = (_cell! + delta).clamp(0, _episodes.length - 1);
        final range = cell ~/ _rangeSize;
        if (range != _range) {
          _setRange(range);
          _top = delta > 0 ? 0 : _maxTop;
        }
        _cell = cell;
        _keep(cell);
    }
  }

  void _enter(_Row row) {
    _row = row;
    if (row != _Row.grid) return;
    final current = _details.currentIndex;
    _cell = [_cell, current].firstWhere(
      (cell) => cell != null && _visible(cell),
      orElse: () => _start + _top * _columns,
    );
  }

  void _activate() {
    switch (_row) {
      case _Row.actions:
        _actionItems[_action].$5?.call();
      case _Row.seasons:
        widget.onSeason(_details.seasons[_seasonIndex]);
      case _Row.ranges:
        _move(() => _enter(_Row.grid));
      case _Row.grid:
        final selection = _selection;
        if (selection == null) {
          widget.onEpisode(_cell!);
          return;
        }
        final index = _cell!;
        if (selection.loading ||
            selection.submitting ||
            !selection.available(_episodes[index].number)) {
          return;
        }
        setState(() {
          if (!selection.selected.remove(index)) selection.selected.add(index);
          _action = selection.selected.isEmpty ? 1 : 2;
        });
    }
  }

  void _tap(_Row row, int index) {
    _move(() {
      _row = row;
      switch (row) {
        case _Row.actions:
          _action = index;
        case _Row.seasons:
          _season = index;
        case _Row.ranges:
          _setRange(index);
          _top = 0;
        case _Row.grid:
          _cell = index;
      }
    });
    _activate();
  }

  Future<void> _startDownload() async {
    final selection = _DownloadSelection();
    _move(() {
      _selection = selection;
      _action = 0;
    });
    try {
      final jobs = await AppScope.of(context).repository.downloads();
      if (!mounted || selection != _selection) return;
      final marks = downloadMarks(jobs, _details.drama.id);
      _move(() {
        selection.downloaded = marks.downloaded;
        selection.queued = marks.downloading;
        final includeVip = widget.store.downloadPreferences.includeVip;
        for (final (index, episode) in _episodes.indexed) {
          if (selection.available(episode.number) &&
              (includeVip || !episode.vip)) {
            selection.selectable.add(index);
          }
        }
        selection.loading = false;
        _action = 1;
        _enter(_Row.grid);
      });
    } catch (error) {
      if (!mounted || selection != _selection) return;
      _endDownload();
      showMessage(context, error.toString());
    }
  }

  void _endDownload() => _move(() {
    _selection = null;
    _row = _Row.actions;
    _action = _actionCount - 1;
  });

  Future<void> _submitDownload(_DownloadSelection selection) async {
    final detail = widget.downloadDetail;
    if (detail == null || selection.selected.isEmpty || selection.submitting) {
      return;
    }
    setState(() => selection.submitting = true);
    final added = await downloadEpisodes(context, widget.store, detail, [
      for (final index in selection.selected.toList()..sort())
        detail.episodes[index],
    ]);
    if (!mounted || selection != _selection) return;
    if (added) {
      _endDownload();
    } else {
      setState(() => selection.submitting = false);
    }
  }

  void _toggleFollow() => unawaited(
    widget.store.toggleFavorite(_details.drama).catchError((Object failure) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$failure')));
      }
    }),
  );

  void _reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    for (final key in [
      if (_row == _Row.actions) _key(_actionKeys, _action),
      if (_seasoned && _selection == null) _key(_seasonKeys, _seasonIndex),
      if (_ranged) _key(_rangeKeys, _range),
    ]) {
      final target = key.currentContext;
      final box = target?.findRenderObject();
      if (target == null || box == null) continue;
      unawaited(
        Scrollable.maybeOf(
          target,
          axis: Axis.horizontal,
        )?.position.ensureVisible(
          box,
          alignment: .5,
          duration: Motion.of(context, Motion.short),
        ),
      );
    }
  });

  GlobalKey _key(List<GlobalKey> keys, int index) {
    while (keys.length <= index) {
      keys.add(GlobalKey());
    }
    return keys[index];
  }

  bool _focused(_Row row) => _focus.hasPrimaryFocus && _row == row;

  @override
  Widget build(BuildContext context) {
    _locate();
    if (widget.downloadDetail == null) _selection = null;
    if (!_available.contains(_row) || (_row == _Row.grid && _cell == null)) {
      _row = _Row.actions;
    }
    _action = _action.clamp(0, _actionCount - 1);
    return PopScope(
      canPop:
          _selection == null &&
          (widget.onResume == null || (_row == _Row.actions && _action == 0)),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _selection?.submitting == true) return;
        if (_selection != null) {
          _endDownload();
        } else {
          focusPlay();
        }
      },
      child: Actions(
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _activate();
              return null;
            },
          ),
        },
        child: Focus(
          focusNode: _focus,
          onFocusChange: (focused) {
            if (!focused) _stopRepeat();
            setState(() {});
          },
          onKeyEvent: (_, event) => _onKey(event),
          child: ColoredBox(
            color: _background,
            child: Stack(
              children: [
                ..._backdrop(),
                Positioned.fill(
                  child: SingleChildScrollView(
                    physics: const NeverScrollableScrollPhysics(),
                    padding: const EdgeInsets.only(top: 36),
                    child: _content(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _backdrop() {
    final (sideStops, sideColors) = _eased(_background, const [
      (0, 1),
      (.3, 1),
      (.62, .72),
      (1, .5),
    ]);
    final (bottomStops, bottomColors) = _eased(_background, const [
      (0, 1),
      (.55, 1),
      (1, 0),
    ]);
    return [
      Positioned(
        right: -40,
        top: -40,
        width: 640,
        height: 460,
        child: PosterGlow(drama: _details.drama, background: _background),
      ),
      Positioned.fill(
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(stops: sideStops, colors: sideColors),
            ),
          ),
        ),
      ),
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        height: 300,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                stops: bottomStops,
                colors: bottomColors,
              ),
            ),
          ),
        ),
      ),
    ];
  }

  Widget _content() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: _inset),
        child: ValueListenableBuilder(
          valueListenable: contentTranslation.active,
          builder: (_, translating, _) =>
              SizedBox(height: translating ? 264 : 225, child: _header()),
        ),
      ),
      if (_selection != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(_inset, 26, _inset, 0),
          child: SizedBox(height: 36, child: _downloadLegend()),
        )
      else if (_seasoned)
        Padding(padding: const EdgeInsets.only(top: 26), child: _seasonTabs()),
      if (_episodes.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(_inset, 24, _inset, 0),
          child: SizedBox(
            height: 220,
            child: Theme(
              data: Theme.of(context).copyWith(
                colorScheme: ColorScheme.fromSeed(
                  seedColor: Theme.of(context).colorScheme.primary,
                  brightness: Brightness.dark,
                ),
              ),
              child: Focus(
                focusNode: _statusFocus,
                onKeyEvent: (_, event) {
                  if (event is! KeyDownEvent ||
                      event.logicalKey != LogicalKeyboardKey.arrowUp) {
                    return KeyEventResult.ignored;
                  }
                  _move(() => _row = _available.last);
                  return KeyEventResult.handled;
                },
                child: widget.status,
              ),
            ),
          ),
        )
      else ...[
        if (_ranged)
          Padding(padding: const EdgeInsets.only(top: 12), child: _rangeTabs()),
        Padding(
          padding: const EdgeInsets.fromLTRB(_inset, 12, _inset, 0),
          child: _grid(),
        ),
      ],
    ],
  );

  Widget _header() {
    final drama = _details.drama;
    final count = _episodes.isNotEmpty ? _episodes.length : drama.episodes;
    final year = _yearPattern.stringMatch(drama.onlineDate);
    final status = [
      if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
        drama.releaseLabel,
      if (count > 0) tr('共 {0} 集', [count]),
    ].join(' · ');
    final meta = [
      if (drama.score.isNotEmpty)
        TextSpan(
          text: tr('{0} 分', [drama.score]),
          style: const TextStyle(
            color: _scoreColor,
            fontWeight: FontWeight.w700,
          ),
        ),
      if (year != null) TextSpan(text: year),
      if (status.isNotEmpty) TextSpan(text: status),
      TextSpan(text: SourceSite.byId(drama.source).name),
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 24,
      children: [
        Align(
          alignment: Alignment.topLeft,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              shape: smoothShape(10),
              shadows: const [
                BoxShadow(
                  color: Color(0x73000000),
                  blurRadius: 30,
                  offset: Offset(0, 10),
                ),
              ],
            ),
            child: SizedBox(
              width: 150,
              height: 225,
              child: DramaCover(drama: drama, radius: 10, details: false),
            ),
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                drama.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _text(
                  32,
                  40,
                  Colors.white,
                  FontWeight.w700,
                ).copyWith(letterSpacing: 1),
              ),
              TranslatedText(
                drama.title,
                maxLines: 1,
                style: _text(16, 24, const Color(0xFFC9C9D3)),
              ),
              const SizedBox(height: 6),
              Text.rich(
                TextSpan(
                  children: [
                    for (final (index, span) in meta.indexed) ...[
                      if (index > 0)
                        const WidgetSpan(child: SizedBox(width: 10)),
                      span,
                    ],
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _text(14, 20, const Color(0xFFA9A9B6)),
              ),
              if (drama.tags.isNotEmpty) ...[
                const SizedBox(height: 10),
                SizedBox(
                  height: 24,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    clipBehavior: Clip.hardEdge,
                    children: [
                      for (final tag in drama.tags.take(12))
                        DecoratedBox(
                          decoration: ShapeDecoration(
                            color: Colors.white.withValues(alpha: .08),
                            shape: smoothShape(4),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 2,
                            ),
                            child: TranslatedText(
                              tag,
                              builder: (translation) => Text(
                                '$tag · $translation',
                                style: _text(12, 20, const Color(0xFFC9C9D3)),
                              ),
                              placeholder: Text(
                                tag,
                                style: _text(12, 20, const Color(0xFFC9C9D3)),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (drama.description.isNotEmpty) ...[
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 600),
                  child: TranslatedText(
                    drama.description,
                    builder: (translation) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          drama.description,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _text(14, 22, const Color(0xFFB9B9C4)),
                        ),
                        Text(
                          translation,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: _text(14, 22, const Color(0xFFB9B9C4)),
                        ),
                      ],
                    ),
                    placeholder: Text(
                      drama.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: _text(14, 22, const Color(0xFFB9B9C4)),
                    ),
                  ),
                ),
              ],
              const Spacer(),
              _actions(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _downloadLegend() {
    const color = Color(0xFFC9C9D3);
    final style = _text(14, 20, color);
    return Row(
      spacing: 8,
      children: [
        if (_seasoned && _selectedSeason >= 0)
          Flexible(
            child: Text(
              _details.seasons[_selectedSeason].label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
        Text(tr('下载选集'), style: _text(16, 20, Colors.white, FontWeight.w700)),
        const SizedBox(width: 8),
        const Icon(Icons.download_done_rounded, size: 18, color: color),
        Text(tr('已下载'), style: style),
        const Icon(Icons.arrow_downward_rounded, size: 18, color: color),
        Text(tr('已在队列'), style: style),
        if (_episodes.any((episode) => episode.vip))
          Expanded(
            child: Text(
              tr('VIP 集可能只包含试看内容'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style.copyWith(color: _scoreColor),
            ),
          ),
      ],
    );
  }

  List<(IconData, String, FontWeight, double, VoidCallback?)> get _actionItems {
    if (_selection case final selection?) {
      final selected = selection.selected;
      final selectable = selection.selectable;
      final all = selectable.isNotEmpty && selectable.every(selected.contains);
      final busy = selection.loading || selection.submitting;
      return [
        (
          Icons.close_rounded,
          tr('取消'),
          FontWeight.w500,
          20.0,
          selection.submitting ? null : _endDownload,
        ),
        (
          Icons.select_all_rounded,
          all ? tr('取消全选') : tr('全选'),
          FontWeight.w500,
          20.0,
          busy || selectable.isEmpty
              ? null
              : () => setState(() {
                  if (all) {
                    selected.clear();
                  } else {
                    selected.addAll(selectable);
                  }
                }),
        ),
        (
          Icons.download_rounded,
          busy
              ? tr('正在处理')
              : selected.isEmpty
              ? tr('下载')
              : tr('下载 {0} 集', [selected.length]),
          FontWeight.w700,
          22.0,
          busy || selected.isEmpty ? null : () => _submitDownload(selection),
        ),
      ];
    }
    final watch = _details.watch;
    final episode = _episodes.isEmpty
        ? null
        : _episodes[_details.resumeIndex].number;
    final play = episode == null
        ? tr('播放')
        : watch != null
        ? tr('继续播放 第 {0} 集', [episode])
        : tr('播放 第 {0} 集', [episode]);
    final followed = widget.store.isFavorite(_details.drama.id);
    return [
      (
        Icons.play_arrow_outlined,
        play,
        FontWeight.w700,
        22.0,
        () => widget.onResume?.call(),
      ),
      (
        followed ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
        followed ? tr('已追剧') : tr('追剧'),
        FontWeight.w500,
        20.0,
        _toggleFollow,
      ),
      if (widget.onOtherFollows case final onOtherFollows?)
        (
          Icons.group_add_outlined,
          tr('为其他用户追剧'),
          FontWeight.w500,
          20.0,
          onOtherFollows,
        ),
      if (_details.drama.description.isNotEmpty)
        (
          Icons.notes_rounded,
          tr('简介'),
          FontWeight.w500,
          20.0,
          widget.onDescription,
        ),
      if (widget.downloadDetail != null)
        (
          Icons.download_rounded,
          tr('下载'),
          FontWeight.w500,
          20.0,
          _startDownload,
        ),
    ];
  }

  Widget _actions() {
    final buttons = _actionItems;
    return _tabStrip(
      height: 40,
      lead: 0,
      trail: 0,
      horizontalBleed: 12,
      spacing: 12,
      children: [
        for (final (index, (icon, label, weight, padding, action))
            in buttons.indexed)
          Builder(
            key: _key(_actionKeys, index),
            builder: (context) {
              final focused = _focused(_Row.actions) && _action == index;
              final color = action == null
                  ? (focused ? Colors.black45 : Colors.white38)
                  : focused
                  ? _focusText
                  : const Color(0xFFF2F2F5);
              return _Surface(
                focused: focused,
                scale: 1.06,
                color: Colors.white.withValues(alpha: .12),
                radius: _selection == null ? 20 : AppRadius.control,
                height: 40,
                padding: padding,
                onTap: action == null ? null : () => _tap(_Row.actions, index),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    Icon(icon, size: 16, color: color),
                    Text(label, style: _text(15, 20, color, weight)),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _tabStrip({
    required double height,
    required double lead,
    required double spacing,
    required List<Widget> children,
    double trail = _inset,
    double horizontalBleed = 0,
    int? selectedSeason,
  }) {
    final row = Row(spacing: spacing, children: children);
    return ClipRect(
      clipper: _BleedClip(horizontalBleed),
      child: SizedBox(
        height: height,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          padding: EdgeInsets.only(left: lead, right: trail),
          child: selectedSeason == null || selectedSeason < 0
              ? row
              : TweenAnimationBuilder<double>(
                  tween: Tween(end: selectedSeason.toDouble()),
                  duration: Motion.of(context, Motion.short),
                  curve: Motion.standard,
                  child: row,
                  builder: (context, position, child) => CustomPaint(
                    key: _seasonStripKey,
                    foregroundPainter: _SeasonIndicator(
                      _seasonStripKey,
                      _seasonKeys,
                      position,
                      children.length,
                    ),
                    child: child,
                  ),
                ),
        ),
      ),
    );
  }

  Widget _seasonTabs() {
    final focusedRow = _focused(_Row.seasons);
    final selectedIndex = _selectedSeason;
    final focusedIndex = _seasonIndex;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) => const LinearGradient(
        stops: [0, .86, 1],
        colors: [Colors.white, Colors.white, Colors.transparent],
      ).createShader(bounds),
      child: _tabStrip(
        height: 36,
        lead: _inset - 12,
        spacing: 6,
        selectedSeason: selectedIndex,
        children: [
          for (final (index, season) in _details.seasons.indexed)
            Builder(
              key: _key(_seasonKeys, index),
              builder: (context) {
                final focused = focusedRow && focusedIndex == index;
                final selected = index == selectedIndex;
                return _Surface(
                  focused: focused,
                  scale: 1.06,
                  color: Colors.transparent,
                  radius: 17,
                  height: 34,
                  padding: 14,
                  onTap: () => _tap(_Row.seasons, index),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 3,
                    children: [
                      Text(
                        season.label,
                        style: _text(
                          16,
                          20,
                          focused
                              ? _focusText
                              : selected
                              ? Colors.white
                              : Colors.white.withValues(alpha: .6),
                          selected ? FontWeight.w700 : FontWeight.w400,
                        ),
                      ),
                      const SizedBox(width: 16, height: 3),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _rangeTabs() {
    final focusedRow = _focused(_Row.ranges);
    final wide = _episodes.length > 200;
    final first = _start + _top * _columns;
    final last = math.min(_start + (_top + 2) * _columns, _end) - 1;
    final hint = _text(12, 16, const Color(0xFF9A9AAA));
    Widget arrow(String glyph, bool active) => Opacity(
      opacity: active ? 1 : .25,
      child: Text(glyph, style: hint.copyWith(fontSize: 10)),
    );
    return Row(
      children: [
        Expanded(
          child: _tabStrip(
            height: 28,
            lead: _inset - 10,
            spacing: 4,
            trail: 12,
            children: [
              for (var range = 0; range < _rangeCount; range++)
                Builder(
                  key: _key(_rangeKeys, range),
                  builder: (context) {
                    final focused = focusedRow && _range == range;
                    final selected = _range == range;
                    final start = range * _rangeSize;
                    final end =
                        math.min(start + _rangeSize, _episodes.length) - 1;
                    return _Surface(
                      focused: focused,
                      scale: 1.06,
                      color: selected
                          ? Colors.white.withValues(alpha: .14)
                          : Colors.transparent,
                      radius: _selection == null ? 14 : 8,
                      height: 28,
                      padding: wide ? 9 : 12,
                      onTap: () => _tap(_Row.ranges, range),
                      child: Text(
                        '${_episodes[start].number}-${_episodes[end].number}',
                        style: _text(
                          13,
                          16,
                          focused
                              ? _focusText
                              : selected
                              ? Colors.white
                              : Colors.white.withValues(alpha: .6),
                          selected ? FontWeight.w700 : FontWeight.w400,
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(right: _inset),
          child: Row(
            spacing: 4,
            children: [
              arrow('▲', _top > 0),
              Text(
                '${_episodes[first].number}-${_episodes[last].number}',
                style: hint,
              ),
              arrow('▼', _top < _maxTop),
            ],
          ),
        ),
      ],
    );
  }

  double _rowOpacity(double position) {
    if (position < 0) return (1 + position).clamp(0, 1);
    if (position <= 1) return 1;
    if (position <= 2) return 1 - .7 * (position - 1);
    return (.3 * (3 - position)).clamp(0, 1);
  }

  Widget _grid() {
    final entry = _rangeEntry;
    final duration = Motion.of(context, Motion.short);
    return TweenAnimationBuilder<double>(
      key: ValueKey((_details.drama.id, _range)),
      tween: Tween(begin: entry == Offset.zero ? 1.0 : 0.0, end: 1.0),
      duration: duration,
      curve: Motion.enter,
      builder: (context, progress, child) {
        final t = duration == Duration.zero ? 1.0 : progress;
        return Transform.translate(
          offset: entry * (1 - t),
          child: Opacity(opacity: .5 + .5 * t, child: child),
        );
      },
      child: _gridRows(),
    );
  }

  Widget _gridRows() {
    final current = _details.currentIndex;
    final focusedRow = _focused(_Row.grid);
    return SizedBox(
      height: _cellHeight * 3 + _rowGap * 2,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: _top.toDouble()),
        duration: Motion.of(context, Motion.short),
        curve: Curves.easeOut,
        builder: (context, offset, _) => Stack(
          clipBehavior: Clip.none,
          children: [
            for (
              var row = math.max(0, offset.floor() - 1);
              row < math.min(_rows, offset.ceil() + 4);
              row++
            )
              Positioned(
                left: 0,
                right: 0,
                top: (row - offset) * _rowExtent,
                height: _cellHeight,
                child: Opacity(
                  opacity: _rowOpacity(row - offset),
                  child: Row(
                    spacing: _columnGap,
                    children: [
                      for (var column = 0; column < _columns; column++)
                        Expanded(
                          child: switch (_start + row * _columns + column) {
                            final index when index < _end => _EpisodeTile(
                              episode: _episodes[index],
                              focused: focusedRow && _cell == index,
                              current: _selection == null && index == current,
                              watched:
                                  _selection == null &&
                                  current != null &&
                                  index < current,
                              selection: _selection,
                              selected:
                                  _selection?.selected.contains(index) ?? false,
                              onTap: () => _tap(_Row.grid, index),
                            ),
                            _ => const SizedBox.shrink(),
                          },
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SeasonIndicator extends CustomPainter {
  const _SeasonIndicator(this.strip, this.tabs, this.position, this.count);

  final GlobalKey strip;
  final List<GlobalKey> tabs;
  final double position;
  final int count;

  @override
  void paint(Canvas canvas, Size size) {
    final parent = strip.currentContext?.findRenderObject();
    if (parent is! RenderBox) return;
    Offset? center(int index) {
      final tab = tabs[index].currentContext?.findRenderObject();
      if (tab is! RenderBox || !tab.hasSize) return null;
      return tab.localToGlobal(tab.size.center(Offset.zero), ancestor: parent);
    }

    final value = position.clamp(0.0, count - 1.0);
    final from = center(value.floor());
    if (from == null) return;
    final to = center(value.ceil()) ?? from;
    final point = Offset.lerp(from, to, value - value.floor())!;
    final rect = Rect.fromCenter(
      center: point.translate(0, 11.5),
      width: 16,
      height: 3,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(2)),
      Paint()..color = _accent,
    );
  }

  @override
  bool shouldRepaint(_SeasonIndicator oldDelegate) =>
      position != oldDelegate.position || count != oldDelegate.count;
}

class _BleedClip extends CustomClipper<Rect> {
  const _BleedClip(this.horizontal);
  final double horizontal;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(
    -horizontal,
    -40,
    size.width + horizontal,
    size.height + 40,
  );

  @override
  bool shouldReclip(_BleedClip oldClipper) =>
      horizontal != oldClipper.horizontal;
}

class _Surface extends StatelessWidget {
  const _Surface({
    required this.focused,
    required this.scale,
    required this.color,
    required this.radius,
    required this.height,
    required this.onTap,
    required this.child,
    this.padding = 0,
  });
  final bool focused;
  final double scale;
  final Color color;
  final double radius;
  final double height;
  final double padding;
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: AnimatedScale(
      scale: focused ? scale : 1,
      duration: Motion.of(context, Motion.short),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: focused ? Colors.white : color,
          shape: radius == height / 2
              ? const StadiumBorder()
              : smoothShape(radius),
          shadows: focused ? _focusShadow : null,
        ),
        child: SizedBox(
          height: height,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: padding),
            child: Center(widthFactor: 1, child: child),
          ),
        ),
      ),
    ),
  );
}

class _EpisodeTile extends StatelessWidget {
  const _EpisodeTile({
    required this.episode,
    required this.focused,
    required this.current,
    required this.watched,
    required this.selection,
    required this.selected,
    required this.onTap,
  });
  final Episode episode;
  final bool focused;
  final bool current;
  final bool watched;
  final _DownloadSelection? selection;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final downloaded = selection?.downloaded.contains(episode.number) ?? false;
    final queued = selection?.queued.contains(episode.number) ?? false;
    final blocked = downloaded || queued;
    return _Surface(
      focused: focused,
      scale: 1.1,
      color: selected
          ? _accent.withValues(alpha: .42)
          : Colors.white.withValues(alpha: .07),
      radius: selection == null ? 8 : AppRadius.item,
      height: _cellHeight,
      onTap: blocked ? null : onTap,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: Text(
              '${episode.number}',
              style: _text(
                17,
                22,
                focused
                    ? _focusText
                    : current
                    ? Colors.white
                    : watched || blocked
                    ? const Color(0xFF85859A)
                    : const Color(0xFFD2D2DC),
                current ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
          if (selection != null)
            Positioned(
              top: 6,
              right: 7,
              child: blocked
                  ? Icon(
                      downloaded
                          ? Icons.download_done_rounded
                          : Icons.arrow_downward_rounded,
                      size: 15,
                      color: focused ? _focusText : Colors.white54,
                    )
                  : Container(
                      width: 13,
                      height: 13,
                      decoration: ShapeDecoration(
                        color: selected
                            ? (focused ? _focusText : Colors.white)
                            : null,
                        shape: smoothShape(
                          4,
                          side: selected
                              ? BorderSide.none
                              : BorderSide(
                                  color: focused ? _focusText : Colors.white54,
                                  width: 1.5,
                                ),
                        ),
                      ),
                      child: selected
                          ? Icon(
                              Icons.check_rounded,
                              size: 12,
                              color: focused ? Colors.white : _focusText,
                            )
                          : null,
                    ),
            ),
          if (current)
            const Positioned(
              top: 6,
              right: 6,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: _accent,
                  shape: BoxShape.circle,
                ),
                child: SizedBox.square(dimension: 6),
              ),
            ),
          if (episode.vip)
            Positioned(
              top: 4,
              left: 6,
              child: Text(
                'VIP',
                style: _text(9, 12, _scoreColor, FontWeight.w800),
              ),
            ),
        ],
      ),
    );
  }
}

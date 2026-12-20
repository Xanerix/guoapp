import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../drama_details.dart';
import '../../local_profiles.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/group_card.dart';
import '../widgets/status_view.dart';
import '../widgets/translated_text.dart';

const _tabularFigures = [FontFeature.tabularFigures()];
const _numberedWindowSize = 50;
const _namedWindowSize = 20;
const _timelineThreshold = 200;
const _episodeGridGap = 8.0;

int _episodeColumns(double width, {required bool named}) {
  final target = named ? 260.0 : 76.0;
  final minColumns = named ? 1 : 4;
  return math.max(
    minColumns,
    ((width + _episodeGridGap) / (target + _episodeGridGap)).floor(),
  );
}

bool _tintedLightSurface(ColorScheme colors) =>
    colors.brightness != Brightness.dark && colors.surface != Colors.white;

Color _controlSurface(ColorScheme colors, {bool hovered = false}) {
  if (colors.brightness == Brightness.dark) {
    return colors.onSurface.withValues(alpha: hovered ? .13 : .075);
  }
  if (_tintedLightSurface(colors)) {
    return hovered
        ? Color.alphaBlend(
            colors.onSurface.withValues(alpha: .045),
            Colors.white,
          )
        : Colors.white;
  }
  return colors.onSurface.withValues(alpha: hovered ? .09 : .05);
}

Color _menuSurface(ColorScheme colors) {
  if (colors.brightness != Brightness.dark) return colors.surfaceContainerHigh;
  if (colors.surface == Colors.black) return const Color(0xFF16161A);
  return const Color(0xFF1E1F23);
}

Color _hairlineColor(ColorScheme colors) =>
    (colors.brightness == Brightness.dark ? Colors.white : Colors.black)
        .withValues(alpha: colors.brightness == Brightness.dark ? .09 : .08);

Color _strongHairlineColor(ColorScheme colors) =>
    (colors.brightness == Brightness.dark ? Colors.white : Colors.black)
        .withValues(alpha: colors.brightness == Brightness.dark ? .16 : .15);

Color _accentForeground(ColorScheme colors) =>
    colors.brightness == Brightness.dark
    ? Color.lerp(colors.primary, Colors.white, .22)!
    : colors.primary;

double _measureTextWidth(BuildContext context, String text, TextStyle style) {
  final resolved = DefaultTextStyle.of(context).style.merge(style);
  final painter = TextPainter(
    text: TextSpan(text: text, style: resolved),
    maxLines: 1,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

String _playLabel(DramaDetails details) =>
    details.watch != null && details.episodes.isNotEmpty
    ? tr('继续播放 · 第 {0} 集', [details.episodes[details.resumeIndex].number])
    : tr('立即播放');

String _episodeSummary(Drama drama, int count) =>
    const {'finished', 'completed'}.contains(drama.releaseStatus)
    ? tr('全 {0} 集', [count])
    : tr('更新至 {0} 集', [count]);

Future<bool?> showDesktopVipConfirmDialog(BuildContext context) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  return showDesktopDialog<bool>(
    context,
    builder: (context) => AlertDialog(
      constraints: const BoxConstraints.tightFor(width: 384),
      shape: smoothShape(18, side: BorderSide(color: colors.outlineVariant)),
      scrollable: true,
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
      titleTextStyle: theme.textTheme.titleMedium?.copyWith(fontSize: 17),
      title: Text(tr('这是一集 VIP 内容')),
      contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      contentTextStyle: theme.textTheme.bodyMedium?.copyWith(
        color: colors.onSurfaceVariant,
      ),
      content: Text(tr('站源可能只提供试看或限制播放。')),
      actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      actionsOverflowButtonSpacing: 8,
      actions: [
        DesktopDialogButton(
          label: tr('取消'),
          autofocus: true,
          onPressed: () => Navigator.pop(context, false),
        ),
        DesktopDialogButton(
          label: tr('尝试播放'),
          tone: DesktopDialogButtonTone.primary,
          onPressed: () => Navigator.pop(context, true),
        ),
      ],
    ),
  );
}

class DesktopDetailAccessDenied extends StatelessWidget {
  const DesktopDetailAccessDenied({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          DesktopTokens.pageInset,
          DesktopTokens.headerTop,
          DesktopTokens.pageInset,
          0,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _DesktopNavBar(),
            Expanded(
              child: StatusView(
                title: tr('当前用户无权访问'),
                message: tr('请返回剧库后重新选择。'),
                icon: Icons.lock_outline_rounded,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class DesktopDetailTransition extends StatelessWidget {
  const DesktopDetailTransition({super.key, required this.drama});

  final Drama drama;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            DesktopTokens.pageInset,
            DesktopTokens.headerTop,
            DesktopTokens.pageInset,
            0,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const _DesktopNavBar(),
              Expanded(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DecoratedBox(
                        position: DecorationPosition.foreground,
                        decoration: ShapeDecoration(
                          shape: smoothShape(
                            AppRadius.item,
                            side: BorderSide(color: _hairlineColor(colors)),
                          ),
                        ),
                        child: SizedBox(
                          width: 140,
                          height: 210,
                          child: DramaCover(
                            drama: drama,
                            radius: AppRadius.item,
                            details: false,
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: Text(
                          drama.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleLarge,
                        ),
                      ),
                      const SizedBox(height: 18),
                      const SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(strokeWidth: 2.2),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

ButtonStyle _actionButtonStyle({
  required Color background,
  required Color foreground,
  Color? disabledBackground,
  BorderSide side = BorderSide.none,
  double radius = DesktopTokens.controlRadius,
  Size minimumSize = const Size(0, 36),
  Size? fixedSize,
  EdgeInsetsGeometry padding = const EdgeInsets.symmetric(horizontal: 14),
}) => FilledButton.styleFrom(
  minimumSize: minimumSize,
  fixedSize: fixedSize,
  padding: padding,
  shape: smoothShape(radius, side: side),
  backgroundColor: background,
  foregroundColor: foreground,
  disabledBackgroundColor: disabledBackground,
  elevation: 0,
  splashFactory: NoSplash.splashFactory,
  visualDensity: VisualDensity.standard,
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
).copyWith(overlayColor: AppTheme.overlay(foreground));

class _DesktopNavBar extends StatelessWidget {
  const _DesktopNavBar({this.trailing});

  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      height: DesktopTokens.headerHeight,
      child: Row(
        children: [
          DesktopToolbarButton(
            onPressed: () => Navigator.maybePop(context),
            color: colors.onSurface.withValues(
              alpha: colors.brightness == Brightness.dark ? .82 : .78,
            ),
            horizontalPadding: 8,
            child: Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: [
                  const Icon(Icons.chevron_left_rounded, size: 20),
                  Text(
                    tr('返回'),
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const Spacer(),
          ?trailing,
        ],
      ),
    );
  }
}

class DesktopDetailView extends StatefulWidget {
  const DesktopDetailView({
    super.key,
    required this.details,
    required this.store,
    required this.ready,
    required this.canDownload,
    required this.onRefresh,
    required this.onPlay,
    required this.onDownload,
    required this.onSearchTag,
    required this.onSelectSeason,
    required this.onManageOtherFollows,
  });

  final DramaDetails details;
  final LocalStore store;
  final bool ready;
  final bool canDownload;
  final VoidCallback onRefresh;
  final void Function(int index, {bool resume}) onPlay;
  final VoidCallback onDownload;
  final ValueChanged<String> onSearchTag;
  final ValueChanged<DramaSeason> onSelectSeason;
  final VoidCallback onManageOtherFollows;

  @override
  State<DesktopDetailView> createState() => _DesktopDetailViewState();
}

class _DesktopDetailViewState extends State<DesktopDetailView> {
  final _scroll = ScrollController();
  final _jumpController = TextEditingController();
  final _jumpFocus = FocusNode();
  final _timelineKey = GlobalKey<_EpisodeTimelineState>();
  var _currentCellKey = GlobalKey();

  String _syncedDrama = '';
  int _syncedCount = 0;
  int? _syncedCurrent;
  int _windowStart = 0;
  int? _flashIndex;
  int _flashNonce = 0;
  Timer? _flashTimer;
  bool _expanded = false;
  Object? _exceedsKey;
  bool _exceedsCached = false;

  @override
  void dispose() {
    _flashTimer?.cancel();
    _scroll.dispose();
    _jumpController.dispose();
    _jumpFocus.dispose();
    super.dispose();
  }

  int _windowSizeFor(List<Episode> episodes) =>
      episodesNamed(episodes) ? _namedWindowSize : _numberedWindowSize;

  bool _usesPagination(List<Episode> episodes) =>
      episodes.length > _windowSizeFor(episodes);

  bool _usesTimeline(List<Episode> episodes) =>
      episodes.length >= _timelineThreshold;

  int _snapWindowStart(int index, int total, int windowSize) {
    if (total <= windowSize) return 0;
    final clamped = index.clamp(0, total - 1);
    return (clamped ~/ windowSize) * windowSize;
  }

  void _syncState(DramaDetails details) {
    final episodes = details.episodes;
    final total = episodes.length;
    final windowSize = _windowSizeFor(episodes);
    final current = details.currentIndex;

    if (details.drama.id != _syncedDrama) {
      _syncedDrama = details.drama.id;
      _currentCellKey = GlobalKey();
      _syncedCount = total;
      _syncedCurrent = current;
      _expanded = false;
      _exceedsKey = null;
      _flashIndex = null;
      _windowStart = total == 0
          ? 0
          : _snapWindowStart(details.resumeIndex, total, windowSize);
      return;
    }

    if (total != _syncedCount) {
      final wasEmpty = _syncedCount == 0;
      _syncedCount = total;
      _syncedCurrent = current;
      if (total == 0) {
        _windowStart = 0;
      } else if (wasEmpty) {
        _windowStart = _snapWindowStart(details.resumeIndex, total, windowSize);
      } else {
        _windowStart = _snapWindowStart(_windowStart, total, windowSize);
      }
      return;
    }

    if (current != _syncedCurrent) {
      _syncedCurrent = current;
      if (current != null && _usesPagination(episodes)) {
        final end = math.min(total, _windowStart + windowSize);
        if (current < _windowStart || current >= end) {
          _windowStart = _snapWindowStart(current, total, windowSize);
        }
      }
    }
  }

  void _flashCell(int index) {
    setState(() {
      _flashIndex = index;
      _flashNonce++;
    });
    _flashTimer?.cancel();
    _flashTimer = Timer(const Duration(milliseconds: 780), () {
      if (mounted) setState(() => _flashIndex = null);
    });
  }

  void _locateCurrent(int current) {
    if (_usesPagination(widget.details.episodes)) {
      _jumpToWindow(current, flashIndex: current);
      return;
    }
    _flashCell(current);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _currentCellKey.currentContext;
      if (target == null || !target.mounted) return;
      unawaited(
        Scrollable.ensureVisible(
          target,
          alignment: 0.35,
          duration: Motion.of(target, Motion.short),
          curve: Motion.standard,
        ),
      );
    });
  }

  void _jumpToWindow(int startIndex, {int? flashIndex}) {
    final episodes = widget.details.episodes;
    final total = episodes.length;
    if (total == 0) return;
    final windowSize = _windowSizeFor(episodes);
    final snapped = _snapWindowStart(startIndex, total, windowSize);
    setState(() {
      _windowStart = snapped;
      if (flashIndex != null) {
        _flashIndex = flashIndex;
        _flashNonce++;
      }
    });
    _timelineKey.currentState?.syncSnap(snapped);
    if (flashIndex != null) {
      _flashTimer?.cancel();
      _flashTimer = Timer(const Duration(milliseconds: 780), () {
        if (mounted) setState(() => _flashIndex = null);
      });
    }
  }

  void _submitJump() {
    final episodes = widget.details.episodes;
    if (episodes.isEmpty) return;
    final raw = int.tryParse(_jumpController.text.trim());
    if (raw == null) return;
    final byNumber = episodes.indexWhere((episode) => episode.number == raw);
    final targetIndex = byNumber >= 0
        ? byNumber
        : (raw - 1).clamp(0, episodes.length - 1);
    _jumpController.clear();
    _jumpFocus.unfocus();
    _jumpToWindow(targetIndex, flashIndex: targetIndex);
  }

  bool _exceeds(String text, TextStyle style, int maxLines, double width) {
    final scaler = MediaQuery.textScalerOf(context);
    final key = (text, style, maxLines, width, scaler);
    if (key == _exceedsKey) return _exceedsCached;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: maxLines,
      textDirection: Directionality.of(context),
      textScaler: scaler,
    )..layout(maxWidth: width);
    final exceeds = painter.didExceedMaxLines;
    painter.dispose();
    _exceedsKey = key;
    return _exceedsCached = exceeds;
  }

  @override
  Widget build(BuildContext context) {
    final details = widget.details;
    _syncState(details);
    final colors = Theme.of(context).colorScheme;

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: SingleChildScrollView(
          controller: _scroll,
          dragStartBehavior: AppScope.dragStartOf(context),
          padding: const EdgeInsets.fromLTRB(
            DesktopTokens.pageInset,
            DesktopTokens.headerTop,
            DesktopTokens.pageInset,
            44,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _DesktopNavBar(
                trailing: Tooltip(
                  message: tr('更新剧集信息'),
                  child: DesktopToolbarButton(
                    color: colors.onSurface.withValues(
                      alpha: colors.brightness == Brightness.dark ? .82 : .78,
                    ),
                    onPressed: details.loading ? null : widget.onRefresh,
                    horizontalPadding: 0,
                    child: details.loading && details.episodes.isNotEmpty
                        ? const SizedBox.square(
                            dimension: 15,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh_rounded, size: 18),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _buildHero(context),
              if (details.warning.isNotEmpty) ...[
                const SizedBox(height: 16),
                _buildWarning(context, details.warning),
              ],
              Padding(
                padding: const EdgeInsets.only(top: 24, bottom: 20),
                child: Divider(
                  height: 1,
                  thickness: 1,
                  color: _hairlineColor(colors),
                ),
              ),
              _buildEpisodeSection(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHero(BuildContext context) {
    final details = widget.details;
    final drama = details.drama;
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;

    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 580;
          final gap = narrow ? 16.0 : 24.0;
          final posterWidth = narrow ? 116.0 : 156.0;
          final posterHeight = posterWidth * 1.5;

          final poster = DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: ShapeDecoration(
              shape: smoothShape(
                AppRadius.item,
                side: BorderSide(
                  color: (dark ? Colors.white : Colors.black).withValues(
                    alpha: dark ? .10 : .08,
                  ),
                ),
              ),
            ),
            child: SizedBox(
              width: posterWidth,
              height: posterHeight,
              child: DramaCover(
                drama: drama,
                radius: AppRadius.item,
                details: false,
              ),
            ),
          );

          final stats = _buildStats(context, drama);
          final tags = _buildTags(context, drama);
          final bodyWidth = math.min(
            820.0,
            math.max(0.0, constraints.maxWidth - posterWidth - gap),
          );

          final body = ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: [
                _buildTitleBlock(context, drama),
                _buildMetaLine(context, drama),
                ?stats,
                Padding(
                  padding: const EdgeInsets.only(top: 2, bottom: 2),
                  child: _buildActionsRow(context, availableWidth: bodyWidth),
                ),
                ?tags,
                if (drama.description.isNotEmpty)
                  _buildDescription(context, drama),
              ],
            ),
          );

          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: gap,
            children: [
              poster,
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.topStart,
                  child: body,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTitleBlock(BuildContext context, Drama drama) {
    final details = widget.details;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final title = Transform.translate(
      offset: const Offset(0, -2),
      child: Semantics(
        header: true,
        child: Text(
          drama.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w700,
            height: 1.25,
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (details.seasons.isNotEmpty)
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: [
              Flexible(child: title),
              _SeasonDropdownButton(
                seasons: details.seasons,
                currentId: details.drama.id,
                store: widget.store,
                onSelected: widget.onSelectSeason,
              ),
            ],
          )
        else
          title,
        TranslatedText(
          drama.title,
          builder: (translation) => Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              translation,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMetaLine(BuildContext context, Drama drama) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final parts = [
      SourceSite.byId(drama.source).name,
      if (drama.category.isNotEmpty) drama.category,
      if (drama.source == 'huangdou')
        drama.vipStatus == null
            ? tr('VIP 状态待补齐')
            : drama.vip
            ? tr('VIP 内容')
            : tr('免费内容'),
    ];
    final sepColor = colors.onSurface.withValues(alpha: dark ? .28 : .26);
    final baseStyle = TextStyle(
      fontFamilyFallback: AppTheme.cjkFontFallback,
      fontSize: 12.5,
      height: 1.4,
      leadingDistribution: TextLeadingDistribution.even,
      color: dark
          ? colors.onSurface.withValues(alpha: .78)
          : colors.onSurfaceVariant,
      fontFeatures: _tabularFigures,
    );

    InlineSpan separator() => WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: sepColor,
            shape: const CircleBorder(),
          ),
          child: const SizedBox.square(dimension: 2.5),
        ),
      ),
    );

    final spans = <InlineSpan>[];
    var needsSep = false;

    if (drama.vip) {
      spans.add(
        const WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Padding(padding: EdgeInsets.only(right: 8), child: VipBadge()),
        ),
      );
    }

    if (drama.score.isNotEmpty) {
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Padding(
            padding: const EdgeInsets.only(right: 3),
            child: Icon(
              Icons.star_rounded,
              size: 14.5,
              color: dark ? const Color(0xFFE2C07D) : const Color(0xFFD08700),
            ),
          ),
        ),
      );
      spans.add(
        TextSpan(
          text: drama.score,
          style: baseStyle.copyWith(
            fontWeight: FontWeight.w600,
            color: dark ? const Color(0xFFE2C07D) : const Color(0xFFB87400),
          ),
        ),
      );
      needsSep = true;
    }

    for (final part in parts) {
      if (needsSep) spans.add(separator());
      spans.add(TextSpan(text: part));
      needsSep = true;
    }

    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
      strutStyle: const StrutStyle(
        fontSize: 12.5,
        height: 1.4,
        leadingDistribution: TextLeadingDistribution.even,
        forceStrutHeight: true,
      ),
    );
  }

  Widget? _buildStats(BuildContext context, Drama drama) {
    final stats = [
      if (drama.onlineDate.isNotEmpty) tr('{0} 上线', [drama.onlineDate]),
      if (drama.views.isNotEmpty && drama.views != '0')
        tr('播放 {0}', [drama.views]),
    ];
    if (stats.isEmpty) return null;
    final colors = Theme.of(context).colorScheme;
    return Text(
      stats.join(' · '),
      style: TextStyle(
        fontSize: 12,
        color: colors.onSurfaceVariant,
        fontFeatures: _tabularFigures,
      ),
    );
  }

  Widget _buildActionsRow(
    BuildContext context, {
    required double availableWidth,
  }) {
    final details = widget.details;
    final drama = details.drama;
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final secondaryBg = _controlSurface(colors);
    final secondaryFg = dark
        ? colors.onSurface.withValues(alpha: .88)
        : colors.onSurface;
    final secondarySide = BorderSide(color: _hairlineColor(colors));

    final playLabel = _playLabel(details);
    final playW =
        12 +
        17 +
        5 +
        _measureTextWidth(
          context,
          playLabel,
          const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            fontFeatures: _tabularFigures,
          ),
        ) +
        15 +
        2;
    final followW =
        11 +
        16 +
        5 +
        math.max(
          _measureTextWidth(
            context,
            tr('已追剧'),
            const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
          _measureTextWidth(
            context,
            tr('追剧'),
            const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
          ),
        ) +
        11 +
        2;
    final hasOther = widget.store.canManageOtherFollows;
    final otherW = hasOther ? 36.0 : 0.0;
    final gapCount = 1 + (widget.canDownload ? 1 : 0) + (hasOther ? 1 : 0);

    var downloadMode = 0;
    var actionGap = 8.0;
    if (widget.canDownload) {
      final fullDownloadW =
          11 +
          16 +
          5 +
          _measureTextWidth(
            context,
            tr('下载选集'),
            const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
          ) +
          11 +
          2;
      final shortDownloadW =
          11 +
          16 +
          5 +
          _measureTextWidth(
            context,
            tr('下载'),
            const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
          ) +
          11 +
          2;
      if (playW + followW + fullDownloadW + otherW + gapCount * 8 <=
          availableWidth) {
        downloadMode = 0;
      } else if (playW + followW + shortDownloadW + otherW + gapCount * 8 <=
          availableWidth) {
        downloadMode = 1;
      } else if (playW + followW + shortDownloadW + otherW + gapCount * 6 <=
          availableWidth) {
        downloadMode = 1;
        actionGap = 6;
      } else {
        downloadMode = 2;
        actionGap = 6;
      }
    }

    Widget? downloadButton;
    if (widget.canDownload) {
      final button = DesktopFocusBorder(
        child: FilledButton(
          onPressed: widget.ready ? widget.onDownload : null,
          style: _actionButtonStyle(
            background: secondaryBg,
            foreground: secondaryFg,
            disabledBackground: secondaryBg.withValues(alpha: .4),
            side: secondarySide,
            fixedSize: downloadMode == 2 ? const Size.square(36) : null,
            minimumSize: downloadMode == 2
                ? const Size.square(36)
                : const Size(0, 36),
            padding: downloadMode == 2
                ? EdgeInsets.zero
                : const EdgeInsets.symmetric(horizontal: 11),
          ),
          child: downloadMode == 2
              ? const Icon(Icons.download_rounded, size: 16)
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 5,
                  children: [
                    const Icon(Icons.download_rounded, size: 16),
                    Text(
                      downloadMode == 0 ? tr('下载选集') : tr('下载'),
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
        ),
      );
      downloadButton = downloadMode == 0
          ? button
          : Tooltip(message: tr('下载选集'), child: button);
    }

    return Wrap(
      spacing: actionGap,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        DesktopFocusBorder(
          child: FilledButton(
            key: const ValueKey('detail-play'),
            onPressed: widget.ready
                ? () => widget.onPlay(details.resumeIndex, resume: true)
                : null,
            style: _actionButtonStyle(
              background: colors.primary,
              foreground: colors.onPrimary,
              padding: const EdgeInsets.fromLTRB(12, 0, 15, 0),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 5,
              children: [
                const Icon(Icons.play_arrow_rounded, size: 17),
                Text(
                  playLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: widget.ready ? colors.onPrimary : null,
                    fontFeatures: _tabularFigures,
                  ),
                ),
              ],
            ),
          ),
        ),
        _DesktopFollowButton(store: widget.store, drama: drama),
        ?downloadButton,
        if (hasOther)
          Tooltip(
            message: tr('为其他用户追剧'),
            child: DesktopFocusBorder(
              child: FilledButton(
                onPressed: widget.onManageOtherFollows,
                style: _actionButtonStyle(
                  background: secondaryBg,
                  foreground: secondaryFg,
                  side: secondarySide,
                  fixedSize: const Size.square(36),
                  minimumSize: const Size.square(36),
                  padding: EdgeInsets.zero,
                ),
                child: const Icon(Icons.group_add_outlined, size: 16),
              ),
            ),
          ),
      ],
    );
  }

  Widget? _buildTags(BuildContext context, Drama drama) {
    final tags = {
      for (final value in drama.tags)
        if (normalizedSearchText(value).isNotEmpty) value.trim(),
    };
    if (tags.isEmpty) return null;
    final canSearch = widget.details.allowed && widget.store.canBrowse;
    return Wrap(
      spacing: 5,
      runSpacing: 5,
      children: [
        for (final tag in tags.take(12))
          _DesktopTagChip(
            tag: tag,
            onTap: canSearch ? () => widget.onSearchTag(tag) : null,
          ),
      ],
    );
  }

  Widget _buildDescription(BuildContext context, Drama drama) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final style = TextStyle(
      fontSize: 12.5,
      height: 1.65,
      color: dark
          ? colors.onSurface.withValues(alpha: .76)
          : colors.onSurfaceVariant,
    );
    final translationStyle = style.copyWith(fontStyle: FontStyle.italic);

    return LayoutBuilder(
      builder: (context, constraints) {
        Widget buildContent(String? translation) {
          final overflows =
              _exceeds(drama.description, style, 4, constraints.maxWidth) ||
              (translation != null &&
                  _exceeds(
                    translation,
                    translationStyle,
                    4,
                    constraints.maxWidth,
                  ));
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                drama.description,
                maxLines: _expanded ? null : 4,
                overflow: _expanded ? null : TextOverflow.ellipsis,
                style: style,
              ),
              if (translation != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    translation,
                    maxLines: _expanded ? null : 4,
                    overflow: _expanded ? null : TextOverflow.ellipsis,
                    style: translationStyle,
                  ),
                ),
              if (overflows)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: _TinyInlineButton(
                    label: _expanded ? tr('收起简介') : tr('展开简介'),
                    icon: _expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: _accentForeground(colors),
                    onTap: () => setState(() => _expanded = !_expanded),
                  ),
                ),
            ],
          );
        }

        return TranslatedText(
          drama.description,
          builder: buildContent,
          placeholder: buildContent(null),
        );
      },
    );
  }

  Widget _buildWarning(BuildContext context, String text) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: colors.error.withValues(alpha: dark ? .14 : .08),
        shape: smoothShape(AppRadius.control),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                Icons.error_outline_rounded,
                size: 17,
                color: colors.error,
              ),
            ),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.5,
                  color: colors.error,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEpisodeSection(BuildContext context) {
    final details = widget.details;
    final episodes = details.episodes;
    final named = episodesNamed(episodes);
    final windowSize = _windowSizeFor(episodes);
    final showPager = _usesPagination(episodes);
    final showRail = _usesTimeline(episodes);
    final int start = showPager
        ? _windowStart.clamp(0, math.max(0, episodes.length - 1)).toInt()
        : 0;
    final int end = showPager
        ? math.min(episodes.length, start + windowSize)
        : episodes.length;

    return KeyedSubtree(
      key: const ValueKey('desktop-episodes'),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildPanelTopBar(
                context,
                availableWidth: constraints.maxWidth,
                showPager: showPager,
                windowSize: windowSize,
                start: start,
                end: end,
              ),
              if (showRail) ...[
                const SizedBox(height: 18),
                _EpisodeTimeline(
                  key: _timelineKey,
                  dramaId: details.drama.id,
                  episodes: episodes,
                  currentIndex: details.currentIndex,
                  windowSize: windowSize,
                  windowStart: start,
                  onWindowChanged: (nextStart) {
                    if (nextStart != _windowStart) {
                      setState(() => _windowStart = nextStart);
                    }
                  },
                ),
                const SizedBox(height: 14),
              ] else
                const SizedBox(height: 14),
              if (episodes.isNotEmpty) ...[
                _buildEpisodeGrid(
                  context,
                  episodes: episodes,
                  start: start,
                  end: end,
                  named: named,
                  availableWidth: constraints.maxWidth,
                ),
                _buildLegendFooter(context),
              ] else if (details.loading)
                _buildLoadingGrid(context, availableWidth: constraints.maxWidth)
              else
                _buildEpisodeError(context),
            ],
          );
        },
      ),
    );
  }

  Widget _buildPanelTopBar(
    BuildContext context, {
    required double availableWidth,
    required bool showPager,
    required int windowSize,
    required int start,
    required int end,
  }) {
    final details = widget.details;
    final episodes = details.episodes;
    final colors = Theme.of(context).colorScheme;
    final current = details.currentIndex;
    final titleStyle =
        Theme.of(context).textTheme.titleLarge ??
        const TextStyle(fontSize: 18, fontWeight: FontWeight.w600);
    final rangeLabel = showPager
        ? '${episodes[start].number}–${episodes[end - 1].number}'
        : '';

    final titleW = _measureTextWidth(context, tr('选集'), titleStyle);
    final summary = episodes.isNotEmpty
        ? _episodeSummary(details.drama, episodes.length)
        : '';
    final metaW = summary.isNotEmpty
        ? 10 +
              _measureTextWidth(
                context,
                summary,
                const TextStyle(fontSize: 12.5, fontFeatures: _tabularFigures),
              )
        : details.loading
        ? 10 +
              14 +
              6 +
              _measureTextWidth(
                context,
                tr('正在加载'),
                const TextStyle(fontSize: 12.5),
              )
        : 0.0;
    final leftW = titleW + metaW + 4;

    final rangeW = showPager
        ? math.max(
            56.0,
            _measureTextWidth(
                  context,
                  rangeLabel,
                  const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    fontFeatures: _tabularFigures,
                  ),
                ) +
                4,
          )
        : 0.0;
    final pagerW = showPager ? 26 + 8 + rangeW + 8 + 26 + 4 : 0.0;

    final jumpW = showPager
        ? 9 +
              64 +
              4 +
              _measureTextWidth(
                context,
                tr('直达'),
                const TextStyle(fontSize: 11, fontWeight: FontWeight.w500),
              ) +
              14 +
              4 +
              4
        : 0.0;
    final locateFullW = current != null
        ? 10 +
              13.5 +
              5 +
              _measureTextWidth(
                context,
                tr('定位当前'),
                const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
              ) +
              10 +
              4
        : 0.0;
    final locateIconW = current != null ? 30.0 : 0.0;
    final toolGap = showPager && current != null ? 8.0 : 0.0;
    final rightFullW = jumpW + locateFullW + toolGap;
    final rightCompactW = jumpW + locateIconW + toolGap;

    final centeredFit =
        availableWidth >= math.max(leftW, rightFullW) * 2 + pagerW + 24;
    final inlineFullFit = availableWidth >= leftW + pagerW + rightFullW + 20;
    final inlineCompactFit =
        !inlineFullFit &&
        current != null &&
        availableWidth >= leftW + pagerW + rightCompactW + 20;
    final locateIconOnly = inlineCompactFit;

    final titleGroup = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 10,
      children: [
        Semantics(header: true, child: Text(tr('选集'), style: titleStyle)),
        if (summary.isNotEmpty)
          Text(
            summary,
            style: TextStyle(
              fontSize: 12.5,
              color: colors.onSurfaceVariant,
              fontFeatures: _tabularFigures,
            ),
          )
        else if (details.loading)
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              const SizedBox.square(
                dimension: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              Text(
                tr('正在加载'),
                style: TextStyle(
                  fontSize: 12.5,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
      ],
    );

    final centerPager = showPager
        ? Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              _StepIconButton(
                tooltip: tr('上一组'),
                icon: Icons.chevron_left_rounded,
                onPressed: start > 0
                    ? () => _jumpToWindow(start - windowSize)
                    : null,
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 56),
                child: Text(
                  rangeLabel,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: colors.brightness == Brightness.dark
                        ? colors.onSurface.withValues(alpha: .86)
                        : colors.onSurfaceVariant,
                    fontFeatures: _tabularFigures,
                  ),
                ),
              ),
              _StepIconButton(
                tooltip: tr('下一组'),
                icon: Icons.chevron_right_rounded,
                onPressed: end < episodes.length
                    ? () => _jumpToWindow(start + windowSize)
                    : null,
              ),
            ],
          )
        : null;

    final toolbar = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [
        if (showPager)
          _QuickJumpField(
            controller: _jumpController,
            focusNode: _jumpFocus,
            onSubmit: _submitJump,
          ),
        if (current != null)
          _LocateButton(
            iconOnly: locateIconOnly,
            onTap: () => _locateCurrent(current),
          ),
      ],
    );

    if (centeredFit) {
      return Row(
        spacing: 12,
        children: [
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: titleGroup,
            ),
          ),
          ?centerPager,
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: toolbar,
            ),
          ),
        ],
      );
    }

    if (inlineFullFit || inlineCompactFit) {
      return Row(
        children: [
          titleGroup,
          const Spacer(),
          if (centerPager != null) ...[centerPager, const Spacer()],
          toolbar,
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [titleGroup, toolbar],
        ),
        if (centerPager != null) Center(child: centerPager),
      ],
    );
  }

  Widget _buildEpisodeGrid(
    BuildContext context, {
    required List<Episode> episodes,
    required int start,
    required int end,
    required bool named,
    required double availableWidth,
  }) {
    final current = widget.details.currentIndex;
    final columns = _episodeColumns(availableWidth, named: named);
    final cellHeight = math.max(
      44.0,
      MediaQuery.textScalerOf(context).scale(13.5) + 24,
    );
    final count = end - start;

    return RepaintBoundary(
      child: Column(
        spacing: _episodeGridGap,
        children: [
          for (var row = 0; row < count; row += columns)
            SizedBox(
              height: cellHeight,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: _episodeGridGap,
                children: [
                  for (var offset = row; offset < row + columns; offset++)
                    Expanded(
                      child: offset < count
                          ? _wrapCurrentKey(
                              isCurrent: start + offset == current,
                              child: _DesktopEpisodeCell(
                                key: ValueKey(
                                  'ep-${start + offset}-${episodes[start + offset].number}',
                                ),
                                episode: episodes[start + offset],
                                named: named,
                                current: start + offset == current,
                                watched:
                                    current != null && start + offset < current,
                                flashNonce: _flashIndex == start + offset
                                    ? _flashNonce
                                    : 0,
                                onPressed: () => widget.onPlay(start + offset),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _wrapCurrentKey({required bool isCurrent, required Widget child}) =>
      isCurrent ? KeyedSubtree(key: _currentCellKey, child: child) : child;

  Widget _buildLoadingGrid(
    BuildContext context, {
    required double availableWidth,
  }) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final columns = _episodeColumns(availableWidth, named: false);
    final rows = 3;
    return ExcludeSemantics(
      child: Column(
        spacing: _episodeGridGap,
        children: [
          for (var r = 0; r < rows; r++)
            SizedBox(
              height: 44,
              child: Row(
                spacing: _episodeGridGap,
                children: [
                  for (var c = 0; c < columns; c++)
                    Expanded(
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          color: colors.onSurface.withValues(
                            alpha: dark ? .05 : .06,
                          ),
                          shape: smoothShape(AppRadius.control),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEpisodeError(BuildContext context) {
    final details = widget.details;
    final unavailable = details.errorCode == 'source_unavailable';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: StatusView(
        key: const ValueKey('error'),
        title: unavailable
            ? tr('剧集已下架或不存在')
            : details.error != null
            ? tr('剧集信息暂时不可用')
            : tr('暂时没有可播放的集数'),
        message: unavailable
            ? tr('该剧集可能已被下架或删除。')
            : details.error ?? tr('可以更新剧集信息后重试。'),
        icon: Icons.error_outline_rounded,
        action: unavailable ? null : tr('重试'),
        onAction: unavailable ? null : details.load,
      ),
    );
  }

  Widget _buildLegendFooter(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final tintedLight = _tintedLightSurface(colors);
    final labelStyle = TextStyle(
      fontSize: 11.5,
      color: colors.onSurfaceVariant,
    );
    return Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.only(top: 13),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: _hairlineColor(colors))),
      ),
      child: Row(
        spacing: 18,
        children: [
          _LegendItem(
            color: colors.onSurface.withValues(alpha: dark ? .11 : .14),
            label: tr('已看'),
            style: labelStyle,
          ),
          _LegendItem(
            color: tintedLight
                ? Colors.white
                : colors.onSurface.withValues(alpha: dark ? .34 : .30),
            borderColor: tintedLight ? _strongHairlineColor(colors) : null,
            label: tr('未看'),
            style: labelStyle,
          ),
          _LegendItem(
            color: colors.primary,
            circle: true,
            label: tr('当前'),
            style: labelStyle,
          ),
        ],
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({
    required this.color,
    required this.label,
    required this.style,
    this.borderColor,
    this.circle = false,
  });

  final Color color;
  final String label;
  final TextStyle style;
  final Color? borderColor;
  final bool circle;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 6,
    children: [
      Container(
        width: 8,
        height: 8,
        decoration: ShapeDecoration(
          color: color,
          shape: circle
              ? const CircleBorder()
              : smoothShape(
                  2.5,
                  side: borderColor == null
                      ? BorderSide.none
                      : BorderSide(color: borderColor!),
                ),
        ),
      ),
      Text(label, style: style),
    ],
  );
}

class _DesktopFollowButton extends StatelessWidget {
  const _DesktopFollowButton({required this.store, required this.drama});

  final LocalStore store;
  final Drama drama;

  void _toggle(BuildContext context) {
    unawaited(
      store.toggleFavorite(drama).catchError((Object failure) {
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('$failure')));
        }
      }),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      final dark = colors.brightness == Brightness.dark;
      final followed = store.isFavorite(drama.id);
      final background = followed
          ? colors.primary.withValues(alpha: dark ? .18 : .11)
          : _controlSurface(colors);
      final foreground = followed
          ? _accentForeground(colors)
          : (dark ? colors.onSurface.withValues(alpha: .88) : colors.onSurface);
      final side = followed
          ? BorderSide(color: colors.primary.withValues(alpha: .50))
          : BorderSide(color: _hairlineColor(colors));
      return DesktopFocusBorder(
        child: FilledButton(
          key: const ValueKey('follow-toggle'),
          onPressed: () => _toggle(context),
          style: _actionButtonStyle(
            background: background,
            foreground: foreground,
            side: side,
            padding: const EdgeInsets.symmetric(horizontal: 11),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 5,
            children: [
              Icon(
                followed ? Icons.check_rounded : Icons.add_rounded,
                size: 16,
              ),
              Stack(
                alignment: Alignment.center,
                children: [
                  Visibility(
                    visible: false,
                    maintainSize: true,
                    maintainAnimation: true,
                    maintainState: true,
                    child: Text(
                      tr('已追剧'),
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    followed ? tr('已追剧') : tr('追剧'),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: followed ? FontWeight.w600 : FontWeight.w500,
                      color: foreground,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _DesktopTagChip extends StatefulWidget {
  const _DesktopTagChip({required this.tag, this.onTap});

  final String tag;
  final VoidCallback? onTap;

  @override
  State<_DesktopTagChip> createState() => _DesktopTagChipState();
}

class _DesktopTagChipState extends State<_DesktopTagChip> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final interactive = widget.onTap != null;
    final bg = colors.onSurface.withValues(
      alpha: _hovered && interactive ? (dark ? .12 : .09) : (dark ? .062 : .05),
    );
    final style = TextStyle(
      fontSize: 11.5,
      height: 1.2,
      color: _hovered && interactive
          ? colors.onSurface
          : colors.onSurfaceVariant,
    );
    final label = TranslatedText(
      widget.tag,
      builder: (translation) =>
          Text('${widget.tag} · $translation', style: style),
      placeholder: Text(widget.tag, style: style),
    );
    final content = DecoratedBox(
      decoration: ShapeDecoration(
        color: bg,
        shape: smoothShape(
          AppRadius.tag,
          side: _focused
              ? BorderSide(color: colors.primary, width: 1.5)
              : BorderSide.none,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        child: label,
      ),
    );
    if (!interactive) return content;
    return Tooltip(
      message: tr('搜索标签「{0}」', [widget.tag]),
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowHoverHighlight: (hovered) {
          if (_hovered != hovered) setState(() => _hovered = hovered);
        },
        onShowFocusHighlight: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap?.call();
              return null;
            },
          ),
        },
        child: GestureDetector(onTap: widget.onTap, child: content),
      ),
    );
  }
}

class _TinyInlineButton extends StatefulWidget {
  const _TinyInlineButton({
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  State<_TinyInlineButton> createState() => _TinyInlineButtonState();
}

class _TinyInlineButtonState extends State<_TinyInlineButton> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FocusableActionDetector(
      mouseCursor: SystemMouseCursors.click,
      onShowHoverHighlight: (v) {
        if (_hovered != v) setState(() => _hovered = v);
      },
      onShowFocusHighlight: (v) {
        if (_focused != v) setState(() => _focused = v);
      },
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      child: GestureDetector(
        onTap: widget.onTap,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: _hovered
                ? widget.color.withValues(alpha: .10)
                : Colors.transparent,
            shape: smoothShape(
              AppRadius.tag,
              side: _focused
                  ? BorderSide(color: colors.primary, width: 1.5)
                  : BorderSide.none,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 2,
              children: [
                Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: widget.color,
                  ),
                ),
                Icon(widget.icon, size: 15, color: widget.color),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StepIconButton extends StatefulWidget {
  const _StepIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  State<_StepIconButton> createState() => _StepIconButtonState();
}

class _StepIconButtonState extends State<_StepIconButton> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final enabled = widget.onPressed != null;
    final bg = _controlSurface(colors, hovered: enabled && _hovered);
    final side = _focused
        ? BorderSide(color: colors.primary, width: 1.5)
        : BorderSide(
            color: enabled && _hovered
                ? _strongHairlineColor(colors)
                : _hairlineColor(colors),
          );
    return Tooltip(
      message: widget.tooltip,
      child: Opacity(
        opacity: enabled ? 1 : 0.30,
        child: FocusableActionDetector(
          enabled: enabled,
          mouseCursor: enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          onShowHoverHighlight: (v) {
            if (_hovered != v) setState(() => _hovered = v);
          },
          onShowFocusHighlight: (v) {
            if (_focused != v) setState(() => _focused = v);
          },
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                widget.onPressed?.call();
                return null;
              },
            ),
          },
          child: GestureDetector(
            onTap: widget.onPressed,
            child: Container(
              width: 26,
              height: 26,
              decoration: ShapeDecoration(
                color: bg,
                shape: smoothShape(8, side: side),
              ),
              child: Icon(
                widget.icon,
                size: 16,
                color: enabled
                    ? (dark
                          ? colors.onSurface.withValues(
                              alpha: _hovered ? 1 : .82,
                            )
                          : colors.onSurface)
                    : colors.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickJumpField extends StatefulWidget {
  const _QuickJumpField({
    required this.controller,
    required this.focusNode,
    required this.onSubmit,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onSubmit;

  @override
  State<_QuickJumpField> createState() => _QuickJumpFieldState();
}

class _QuickJumpFieldState extends State<_QuickJumpField> {
  bool _focused = false;
  bool _goHovered = false;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_focusChanged);
  }

  @override
  void didUpdateWidget(_QuickJumpField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_focusChanged);
      widget.focusNode.addListener(_focusChanged);
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_focusChanged);
    super.dispose();
  }

  void _focusChanged() {
    final next = widget.focusNode.hasFocus;
    if (next != _focused) setState(() => _focused = next);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    return Container(
      height: 30,
      padding: const EdgeInsets.fromLTRB(9, 0, 4, 0),
      decoration: ShapeDecoration(
        color: _focused
            ? (dark
                  ? colors.primary.withValues(alpha: .08)
                  : _tintedLightSurface(colors)
                  ? Colors.white
                  : colors.primary.withValues(alpha: .04))
            : _controlSurface(colors),
        shape: smoothShape(
          DesktopTokens.controlRadius,
          side: BorderSide(
            color: _focused
                ? colors.primary.withValues(alpha: .60)
                : _hairlineColor(colors),
          ),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          SizedBox(
            width: 64,
            child: TextField(
              controller: widget.controller,
              focusNode: widget.focusNode,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => widget.onSubmit(),
              style: TextStyle(
                fontSize: 12,
                color: colors.onSurface,
                fontFeatures: _tabularFigures,
              ),
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                hoverColor: Colors.transparent,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 6),
                hintText: tr('输入集号'),
                hintStyle: TextStyle(
                  fontSize: 12,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          ),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _goHovered = true),
            onExit: (_) => setState(() => _goHovered = false),
            child: GestureDetector(
              onTap: widget.onSubmit,
              child: Container(
                height: 22,
                padding: const EdgeInsets.symmetric(horizontal: 7),
                alignment: Alignment.center,
                decoration: ShapeDecoration(
                  color: _goHovered
                      ? colors.primary.withValues(alpha: dark ? .22 : .14)
                      : colors.onSurface.withValues(alpha: dark ? .10 : .075),
                  shape: smoothShape(AppRadius.tag),
                ),
                child: Text(
                  tr('直达'),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: _goHovered
                        ? _accentForeground(colors)
                        : (dark
                              ? colors.onSurface.withValues(alpha: .86)
                              : colors.onSurface),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LocateButton extends StatefulWidget {
  const _LocateButton({required this.onTap, this.iconOnly = false});

  final VoidCallback onTap;
  final bool iconOnly;

  @override
  State<_LocateButton> createState() => _LocateButtonState();
}

class _LocateButtonState extends State<_LocateButton> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final fg = dark
        ? colors.onSurface.withValues(alpha: _hovered ? 1 : .86)
        : colors.onSurface;
    final button = FocusableActionDetector(
      mouseCursor: SystemMouseCursors.click,
      onShowHoverHighlight: (v) {
        if (_hovered != v) setState(() => _hovered = v);
      },
      onShowFocusHighlight: (v) {
        if (_focused != v) setState(() => _focused = v);
      },
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          width: widget.iconOnly ? 30 : null,
          height: 30,
          padding: widget.iconOnly
              ? EdgeInsets.zero
              : const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          decoration: ShapeDecoration(
            color: _controlSurface(colors, hovered: _hovered),
            shape: smoothShape(
              DesktopTokens.controlRadius,
              side: _focused
                  ? BorderSide(color: colors.primary, width: 1.5)
                  : BorderSide(
                      color: _hovered
                          ? _strongHairlineColor(colors)
                          : _hairlineColor(colors),
                    ),
            ),
          ),
          child: widget.iconOnly
              ? Icon(Icons.my_location_rounded, size: 14, color: fg)
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 5,
                  children: [
                    Icon(Icons.my_location_rounded, size: 13.5, color: fg),
                    Text(
                      tr('定位当前'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: fg,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
    return widget.iconOnly
        ? Tooltip(message: tr('定位当前'), child: button)
        : button;
  }
}

class _SeasonDropdownButton extends StatefulWidget {
  const _SeasonDropdownButton({
    required this.seasons,
    required this.currentId,
    required this.store,
    required this.onSelected,
  });

  final List<DramaSeason> seasons;
  final String currentId;
  final LocalStore store;
  final ValueChanged<DramaSeason> onSelected;

  @override
  State<_SeasonDropdownButton> createState() => _SeasonDropdownButtonState();
}

class _SeasonDropdownButtonState extends State<_SeasonDropdownButton> {
  bool _hovered = false;
  bool _focused = false;
  bool _open = false;

  String _seasonMeta(DramaSeason season) {
    final watched = widget.store.watched(season.drama.id);
    if (season.drama.id != widget.currentId &&
        watched != null &&
        !watched.finished) {
      return tr('看至第{0}集', [watched.episode]);
    }
    if (season.upcoming) return tr('待上线');
    if (season.drama.episodes > 0) return tr('{0} 集', [season.drama.episodes]);
    return '';
  }

  Future<void> _openMenu() async {
    final navigator = Navigator.of(context);
    final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
    final anchor = context.findRenderObject()! as RenderBox;
    final rect =
        anchor.localToGlobal(Offset.zero, ancestor: overlay) & anchor.size;
    setState(() => _open = true);
    final picked = await navigator.push<DramaSeason>(
      _SeasonMenuRoute(
        anchor: rect,
        seasons: widget.seasons,
        currentId: widget.currentId,
        metaOf: _seasonMeta,
        barrierLabel: MaterialLocalizations.of(
          context,
        ).modalBarrierDismissLabel,
      ),
    );
    if (!mounted) return;
    setState(() => _open = false);
    if (picked != null && picked.drama.id != widget.currentId) {
      widget.onSelected(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final current = widget.seasons
        .where((s) => s.drama.id == widget.currentId)
        .firstOrNull;
    final label = current?.label ?? widget.seasons.first.label;

    return FocusableActionDetector(
      mouseCursor: SystemMouseCursors.click,
      onShowHoverHighlight: (v) {
        if (_hovered != v) setState(() => _hovered = v);
      },
      onShowFocusHighlight: (v) {
        if (_focused != v) setState(() => _focused = v);
      },
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            unawaited(_openMenu());
            return null;
          },
        ),
      },
      child: GestureDetector(
        onTap: () => unawaited(_openMenu()),
        child: Container(
          height: 26,
          padding: const EdgeInsets.fromLTRB(9, 0, 6, 0),
          decoration: ShapeDecoration(
            color: _controlSurface(colors, hovered: _open || _hovered),
            shape: smoothShape(
              8,
              side: _focused
                  ? BorderSide(color: colors.primary, width: 1.5)
                  : BorderSide(color: _hairlineColor(colors)),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 3,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: dark
                      ? colors.onSurface.withValues(
                          alpha: _open || _hovered ? 1 : .88,
                        )
                      : colors.onSurface,
                ),
              ),
              AnimatedRotation(
                turns: _open ? 0.5 : 0,
                duration: Motion.of(context, Motion.short),
                curve: Motion.standard,
                child: Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 15,
                  color: dark
                      ? colors.onSurface.withValues(alpha: .72)
                      : colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SeasonMenuRoute extends PopupRoute<DramaSeason> {
  _SeasonMenuRoute({
    required this.anchor,
    required this.seasons,
    required this.currentId,
    required this.metaOf,
    required this.barrierLabel,
  });

  final Rect anchor;
  final List<DramaSeason> seasons;
  final String currentId;
  final String Function(DramaSeason) metaOf;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Widget buildPage(BuildContext context, _, _) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    return CustomSingleChildLayout(
      delegate: _LeftAnchoredLayout(anchor, width: 224),
      child: Material(
        color: _menuSurface(colors),
        elevation: AppElevation.menu,
        shadowColor: Colors.black.withValues(alpha: dark ? .52 : .18),
        shape: smoothShape(
          AppRadius.item,
          side: BorderSide(color: _strongHairlineColor(colors)),
        ),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 320),
          child: ListView.builder(
            shrinkWrap: true,
            padding: const EdgeInsets.all(5),
            itemCount: seasons.length,
            itemBuilder: (context, index) {
              final season = seasons[index];
              return _SeasonMenuOption(
                season: season,
                selected: season.drama.id == currentId,
                meta: metaOf(season),
                onTap: () => Navigator.pop(context, season),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _SeasonMenuOption extends StatefulWidget {
  const _SeasonMenuOption({
    required this.season,
    required this.selected,
    required this.meta,
    required this.onTap,
  });

  final DramaSeason season;
  final bool selected;
  final String meta;
  final VoidCallback onTap;

  @override
  State<_SeasonMenuOption> createState() => _SeasonMenuOptionState();
}

class _SeasonMenuOptionState extends State<_SeasonMenuOption> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final selected = widget.selected;
    final bg = selected
        ? colors.primary.withValues(alpha: dark ? .18 : .11)
        : _hovered
        ? colors.onSurface.withValues(alpha: dark ? .08 : .05)
        : Colors.transparent;
    final fg = selected
        ? _accentForeground(colors)
        : (dark
              ? colors.onSurface.withValues(alpha: _hovered ? 1 : .86)
              : colors.onSurface);
    Widget row = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: ShapeDecoration(
            color: bg,
            shape: smoothShape(DesktopTokens.controlRadius),
          ),
          child: Row(
            spacing: 12,
            children: [
              SizedBox(
                width: 14,
                child: selected
                    ? Icon(Icons.check_rounded, size: 14, color: colors.primary)
                    : null,
              ),
              Expanded(
                child: Text(
                  widget.season.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: fg,
                  ),
                ),
              ),
              if (widget.meta.isNotEmpty)
                Text(
                  widget.meta,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: selected
                        ? colors.primary.withValues(alpha: .82)
                        : colors.onSurfaceVariant.withValues(alpha: .8),
                    fontFeatures: _tabularFigures,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (widget.season.onlineLabel case final online?) {
      row = Tooltip(message: online, child: row);
    }
    return row;
  }
}

class _LeftAnchoredLayout extends SingleChildLayoutDelegate {
  const _LeftAnchoredLayout(this.anchor, {required this.width});

  final Rect anchor;
  final double width;
  static const _margin = 16.0;
  static const _gap = 6.0;

  bool _placeAbove(double maxHeight) {
    final below = maxHeight - anchor.bottom - _gap - _margin;
    final above = anchor.top - _gap - _margin;
    return below < 180 && above > below;
  }

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final maxWidth = math.min(width, constraints.maxWidth - _margin * 2);
    final above = _placeAbove(constraints.maxHeight);
    final available = above
        ? anchor.top - _gap - _margin
        : constraints.maxHeight - anchor.bottom - _gap - _margin;
    return BoxConstraints(
      minWidth: maxWidth,
      maxWidth: maxWidth,
      maxHeight: math.max(0, available),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = anchor.left.clamp(
      _margin,
      math.max(_margin, size.width - childSize.width - _margin),
    );
    final y = _placeAbove(size.height)
        ? math.max(_margin, anchor.top - _gap - childSize.height)
        : anchor.bottom + _gap;
    return Offset(x.toDouble(), y.toDouble());
  }

  @override
  bool shouldRelayout(_LeftAnchoredLayout oldDelegate) =>
      anchor != oldDelegate.anchor || width != oldDelegate.width;
}

class _TimelineStateNotifier extends ChangeNotifier {
  double lensCenter = 0;
  int windowStart = 0;
  bool live = false;
  double? aimRatio;
  int? aimEpisodeNumber;

  void emit() => notifyListeners();
}

class _EpisodeTimeline extends StatefulWidget {
  const _EpisodeTimeline({
    super.key,
    required this.dramaId,
    required this.episodes,
    required this.currentIndex,
    required this.windowSize,
    required this.windowStart,
    required this.onWindowChanged,
  });

  final String dramaId;
  final List<Episode> episodes;
  final int? currentIndex;
  final int windowSize;
  final int windowStart;
  final ValueChanged<int> onWindowChanged;

  @override
  State<_EpisodeTimeline> createState() => _EpisodeTimelineState();
}

class _EpisodeTimelineState extends State<_EpisodeTimeline>
    with SingleTickerProviderStateMixin {
  final _model = _TimelineStateNotifier();
  late final Ticker _ticker = createTicker(_onTick);
  Timer? _wheelSnapTimer;
  double _velocity = 0;
  double _lastX = 0;
  int _lastMs = 0;
  Duration _prevTick = Duration.zero;
  double _width = 1;
  bool _hovered = false;
  bool _dragging = false;
  bool _focused = false;

  int get _total => widget.episodes.length;

  double _centerForWindow(int start) {
    final end = math.min(_total, start + widget.windowSize);
    return (start + end - 1) / 2.0;
  }

  @override
  void initState() {
    super.initState();
    _model.windowStart = widget.windowStart;
    _model.lensCenter = _centerForWindow(widget.windowStart);
  }

  @override
  void didUpdateWidget(_EpisodeTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dramaId != widget.dramaId ||
        oldWidget.windowSize != widget.windowSize) {
      _stopMotion();
      _dragging = false;
      _model
        ..windowStart = widget.windowStart
        ..lensCenter = _centerForWindow(widget.windowStart)
        ..aimRatio = null
        ..aimEpisodeNumber = null
        ..live = false
        ..emit();
      return;
    }
    if (oldWidget.windowStart != widget.windowStart && !_model.live) {
      _model
        ..windowStart = widget.windowStart
        ..lensCenter = _centerForWindow(widget.windowStart)
        ..emit();
    } else if (oldWidget.currentIndex != widget.currentIndex ||
        oldWidget.episodes.length != widget.episodes.length) {
      _model.emit();
    }
  }

  @override
  void dispose() {
    _wheelSnapTimer?.cancel();
    _ticker.dispose();
    _model.dispose();
    super.dispose();
  }

  void syncSnap(int start) {
    _stopMotion();
    if (_dragging) setState(() => _dragging = false);
    _model
      ..windowStart = start
      ..lensCenter = _centerForWindow(start)
      ..live = false
      ..emit();
  }

  void _stopMotion() {
    if (_ticker.isActive) _ticker.stop();
    _wheelSnapTimer?.cancel();
    _velocity = 0;
  }

  int _snapFor(double index) {
    final clamped = index.round().clamp(0, math.max(0, _total - 1));
    return (clamped ~/ widget.windowSize) * widget.windowSize;
  }

  void _setAimFromX(double dx) {
    if (_total <= 0 || _width <= 0) return;
    final ratio = (dx / _width).clamp(0.0, 1.0);
    final idx = (ratio * (_total - 1)).round().clamp(0, _total - 1);
    _model
      ..aimRatio = ratio
      ..aimEpisodeNumber = widget.episodes[idx].number
      ..emit();
  }

  void _clearAim() {
    if (_model.aimRatio == null) return;
    _model
      ..aimRatio = null
      ..aimEpisodeNumber = null
      ..emit();
  }

  void _scrubToX(double dx) {
    if (_total <= 0 || _width <= 0) return;
    final ratio = (dx / _width).clamp(0.0, 1.0);
    final center = ratio * math.max(0, _total - 1);
    final idx = center.round().clamp(0, _total - 1);
    final snapped = _snapFor(center);
    final changed = snapped != _model.windowStart;
    _model
      ..lensCenter = center
      ..windowStart = snapped
      ..aimRatio = ratio
      ..aimEpisodeNumber = widget.episodes[idx].number
      ..live = true
      ..emit();
    if (changed) widget.onWindowChanged(snapped);
  }

  void _onDragDown(DragDownDetails details) {
    _stopMotion();
    _scrubToX(details.localPosition.dx);
  }

  void _onDragStart(DragStartDetails details) {
    _stopMotion();
    if (!_dragging) setState(() => _dragging = true);
    _lastX = details.localPosition.dx;
    _lastMs = DateTime.now().millisecondsSinceEpoch;
    _velocity = 0;
    _scrubToX(details.localPosition.dx);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!_dragging || _width <= 0) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final dx = details.localPosition.dx - _lastX;
    final dt = math.max(1, now - _lastMs);
    final delta = (dx / _width) * math.max(1, _total - 1);
    final nextCenter = (_model.lensCenter + delta).clamp(
      0.0,
      math.max(0, _total - 1).toDouble(),
    );
    _velocity = delta / dt;
    _lastX = details.localPosition.dx;
    _lastMs = now;

    final ratio = (details.localPosition.dx / _width).clamp(0.0, 1.0);
    final aimIdx = (ratio * (_total - 1)).round().clamp(0, _total - 1);
    final snapped = _snapFor(nextCenter);
    final changed = snapped != _model.windowStart;

    _model
      ..lensCenter = nextCenter
      ..windowStart = snapped
      ..aimRatio = ratio
      ..aimEpisodeNumber = widget.episodes[aimIdx].number
      ..live = true
      ..emit();
    if (changed) widget.onWindowChanged(snapped);
  }

  void _onDragEnd() {
    if (!_dragging) {
      _finishSnap();
      return;
    }
    setState(() => _dragging = false);
    final reduced = Motion.of(context, Motion.medium) == Duration.zero;
    if (reduced || _velocity.abs() <= 0.015) {
      _finishSnap();
      return;
    }
    _prevTick = Duration.zero;
    _ticker.start();
  }

  void _onTick(Duration elapsed) {
    final dtMs = _prevTick == Duration.zero
        ? 16.0
        : (elapsed - _prevTick).inMicroseconds / 1000.0;
    _prevTick = elapsed;
    final clampedDt = dtMs.clamp(1.0, 32.0);
    if (_velocity.abs() > 0.015) {
      final nextCenter = (_model.lensCenter + _velocity * clampedDt).clamp(
        0.0,
        math.max(0, _total - 1).toDouble(),
      );
      _velocity *= math.pow(0.91, clampedDt / 16.0).toDouble();
      final snapped = _snapFor(nextCenter);
      final changed = snapped != _model.windowStart;
      _model
        ..lensCenter = nextCenter
        ..windowStart = snapped
        ..live = true
        ..emit();
      if (changed) widget.onWindowChanged(snapped);
    } else {
      _ticker.stop();
      _finishSnap();
    }
  }

  void _finishSnap() {
    final target = _snapFor(_model.lensCenter);
    final changed = target != _model.windowStart;
    _model
      ..windowStart = target
      ..lensCenter = _centerForWindow(target)
      ..live = false
      ..emit();
    if (changed) widget.onWindowChanged(target);
    if (!_hovered) _clearAim();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || _total <= widget.windowSize) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (signal) {
      if (!mounted || signal is! PointerScrollEvent) return;
      _stopMotion();
      final delta = signal.scrollDelta.dx.abs() > signal.scrollDelta.dy.abs()
          ? signal.scrollDelta.dx
          : signal.scrollDelta.dy;
      final stepScale = math.max(widget.windowSize * 0.65, _total * 0.05);
      final nextCenter = (_model.lensCenter + (delta / 120.0) * stepScale)
          .clamp(0.0, math.max(0, _total - 1).toDouble());
      final snapped = _snapFor(nextCenter);
      final changed = snapped != _model.windowStart;
      final idx = nextCenter.round().clamp(0, _total - 1);
      _model
        ..lensCenter = nextCenter
        ..windowStart = snapped
        ..aimRatio = _total > 1 ? idx / (_total - 1) : 0
        ..aimEpisodeNumber = widget.episodes[idx].number
        ..live = true
        ..emit();
      if (changed) widget.onWindowChanged(snapped);

      _wheelSnapTimer = Timer(const Duration(milliseconds: 170), () {
        if (!mounted) return;
        _finishSnap();
      });
    });
  }

  KeyEventResult _onKeyEvent(KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.arrowLeft &&
        key != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    final mult = HardwareKeyboard.instance.isShiftPressed ? 2 : 1;
    final delta =
        (key == LogicalKeyboardKey.arrowRight ? 1 : -1) *
        widget.windowSize *
        mult;
    final target = _snapFor((_model.windowStart + delta).toDouble());
    syncSnap(target);
    widget.onWindowChanged(target);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final trackColor = dark
        ? (colors.surface == Colors.black
              ? const Color(0xFF0E0E11)
              : const Color(0xFF17181B))
        : (_tintedLightSurface(colors)
              ? Colors.white
              : const Color(0xFFF3F5F8));
    final borderColor = _focused
        ? colors.primary
        : _dragging
        ? colors.primary.withValues(alpha: .48)
        : _hovered
        ? _strongHairlineColor(colors)
        : _hairlineColor(colors);

    return LayoutBuilder(
      builder: (context, constraints) {
        _width = math.max(1.0, constraints.maxWidth);
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Semantics(
              slider: true,
              label: tr('选集时间轴'),
              child: Focus(
                onFocusChange: (focused) {
                  final visible =
                      focused &&
                      FocusManager.instance.highlightMode ==
                          FocusHighlightMode.traditional;
                  if (_focused != visible) setState(() => _focused = visible);
                },
                onKeyEvent: (_, event) => _onKeyEvent(event),
                child: Listener(
                  onPointerSignal: _onPointerSignal,
                  child: MouseRegion(
                    cursor: _dragging
                        ? SystemMouseCursors.grabbing
                        : SystemMouseCursors.grab,
                    onEnter: (_) => setState(() => _hovered = true),
                    onHover: (e) {
                      if (!_dragging) _setAimFromX(e.localPosition.dx);
                    },
                    onExit: (_) {
                      setState(() => _hovered = false);
                      if (!_dragging) _clearAim();
                    },
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragDown: _onDragDown,
                      onHorizontalDragStart: _onDragStart,
                      onHorizontalDragUpdate: _onDragUpdate,
                      onHorizontalDragEnd: (_) => _onDragEnd(),
                      onHorizontalDragCancel: _onDragEnd,
                      onTapUp: (_) => _finishSnap(),
                      child: DecoratedBox(
                        position: DecorationPosition.foreground,
                        decoration: ShapeDecoration(
                          shape: smoothShape(
                            AppRadius.control,
                            side: BorderSide(
                              color: borderColor,
                              width: _focused ? DesktopTokens.focusWidth : 1,
                            ),
                          ),
                        ),
                        child: ClipRSuperellipse(
                          borderRadius: BorderRadius.circular(
                            AppRadius.control,
                          ),
                          child: ColoredBox(
                            color: trackColor,
                            child: SizedBox(
                              height: 48,
                              width: _width,
                              child: RepaintBoundary(
                                child: CustomPaint(
                                  size: Size(_width, 48),
                                  painter: _TimelinePainter(
                                    model: _model,
                                    episodes: widget.episodes,
                                    currentIndex: widget.currentIndex,
                                    windowSize: widget.windowSize,
                                    colors: colors,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            ListenableBuilder(
              listenable: _model,
              builder: (context, _) {
                final ratio = _model.aimRatio;
                final epNum = _model.aimEpisodeNumber;
                if (ratio == null || epNum == null) {
                  return const SizedBox.shrink();
                }
                const half = 36.0;
                final left = (ratio * _width).clamp(
                  half,
                  math.max(half, _width - half),
                );
                return Positioned(
                  left: left - half,
                  bottom: 52,
                  child: IgnorePointer(
                    child: Container(
                      width: half * 2,
                      height: 20,
                      alignment: Alignment.center,
                      decoration: ShapeDecoration(
                        color: _menuSurface(colors),
                        shape: smoothShape(
                          AppRadius.tag,
                          side: BorderSide(color: _strongHairlineColor(colors)),
                        ),
                        shadows: [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: dark ? .45 : .14,
                            ),
                            blurRadius: 10,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Text(
                        tr('第 {0} 集', [epNum]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w500,
                          color: colors.onSurface,
                          fontFeatures: _tabularFigures,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }
}

class _TimelinePainter extends CustomPainter {
  _TimelinePainter({
    required this.model,
    required this.episodes,
    required this.currentIndex,
    required this.windowSize,
    required this.colors,
  }) : super(repaint: model);

  final _TimelineStateNotifier model;
  final List<Episode> episodes;
  final int? currentIndex;
  final int windowSize;
  final ColorScheme colors;

  static (int minor, int major, int label) _tickSteps(int total, double w) {
    if (total <= 120) return (5, 10, w < 520 ? 20 : 10);
    if (total <= 300) return (10, 50, w < 520 ? 100 : 50);
    if (total <= 1200) return (10, 50, w < 520 ? 200 : 100);
    final raw = total / (w < 520 ? 5 : 9);
    final mag = math.pow(10, (math.log(raw) / math.ln10).floor()).toInt();
    final step = ((raw / mag).ceil() * mag).clamp(100, total);
    return (math.max(10, step ~/ 10), math.max(50, step ~/ 2), step);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final total = episodes.length;
    if (total <= 0 || size.width < 10 || size.height < 10) return;

    final w = size.width;
    final h = size.height;
    final dark = colors.brightness == Brightness.dark;
    const rulerH = 26.0;
    const mapTop = 27.0;
    final mapH = h - mapTop;
    final winStart = model.windowStart;
    final winEnd = math.min(total, winStart + windowSize);

    final double lensLeft;
    final double lensW;
    if (model.live) {
      lensW = math.max(26.0, (windowSize / total) * w).clamp(26.0, w);
      final idealLeft = ((model.lensCenter + 0.5) / total) * w - lensW / 2;
      lensLeft = idealLeft.clamp(0.0, math.max(0.0, w - lensW));
    } else {
      final rawLeft = (winStart / total) * w;
      final rawRight = (winEnd / total) * w;
      lensW = math.max(26.0, rawRight - rawLeft).clamp(26.0, w);
      final center = (rawLeft + rawRight) / 2;
      lensLeft = (center - lensW / 2).clamp(0.0, math.max(0.0, w - lensW));
    }
    final lensRect = Rect.fromLTWH(lensLeft, 0, lensW, h);

    canvas.drawRect(
      lensRect,
      Paint()
        ..color = colors.primary.withValues(
          alpha: model.live ? (dark ? .22 : .18) : (dark ? .15 : .11),
        ),
    );
    final lensBorder = Paint()
      ..color = colors.primary.withValues(alpha: dark ? .72 : .65)
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(lensLeft + 0.5, 0),
      Offset(lensLeft + 0.5, h),
      lensBorder,
    );
    canvas.drawLine(
      Offset(lensLeft + lensW - 0.5, 0),
      Offset(lensLeft + lensW - 0.5, h),
      lensBorder,
    );
    canvas.drawLine(
      Offset(lensLeft, 0.5),
      Offset(lensLeft + lensW, 0.5),
      lensBorder,
    );
    canvas.drawLine(
      Offset(lensLeft, h - 0.5),
      Offset(lensLeft + lensW, h - 0.5),
      lensBorder,
    );

    canvas.drawRect(
      Rect.fromLTWH(0, rulerH, w, 1),
      Paint()..color = colors.onSurface.withValues(alpha: dark ? .07 : .08),
    );

    final (minorStep, majorStep, labelStep) = _tickSteps(total, w);

    final majorTickPaint = Paint();
    final minorTickPaint = Paint();

    double lastLabelRight = -100;
    final endLabelPainter = _makeLabel(
      '${episodes[total - 1].number}',
      inLens: total - 1 >= winStart && total - 1 < winEnd,
      dark: dark,
    );
    final endLabelLeft = w - 6 - endLabelPainter.width;

    for (var idx = 0; idx < total; idx++) {
      final oneBased = idx + 1;
      final isFirst = idx == 0;
      final isLast = idx == total - 1;
      final isMajor = isFirst || isLast || oneBased % majorStep == 0;
      final isMid = !isMajor && oneBased % minorStep == 0;
      if (!isMajor && !isMid) continue;

      final x = ((idx + 0.5) / total) * w;
      final inLens = idx >= winStart && idx < winEnd;

      if (isMajor) {
        majorTickPaint.color = inLens
            ? colors.onSurface.withValues(alpha: .94)
            : colors.onSurface.withValues(alpha: dark ? .34 : .28);
        canvas.drawRect(
          Rect.fromLTWH(x.roundToDouble(), rulerH - 8, 1, 8),
          majorTickPaint,
        );

        if (isFirst || isLast || oneBased % labelStep == 0) {
          final tp = isLast
              ? endLabelPainter
              : _makeLabel(
                  '${episodes[idx].number}',
                  inLens: inLens,
                  dark: dark,
                );
          final lx = isFirst
              ? 6.0
              : isLast
              ? endLabelLeft
              : x - tp.width / 2;
          final fits =
              isFirst ||
              isLast ||
              (lx > lastLabelRight + 8 && lx + tp.width < endLabelLeft - 8);
          if (fits) {
            tp.paint(canvas, Offset(lx, 5));
            if (!isLast) lastLabelRight = lx + tp.width;
          }
          if (!isLast) tp.dispose();
        }
      } else {
        minorTickPaint.color = inLens
            ? colors.primary.withValues(alpha: .65)
            : colors.onSurface.withValues(alpha: dark ? .16 : .14);
        canvas.drawRect(
          Rect.fromLTWH(x.roundToDouble(), rulerH - 4, 1, 4),
          minorTickPaint,
        );
      }
    }
    endLabelPainter.dispose();

    final padTop = mapTop + 4;
    final barH = mapH - 8;
    final watchedPaint = Paint()
      ..color = colors.onSurface.withValues(alpha: dark ? .11 : .10);
    final unwatchedPaint = Paint()
      ..color = colors.onSurface.withValues(alpha: dark ? .34 : .28);
    final cur = currentIndex;

    if (total <= w) {
      final colW = w / total;
      final gap = colW > 1.8 ? 0.35 : 0.0;
      for (var idx = 0; idx < total; idx++) {
        if (idx == cur) continue;
        final bx = idx * colW;
        final bw = math.max(0.85, colW - gap);
        final isWatched = cur != null && idx < cur;
        canvas.drawRect(
          Rect.fromLTWH(
            bx,
            isWatched ? padTop + 2 : padTop,
            bw,
            isWatched ? math.max(2, barH - 2) : barH,
          ),
          isWatched ? watchedPaint : unwatchedPaint,
        );
      }
    } else {
      final cols = w.floor();
      for (var px = 0; px < cols; px++) {
        final idx = (px * total) ~/ cols;
        final isWatched = cur != null && idx < cur;
        canvas.drawRect(
          Rect.fromLTWH(
            px.toDouble(),
            isWatched ? padTop + 2 : padTop,
            1,
            isWatched ? math.max(2, barH - 2) : barH,
          ),
          isWatched ? watchedPaint : unwatchedPaint,
        );
      }
    }

    if (cur != null && cur >= 0 && cur < total) {
      final colW = w / total;
      final bx = cur * colW;
      final bw = math.max(2.6, colW + 1.0);
      canvas.drawRect(
        Rect.fromLTWH(
          (bx - (bw - colW) / 2).clamp(0.0, math.max(0.0, w - bw)),
          mapTop + 1,
          bw,
          mapH - 2,
        ),
        Paint()..color = colors.primary,
      );
    }

    if (model.aimRatio case final ratio?) {
      final ax = (ratio * w).clamp(0.5, w - 0.5);
      canvas.drawRect(
        Rect.fromLTWH(ax, 0, 1, h),
        Paint()..color = colors.onSurface.withValues(alpha: dark ? .52 : .42),
      );
    }
  }

  TextPainter _makeLabel(
    String text, {
    required bool inLens,
    required bool dark,
  }) => TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontSize: 10,
        fontWeight: FontWeight.w500,
        fontFeatures: _tabularFigures,
        color: inLens
            ? (dark ? Colors.white : colors.onSurface)
            : (dark
                  ? Colors.white.withValues(alpha: .64)
                  : colors.onSurfaceVariant),
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();

  @override
  bool shouldRepaint(_TimelinePainter oldDelegate) =>
      oldDelegate.episodes != episodes ||
      oldDelegate.currentIndex != currentIndex ||
      oldDelegate.windowSize != windowSize ||
      oldDelegate.colors != colors;
}

class _DesktopEpisodeCell extends StatefulWidget {
  const _DesktopEpisodeCell({
    super.key,
    required this.episode,
    required this.named,
    required this.current,
    required this.watched,
    required this.flashNonce,
    required this.onPressed,
  });

  final Episode episode;
  final bool named;
  final bool current;
  final bool watched;
  final int flashNonce;
  final VoidCallback onPressed;

  @override
  State<_DesktopEpisodeCell> createState() => _DesktopEpisodeCellState();
}

class _DesktopEpisodeCellState extends State<_DesktopEpisodeCell> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final current = widget.current;
    final watched = widget.watched;
    final named = widget.named;
    final episode = widget.episode;

    final tintedLight = _tintedLightSurface(colors);
    final Color bg;
    final Color fg;
    var side = BorderSide.none;

    if (current) {
      bg = colors.primary.withValues(alpha: dark ? .22 : .13);
      fg = dark ? Colors.white : colors.primary;
      side = BorderSide(
        color: colors.primary.withValues(alpha: dark ? .80 : .70),
        width: dark ? 1.2 : 1,
      );
    } else if (watched) {
      bg = colors.onSurface.withValues(
        alpha: _hovered
            ? (dark ? .085 : .085)
            : (dark ? .028 : (tintedLight ? .045 : .026)),
      );
      fg = _hovered
          ? colors.onSurface
          : colors.onSurfaceVariant.withValues(alpha: dark ? .74 : .86);
      if (dark && !_hovered) {
        side = BorderSide(color: Colors.white.withValues(alpha: .045));
      }
    } else {
      bg = tintedLight
          ? (_hovered
                ? Color.alphaBlend(
                    colors.onSurface.withValues(alpha: .045),
                    Colors.white,
                  )
                : Colors.white)
          : colors.onSurface.withValues(
              alpha: _hovered ? (dark ? .15 : .11) : (dark ? .085 : .06),
            );
      fg = dark
          ? (_hovered ? Colors.white : const Color(0xFFF2F3F5))
          : colors.onSurface;
      if (tintedLight) {
        side = BorderSide(
          color: _hovered
              ? _strongHairlineColor(colors)
              : _hairlineColor(colors),
        );
      }
    }

    if (_focused) {
      side = BorderSide(color: colors.primary, width: DesktopTokens.focusWidth);
    }

    final textStyle = TextStyle(
      fontSize: 13.5,
      fontWeight: current ? FontWeight.w600 : FontWeight.w500,
      color: fg,
      fontFeatures: _tabularFigures,
    );

    final semanticsLabel = [
      named ? episode.label : tr('第 {0} 集', [episode.number]),
      if (current) tr('当前'),
      if (episode.vip) 'VIP',
    ].join(tr('，'));

    final content = Stack(
      fit: StackFit.expand,
      children: [
        if (named)
          Padding(
            padding: EdgeInsets.fromLTRB(12, 0, episode.vip ? 32 : 12, 0),
            child: Row(
              spacing: 5,
              children: [
                if (current)
                  Icon(
                    Icons.play_arrow_rounded,
                    size: 14,
                    color: _accentForeground(colors),
                  ),
                Expanded(
                  child: Text(
                    episode.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textStyle,
                  ),
                ),
              ],
            ),
          )
        else
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 3,
                children: [
                  if (current)
                    Icon(
                      Icons.play_arrow_rounded,
                      size: 13,
                      color: _accentForeground(colors),
                    ),
                  Flexible(
                    child: Text(
                      '${episode.number}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textStyle,
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (episode.vip)
          Positioned(
            right: 4,
            top: 2,
            child: Text(
              'VIP',
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w800,
                height: 1.1,
                color: dark ? vipGold : const Color(0xFF8A6200),
              ),
            ),
          ),
      ],
    );

    Widget box = DecoratedBox(
      decoration: ShapeDecoration(
        color: bg,
        shape: smoothShape(AppRadius.control, side: side),
      ),
      child: content,
    );

    if (widget.flashNonce > 0) {
      final duration = Motion.of(context, const Duration(milliseconds: 720));
      if (duration > Duration.zero) {
        box = TweenAnimationBuilder<double>(
          key: ValueKey(widget.flashNonce),
          tween: Tween(begin: 1, end: 0),
          duration: duration,
          curve: Curves.easeOutCubic,
          builder: (context, value, child) => DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: ShapeDecoration(
              color: current
                  ? Colors.transparent
                  : colors.primary.withValues(alpha: 0.22 * value),
              shape: smoothShape(
                AppRadius.control,
                side: BorderSide(
                  color: colors.primary.withValues(alpha: value),
                  width: 1.5,
                ),
              ),
            ),
            child: child,
          ),
          child: box,
        );
      } else {
        box = DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(
            shape: smoothShape(
              AppRadius.control,
              side: BorderSide(color: colors.primary, width: 1.5),
            ),
          ),
          child: box,
        );
      }
    }

    Widget cell = Semantics(
      button: true,
      selected: current,
      label: semanticsLabel,
      excludeSemantics: true,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowHoverHighlight: (v) {
          if (_hovered != v) setState(() => _hovered = v);
        },
        onShowFocusHighlight: (v) {
          if (_focused != v) setState(() => _focused = v);
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onPressed();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: box,
        ),
      ),
    );

    if (named) {
      cell = Tooltip(message: episode.label, child: cell);
    }
    return cell;
  }
}

class DesktopOtherFollowsDialog extends StatefulWidget {
  const DesktopOtherFollowsDialog({
    super.key,
    required this.store,
    required this.drama,
  });

  final LocalStore store;
  final Drama drama;

  @override
  State<DesktopOtherFollowsDialog> createState() =>
      _DesktopOtherFollowsDialogState();
}

class _DesktopOtherFollowsDialogState extends State<DesktopOtherFollowsDialog> {
  Set<String>? _followed;
  final _busy = <String>{};
  String? _error;

  List<LocalProfile> get _others => [
    for (final profile in widget.store.profiles)
      if (!profile.admin) profile,
  ];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final followed = await widget.store.profilesFollowing(widget.drama.id);
      if (mounted) setState(() => _followed = followed);
    } catch (failure) {
      if (mounted) {
        setState(() {
          _followed = {};
          _error = failure is StateError ? failure.message : '$failure';
        });
      }
    }
  }

  Future<void> _toggle(LocalProfile profile, bool next) async {
    if (_busy.contains(profile.id)) return;
    setState(() {
      _busy.add(profile.id);
      _error = null;
      if (next) {
        _followed!.add(profile.id);
      } else {
        _followed!.remove(profile.id);
      }
    });
    try {
      await widget.store.setFavoriteForProfile(
        profile.id,
        widget.drama,
        following: next,
      );
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        if (next) {
          _followed!.remove(profile.id);
        } else {
          _followed!.add(profile.id);
        }
        _error = failure is StateError ? failure.message : '$failure';
      });
    } finally {
      if (mounted) setState(() => _busy.remove(profile.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final followed = _followed;
    final others = _others;
    final firstEnabled = others.indexWhere(
      (profile) =>
          (followed?.contains(profile.id) ?? false) ||
          profile.allows(widget.drama.source),
    );
    return DesktopSettingsDialogFrame(
      title: tr('为其他用户追剧'),
      maxWidth: 440,
      content: followed == null
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(
                heightFactor: 1,
                child: SizedBox.square(
                  dimension: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                ),
              ),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (others.isNotEmpty)
                  GroupCard(
                    children: [
                      for (final (index, profile) in others.indexed) ...[
                        if (index > 0)
                          Divider(
                            height: 1,
                            thickness: 1,
                            indent: 16,
                            endIndent: 16,
                            color: desktopSettingsDividerColor(colors),
                          ),
                        _profileRow(
                          context,
                          profile: profile,
                          checked: followed.contains(profile.id),
                          autofocus: index == firstEnabled,
                        ),
                      ],
                    ],
                  ),
                if (_error case final error?)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      error,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.error,
                      ),
                    ),
                  ),
              ],
            ),
      actions: [
        DesktopDialogButton(
          label: tr('完成'),
          tone: DesktopDialogButtonTone.primary,
          autofocus: followed != null && firstEnabled < 0,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }

  Widget _profileRow(
    BuildContext context, {
    required LocalProfile profile,
    required bool checked,
    required bool autofocus,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final allowed = profile.allows(widget.drama.source);
    final enabled = (checked || allowed) && !_busy.contains(profile.id);
    final subtitle = !allowed
        ? tr('未开放此站源')
        : !profile.browse
        ? tr('仅看追剧')
        : null;
    return DesktopFocusBorder(
      radius: AppRadius.control,
      child: InkWell(
        autofocus: autofocus,
        onTap: enabled ? () => _toggle(profile, !checked) : null,
        splashFactory: NoSplash.splashFactory,
        overlayColor: AppTheme.overlay(colors.onSurface),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            spacing: 12,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Text(
                      profile.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w500,
                        color: enabled
                            ? colors.onSurface
                            : colors.onSurfaceVariant,
                      ),
                    ),
                    if (subtitle != null)
                      Text(subtitle, style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
              ExcludeFocus(
                child: Checkbox(
                  value: checked,
                  onChanged: enabled
                      ? (value) => _toggle(profile, value ?? false)
                      : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

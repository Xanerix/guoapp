import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../theme/app_theme.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/slider_tile.dart';

Future<List<String>?> showDanmakuWordsDialog(
  BuildContext context,
  List<String> initial,
) {
  if (AppScope.formFactorOf(context) == FormFactor.window) {
    return showDesktopDialog<List<String>>(
      context,
      builder: (_) => _WordsDialog(initial: initial),
    );
  }
  return showDialog<List<String>>(
    context: context,
    builder: (_) => _WordsDialog(initial: initial),
  );
}

List<String> get _colorLabels => [
  tr('白色'),
  tr('黄色'),
  tr('青色'),
  tr('粉色'),
  tr('绿色'),
];

class DanmakuSettingsList extends StatelessWidget {
  const DanmakuSettingsList({
    super.key,
    required this.session,
    required this.onFailure,
  });

  final PlaybackSession session;
  final VoidCallback onFailure;

  Future<void> _toggle() async {
    try {
      await session.toggleDanmaku();
    } catch (_) {
      onFailure();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([session, session.danmaku]),
    builder: (context, _) => ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('显示弹幕')),
          value: session.danmakuEnabled,
          onChanged: (_) => _toggle(),
        ),
        DanmakuSettings(session: session, onFailure: onFailure, dense: true),
      ],
    ),
  );
}

class DanmakuSettings extends StatelessWidget {
  const DanmakuSettings({
    super.key,
    this.session,
    this.preferences,
    this.save,
    this.onFailure,
    this.dense = false,
  }) : assert(
         session != null || (preferences != null && save != null),
         '需要 session，或者 preferences 与 save',
       );

  final PlaybackSession? session;
  final PlaybackPreferences? preferences;
  final ValueChanged<PlaybackPreferences>? save;
  final VoidCallback? onFailure;

  final bool dense;

  PlaybackPreferences get _preferences =>
      preferences ?? session?.preferences ?? const PlaybackPreferences();

  Future<void> _apply(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      onFailure?.call();
    }
  }

  void _save(PlaybackPreferences next) => save?.call(next);

  double get _scale => _preferences.danmakuScale;
  double get _opacity => _preferences.danmakuOpacity;
  double get _stroke => _preferences.danmakuStroke;
  double get _shadow => _preferences.danmakuShadow;

  Widget _scaleTile() => SliderTile(
    title: tr('字号'),
    value: _scale,
    min: danmakuScaleMin,
    max: danmakuScaleMax,
    divisions: 14,
    label: (value) => '${(value * 100).round()}%',
    onChanged: (value) => _apply(
      () => session?.setDanmakuScale(value) ?? _asyncSave(scale: value),
    ),
  );

  Widget _opacityTile() => SliderTile(
    title: tr('透明度'),
    value: _opacity,
    min: .1,
    max: 1,
    divisions: 18,
    label: (value) => '${(value * 100).round()}%',
    onChanged: (value) => _apply(
      () => session?.setDanmakuOpacity(value) ?? _asyncSave(opacity: value),
    ),
  );

  Widget _strokeTile() => SliderTile(
    title: tr('描边'),
    value: _stroke,
    min: danmakuStrokeMin,
    max: danmakuStrokeMax,
    divisions: 12,
    label: (value) => value == 0 ? tr('关闭') : value.toStringAsFixed(1),
    onChanged: (value) => _apply(
      () => session?.setDanmakuStroke(value) ?? _asyncSave(stroke: value),
    ),
  );

  Widget _shadowTile() => SliderTile(
    title: tr('阴影'),
    value: _shadow,
    min: danmakuShadowMin,
    max: danmakuShadowMax,
    divisions: 12,
    label: (value) => value == 0 ? tr('关闭') : value.toStringAsFixed(1),
    onChanged: (value) => _apply(
      () => session?.setDanmakuShadow(value) ?? _asyncSave(shadow: value),
    ),
  );

  Widget _speedTile() => SliderTile(
    title: tr('滚动速度'),
    value: _preferences.danmakuSpeed,
    min: danmakuSpeedMin,
    max: danmakuSpeedMax,
    divisions: 15,
    label: (value) => '${value.toStringAsFixed(1)}x',
    onChanged: (value) => _apply(
      () => session?.setDanmakuSpeed(value) ?? _asyncSave(speed: value),
    ),
  );

  Future<void> _asyncSave({
    double? scale,
    int? color,
    double? opacity,
    double? stroke,
    double? shadow,
    bool? bold,
    DanmakuCoverage? coverage,
    double? speed,
    DanmakuMerge? merge,
    List<String>? words,
    bool? blockEnabled,
  }) async {
    _save(
      _preferences.copyWith(
        danmakuScale: scale,
        danmakuColor: color,
        danmakuOpacity: opacity,
        danmakuStroke: stroke,
        danmakuShadow: shadow,
        danmakuBold: bold,
        danmakuCoverage: coverage,
        danmakuSpeed: speed,
        danmakuMerge: merge,
        danmakuWords: words,
        danmakuBlockEnabled: blockEnabled,
      ),
    );
  }

  Future<void> _editWords(BuildContext context) async {
    final words = await showDanmakuWordsDialog(
      context,
      _preferences.danmakuWords,
    );
    if (words == null) return;
    await _apply(
      () => session?.setDanmakuWords(words) ?? _asyncSave(words: words),
    );
  }

  @override
  Widget build(BuildContext context) {
    final preferences = _preferences;
    final colors = Theme.of(context).colorScheme;
    final label = TextStyle(fontSize: 14, color: colors.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _section(context, tr('弹幕屏蔽')),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('屏蔽弹幕')),
          subtitle: Text(tr('隐藏含屏蔽词的弹幕，关闭后保留屏蔽词')),
          value: preferences.danmakuBlockEnabled,
          onChanged: (value) => _apply(
            () =>
                session?.setDanmakuBlockEnabled(value) ??
                _asyncSave(blockEnabled: value),
          ),
        ),
        Text(
          preferences.danmakuWords.isEmpty
              ? tr('添加屏蔽词后，含有这些词的弹幕将不再显示。')
              : tr('已设置 {0} 个屏蔽词', [preferences.danmakuWords.length]),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, height: 1.4, color: label.color),
        ),
        if (session != null && preferences.danmakuWords.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              tr('当前已加载的弹幕中，屏蔽了 {0} 条', [session!.danmaku.blockedCount]),
              style: TextStyle(fontSize: 13, color: label.color),
            ),
          ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: FocusRing(
            radius: 20,
            child: OutlinedButton.icon(
              onPressed: () => _editWords(context),
              icon: const Icon(Icons.filter_alt_outlined, size: 18),
              label: Text(tr('管理屏蔽词')),
            ),
          ),
        ),
        _section(context, tr('外观')),
        _scaleTile(),
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (index, color) in danmakuColors.indexed)
                ChoiceChip(
                  avatar: CircleAvatar(backgroundColor: Color(color)),
                  label: Text(_colorLabels[index]),
                  selected: preferences.danmakuColor == color,
                  showCheckmark: false,
                  shape: const StadiumBorder(),
                  onSelected: (_) => _apply(
                    () =>
                        session?.setDanmakuColor(color) ??
                        _asyncSave(color: color),
                  ),
                ),
            ],
          ),
        ),
        _opacityTile(),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('加粗')),
          value: preferences.danmakuBold,
          onChanged: (value) => _apply(
            () => session?.setDanmakuBold(value) ?? _asyncSave(bold: value),
          ),
        ),
        _strokeTile(),
        _shadowTile(),
        _section(context, tr('滚动')),
        _speedTile(),
        _section(context, tr('合并重复')),
        Text(
          preferences.danmakuMerge == DanmakuMerge.off
              ? tr('每条弹幕单独滚动')
              : tr('相近时间的相同弹幕合为一条并计数'),
          style: TextStyle(fontSize: 13, height: 1.4, color: label.color),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final merge in DanmakuMerge.values)
                ChoiceChip(
                  label: Text(merge.label),
                  selected: preferences.danmakuMerge == merge,
                  showCheckmark: false,
                  shape: const StadiumBorder(),
                  onSelected: (_) => _apply(
                    () =>
                        session?.setDanmakuMerge(merge) ??
                        _asyncSave(merge: merge),
                  ),
                ),
            ],
          ),
        ),
        _section(context, tr('显示区域')),
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final coverage in DanmakuCoverage.values)
                ChoiceChip(
                  label: Text(coverage.label),
                  selected: preferences.danmakuCoverage == coverage,
                  showCheckmark: false,
                  shape: const StadiumBorder(),
                  onSelected: (_) => _apply(
                    () =>
                        session?.setDanmakuCoverage(coverage) ??
                        _asyncSave(coverage: coverage),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _section(BuildContext context, String title) => Padding(
    padding: EdgeInsets.fromLTRB(0, dense ? 18 : 24, 0, 8),
    child: Text(
      title,
      style: Theme.of(
        context,
      ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
    ),
  );
}

class _WordsDialog extends StatefulWidget {
  const _WordsDialog({required this.initial});
  final List<String> initial;

  @override
  State<_WordsDialog> createState() => _WordsDialogState();
}

class _WordsDialogState extends State<_WordsDialog> {
  late final _controller = TextEditingController();
  late List<String> _words = [...widget.initial];
  String? _error;
  final _wordsScrollController = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    _wordsScrollController.dispose();
    super.dispose();
  }

  void _add() {
    final word = _controller.text.trim();
    if (word.isEmpty) return;
    if (word.length > danmakuWordLength) {
      setState(() => _error = tr('单个屏蔽词最多 {0} 个字', [danmakuWordLength]));
      return;
    }
    final key = normalizedSearchText(word);
    if (key.isEmpty) {
      setState(() => _error = tr('只有标点或空格的词无法匹配弹幕'));
      return;
    }
    if (_words.any((entry) => normalizedSearchText(entry) == key)) {
      setState(() => _error = tr('这个词已经在列表里了'));
      return;
    }
    setState(() {
      _words = [..._words, word];
      _error = null;
    });
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      final dark = colors.brightness == Brightness.dark;
      final border = SmoothInputBorder(
        radius: 9,
        borderSide: BorderSide(color: desktopSettingsBorderColor(colors)),
      );
      return DesktopSettingsDialogFrame(
        title: tr('弹幕屏蔽词'),
        maxWidth: 440,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            Row(
              spacing: 8,
              children: [
                Expanded(
                  child: SizedBox(
                    height: 36,
                    child: TextField(
                      controller: _controller,
                      maxLength: danmakuWordLength,
                      onSubmitted: (_) => _add(),
                      style: const TextStyle(fontSize: 13.5),
                      decoration: InputDecoration(
                        hintText: tr('输入要屏蔽的词'),
                        hintStyle: TextStyle(
                          fontSize: 13.5,
                          color: colors.onSurfaceVariant,
                        ),
                        counterText: '',
                        isDense: true,
                        filled: true,
                        fillColor: dark
                            ? Colors.black.withValues(alpha: .22)
                            : Colors.white,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        enabledBorder: border,
                        focusedBorder: SmoothInputBorder(
                          radius: 9,
                          borderSide: BorderSide(
                            color: colors.primary.withValues(alpha: .7),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                DesktopDialogButton(
                  label: tr('添加'),
                  tone: DesktopDialogButtonTone.primary,
                  onPressed: _add,
                ),
              ],
            ),
            Text(
              tr('屏蔽词 {0} 条', [_words.length]),
              style: TextStyle(fontSize: 12.5, color: colors.onSurfaceVariant),
            ),
            if (_error case final error?)
              Text(
                error,
                style: TextStyle(fontSize: 12.5, color: colors.error),
              ),
            if (_words.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  tr('还没有屏蔽词'),
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              )
            else
              SizedBox(
                height: (_words.length * 40).clamp(40, 240).toDouble(),
                child: Container(
                  decoration: ShapeDecoration(
                    color: desktopSettingsCardColor(colors),
                    shape: smoothShape(
                      10,
                      side: BorderSide(
                        color: desktopSettingsBorderColor(colors),
                      ),
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Scrollbar(
                    controller: _wordsScrollController,
                    thumbVisibility: true,
                    child: ListView.separated(
                      controller: _wordsScrollController,
                      primary: false,
                      itemCount: _words.length,
                      separatorBuilder: (_, _) => Divider(
                        height: 1,
                        indent: 12,
                        endIndent: 12,
                        color: desktopSettingsDividerColor(colors),
                      ),
                      itemBuilder: (context, index) {
                        final word = _words[index];
                        return SizedBox(
                          height: 40,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 12, right: 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Tooltip(
                                    message: word,
                                    child: Text(
                                      word,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 13.5),
                                    ),
                                  ),
                                ),
                                DesktopToolbarButton(
                                  horizontalPadding: 0,
                                  color: colors.onSurfaceVariant,
                                  onPressed: () => setState(
                                    () => _words = [
                                      for (final entry in _words)
                                        if (entry != word) entry,
                                    ],
                                  ),
                                  child: const Icon(
                                    Icons.close_rounded,
                                    size: 16,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
          ],
        ),
        actions: [
          DesktopDialogButton(
            label: tr('取消'),
            onPressed: () => Navigator.pop(context),
          ),
          DesktopDialogButton(
            label: tr('保存'),
            tone: DesktopDialogButtonTone.primary,
            onPressed: () => Navigator.pop(context, _words),
          ),
        ],
      );
    }
    return AlertDialog(
      title: Text(tr('弹幕屏蔽词')),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: FormTextField(
                      controller: _controller,
                      maxLength: danmakuWordLength,
                      decoration: InputDecoration(
                        hintText: tr('输入要屏蔽的词'),
                        counterText: '',
                      ),
                      onSubmitted: (_) => _add(),
                    ),
                  ),
                  FilledButton(onPressed: _add, child: Text(tr('添加'))),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                tr('屏蔽词 {0} 条', [_words.length]),
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    error,
                    style: TextStyle(fontSize: 13, color: colors.error),
                  ),
                ),
              if (_words.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    tr('还没有屏蔽词'),
                    style: TextStyle(color: colors.onSurfaceVariant),
                  ),
                )
              else
                SizedBox(
                  height: (_words.length * 48).clamp(48, 288).toDouble(),
                  child: Container(
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Scrollbar(
                      controller: _wordsScrollController,
                      thumbVisibility: true,
                      child: ListView.builder(
                        controller: _wordsScrollController,
                        primary: false,
                        itemCount: _words.length,
                        itemExtent: 48,
                        itemBuilder: (context, index) {
                          final word = _words[index];
                          return Padding(
                            padding: const EdgeInsets.only(left: 12, right: 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Tooltip(
                                    message: word,
                                    child: Text(
                                      word,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: tr('删除屏蔽词'),
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 20,
                                  ),
                                  onPressed: () => setState(
                                    () => _words = [
                                      for (final entry in _words)
                                        if (entry != word) entry,
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: () => Navigator.pop(context, _words),
            child: Text(tr('保存')),
          ),
        ),
      ],
    );
  }
}

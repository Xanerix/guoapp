import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_build.dart';
import '../../app_device.dart';
import '../../app_language.dart';
import '../../app_update.dart';
import '../../core_bridge.dart';
import '../../download_preferences.dart';
import '../../local_store.dart';
import '../../media_controls.dart';
import '../../mini_edge_snap.dart';
import '../../models.dart';
import '../../native_messages.dart';
import '../../playback_preferences.dart';
import '../../resource_settings.dart';
import '../../resource_settings_editor.dart';
import '../../window_on_top.dart';
import '../app_scope.dart';
import '../player/danmaku_settings.dart';
import '../player/playback_speed_slider.dart';
import '../theme/app_theme.dart';
import '../update_prompt.dart';
import '../users/users_view.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/slider_tile.dart';
import 'appearance_settings.dart';
import 'backup_actions.dart';
import 'boss_key_tile.dart';
import 'data_card.dart';
import 'diary_view.dart';
import 'settings_rows.dart';
import 'player_bindings_settings.dart';
import 'storage_view.dart';
import 'webdav_card.dart';

enum SettingsGroup {
  appearance('外观', Icons.palette_outlined, Icons.palette_rounded),
  playback('播放', Icons.play_arrow_rounded),
  danmaku('弹幕', Icons.subtitles_outlined, Icons.subtitles_rounded),
  bindings('控制', Icons.keyboard_outlined, Icons.keyboard_rounded),
  privacy('隐私', Icons.shield_outlined, Icons.shield_rounded),
  download('下载', Icons.download_rounded),
  network('网络', Icons.language_rounded),
  data('数据', Icons.storage_rounded),
  users('用户', Icons.manage_accounts_outlined, Icons.manage_accounts_rounded),
  about('关于', Icons.info_outline_rounded, Icons.info_rounded);

  const SettingsGroup(this._label, this.icon, [this.selectedIcon]);
  final String _label;
  String get label => tr(_label);
  final IconData icon;
  final IconData? selectedIcon;

  bool visibleFor({required bool television}) => switch (this) {
    bindings => desktopPlatform && !television,
    _ => true,
  };
}

typedef OpenSubpage = void Function(String title, WidgetBuilder body);

String get adminOnly => tr('需要管理员');
String get _noDownload => tr('当前用户没有下载权限');
Map<String, String> get _proxyModes => {
  'auto': tr('自动'),
  'direct': tr('直连'),
  'manual': tr('手动代理'),
};
Map<String, String> get _sourceProxyModes => {
  'follow': tr('跟随全局'),
  ..._proxyModes,
};
const _counts = {1: '1', 2: '2', 3: '3', 4: '4', 5: '5', 6: '6'};
Map<AndroidPlayerEngine, String> get _androidEngines => {
  AndroidPlayerEngine.exoplayer: tr('ExoPlayer（默认）'),
  AndroidPlayerEngine.mpv: tr('mpv（兼容）'),
};
Map<TelevisionDecoder, String> get _exoDecoders => {
  TelevisionDecoder.optimized: tr('默认（硬解优先）'),
  TelevisionDecoder.software: tr('软解（兼容）'),
};
Map<TelevisionDecoder, String> get _decoders => {
  TelevisionDecoder.optimized: tr('默认'),
  TelevisionDecoder.hardware: tr('硬解（兼容）'),
  TelevisionDecoder.software: tr('软解（兼容）'),
};
Map<TelevisionDecoder, String> get _iosDecoders => {
  ..._decoders,
  TelevisionDecoder.hardwareDirect: tr('硬解（直通）'),
};
Map<TelevisionDecoder, String> get _androidDecoders => {
  ..._decoders,
  TelevisionDecoder.hardwareDirect: tr('硬解（直通）'),
};
List<List<(String, String)>> get _links => [
  [
    (tr('GitHub · 重建版'), const String.fromEnvironment('PROJECT_URL')),
    (tr('GitHub · 原作者'), 'https://github.com/fish2018'),
  ],
  [
    (tr('Telegram · 交流群组'), const String.fromEnvironment('TELEGRAM_GROUP_URL')),
    (
      tr('Telegram · 更新频道'),
      const String.fromEnvironment('TELEGRAM_CHANNEL_URL'),
    ),
  ],
  [(tr('感谢赞助 · mnyyds'), 'https://github.com/mnyyds')],
];

class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.group,
    required this.store,
    required this.editor,
    required this.open,
  });
  final SettingsGroup group;
  final LocalStore store;
  final ResourceSettingsEditor editor;
  final OpenSubpage open;

  Future<void> _saveResource(BuildContext context, ResourceSettings settings) =>
      saveSetting(context, () => editor.save(settings));

  @override
  Widget build(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    return ListenableBuilder(
      listenable: Listenable.merge([store, editor]),
      builder: (context, _) {
        if (group == SettingsGroup.appearance) {
          return AppearanceSettings(store: store);
        }
        if (group == SettingsGroup.users) {
          return UsersView(store: store, open: open);
        }
        final children = switch (group) {
          SettingsGroup.playback => _playback(context),
          SettingsGroup.danmaku => _danmaku(context),
          SettingsGroup.bindings => [
            if (desktop) SettingsGroupHeader(tr('快捷键与鼠标'), first: true),
            PlayerBindingsSettings(store: store, startWave: desktop ? 1 : 0),
          ],
          SettingsGroup.privacy => _privacy(context),
          SettingsGroup.download => _download(context),
          SettingsGroup.network => _network(context),
          SettingsGroup.data => _data(context),
          SettingsGroup.about => _about(context),
          SettingsGroup.appearance || SettingsGroup.users => const <Widget>[],
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: desktop ? 10 : 12,
          children: [
            for (final (index, child) in children.indexed)
              if (child is PlayerBindingsSettings)
                child
              else
                StaggerWave(wave: index, child: child),
          ],
        );
      },
    );
  }

  Widget? _editorError() => switch (editor.error) {
    final error? => SettingsTile(
      title: tr('无法读取网络与下载设置'),
      subtitle: error,
      trailing: const Icon(Icons.refresh_rounded),
      onTap: editor.load,
    ),
    null => null,
  };

  List<Widget> _danmaku(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final preferences = store.playbackPreferences;
    void savePreferences(PlaybackPreferences next) =>
        saveSetting(context, () => store.setPlaybackPreferences(next));
    if (!desktop) {
      return [
        SettingsCard(
          children: [
            SwitchTile(
              title: tr('显示弹幕'),
              value: preferences.danmaku,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(danmaku: value)),
            ),
          ],
        ),
        SettingsCard(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: DanmakuSettings(
                preferences: preferences,
                save: savePreferences,
              ),
            ),
          ],
        ),
      ];
    }
    const sliderPadding = EdgeInsets.fromLTRB(18, 12, 18, 6);
    final colorNames = [tr('白色'), tr('黄色'), tr('青色'), tr('粉色'), tr('绿色')];
    return [
      SettingsGroupHeader(tr('弹幕'), first: true),
      SettingsCard(
        children: [
          SwitchTile(
            title: tr('显示弹幕'),
            subtitle: tr('播放视频时在画面上叠加弹幕'),
            value: preferences.danmaku,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(danmaku: value)),
          ),
        ],
      ),
      SettingsGroupHeader(tr('弹幕屏蔽')),
      SettingsCard(
        children: [
          SwitchTile(
            title: tr('屏蔽弹幕'),
            subtitle: tr('隐藏含屏蔽词的弹幕，关闭后保留屏蔽词'),
            value: preferences.danmakuBlockEnabled,
            onChanged: (value) => savePreferences(
              preferences.copyWith(danmakuBlockEnabled: value),
            ),
          ),
          SettingsTile(
            title: tr('管理屏蔽词'),
            subtitle: preferences.danmakuWords.isEmpty
                ? tr('添加屏蔽词后，含有这些词的弹幕将不再显示')
                : tr('已设置 {0} 个屏蔽词', [preferences.danmakuWords.length]),
            value: preferences.danmakuWords.isEmpty
                ? tr('未设置')
                : '${preferences.danmakuWords.length}',
            onTap: () async {
              final words = await showDanmakuWordsDialog(
                context,
                preferences.danmakuWords,
              );
              if (words != null) {
                savePreferences(preferences.copyWith(danmakuWords: words));
              }
            },
          ),
        ],
      ),
      SettingsGroupHeader(tr('弹幕外观')),
      SettingsCard(
        children: [
          SliderTile(
            padding: sliderPadding,
            title: tr('字号'),
            value: preferences.danmakuScale,
            min: danmakuScaleMin,
            max: danmakuScaleMax,
            divisions: 14,
            label: (value) => '${(value * 100).round()}%',
            onChanged: (value) =>
                savePreferences(preferences.copyWith(danmakuScale: value)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
            child: Row(
              spacing: 12,
              children: [
                Expanded(
                  child: Text(
                    tr('弹幕颜色'),
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                for (final (index, color) in danmakuColors.indexed)
                  _DanmakuColorDot(
                    label: colorNames[index],
                    color: Color(color),
                    selected: preferences.danmakuColor == color,
                    onTap: () => savePreferences(
                      preferences.copyWith(danmakuColor: color),
                    ),
                  ),
              ],
            ),
          ),
          SliderTile(
            padding: sliderPadding,
            title: tr('透明度'),
            value: preferences.danmakuOpacity,
            min: .1,
            max: 1,
            divisions: 18,
            label: (value) => '${(value * 100).round()}%',
            onChanged: (value) =>
                savePreferences(preferences.copyWith(danmakuOpacity: value)),
          ),
          SwitchTile(
            title: tr('加粗'),
            value: preferences.danmakuBold,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(danmakuBold: value)),
          ),
          SliderTile(
            padding: sliderPadding,
            title: tr('描边'),
            value: preferences.danmakuStroke,
            min: danmakuStrokeMin,
            max: danmakuStrokeMax,
            divisions: 12,
            label: (value) => value == 0 ? tr('关闭') : value.toStringAsFixed(1),
            onChanged: (value) =>
                savePreferences(preferences.copyWith(danmakuStroke: value)),
          ),
          SliderTile(
            padding: sliderPadding,
            title: tr('阴影'),
            value: preferences.danmakuShadow,
            min: danmakuShadowMin,
            max: danmakuShadowMax,
            divisions: 12,
            label: (value) => value == 0 ? tr('关闭') : value.toStringAsFixed(1),
            onChanged: (value) =>
                savePreferences(preferences.copyWith(danmakuShadow: value)),
          ),
        ],
      ),
      SettingsGroupHeader(tr('滚动与显示')),
      SettingsCard(
        children: [
          SliderTile(
            padding: sliderPadding,
            title: tr('滚动速度'),
            value: preferences.danmakuSpeed,
            min: danmakuSpeedMin,
            max: danmakuSpeedMax,
            divisions: 15,
            label: (value) => '${value.toStringAsFixed(1)}x',
            onChanged: (value) =>
                savePreferences(preferences.copyWith(danmakuSpeed: value)),
          ),
          ValueTile<DanmakuMerge>(
            title: tr('合并重复'),
            subtitle: preferences.danmakuMerge == DanmakuMerge.off
                ? tr('每条弹幕单独滚动')
                : tr('相近时间的相同弹幕合为一条并计数'),
            options: {for (final m in DanmakuMerge.values) m: m.label},
            value: preferences.danmakuMerge,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(danmakuMerge: value)),
          ),
          ValueTile<DanmakuCoverage>(
            title: tr('显示区域'),
            options: {for (final c in DanmakuCoverage.values) c: c.label},
            value: preferences.danmakuCoverage,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(danmakuCoverage: value)),
          ),
        ],
      ),
    ];
  }

  static const _customCache = -1;
  static const _cachePresets = [256, 512, 1024, 2048, 5120, 10240];

  String _cacheLabel(int mib) =>
      mib % 1024 == 0 ? '${mib ~/ 1024} GB' : '$mib MB';

  Future<void> _setCacheLimit(BuildContext context, int choice) async {
    if (!context.mounted) return;
    int? limit = choice;
    if (choice == _customCache) {
      final current = editor.settings?.playbackCacheMiB;
      if (current == null) return;
      Widget dialog(BuildContext context) =>
          _CacheLimitDialog(current: current);
      limit = AppScope.formFactorOf(context) == FormFactor.window
          ? await showDesktopDialog<int>(context, builder: dialog)
          : await showDialog<int>(context: context, builder: dialog);
    }
    if (!context.mounted || limit == null) return;
    final settings = editor.settings;
    if (settings == null || settings.playbackCacheMiB == limit) return;
    await _saveResource(context, settings.copyWith(playbackCacheMiB: limit));
  }

  List<Widget> _playback(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final preferences = store.playbackPreferences;
    final television = AppScope.of(context).television;
    final canChooseOutput = preferences.androidEngine.supportsVideoOutput(
      preferences.televisionDecoder,
    );
    final admin = store.profile.admin;
    final resource = editor.settings;
    final editable = resource != null && !editor.saving;
    void savePreferences(PlaybackPreferences next) =>
        saveSetting(context, () => store.setPlaybackPreferences(next));
    return [
      if (desktop) SettingsGroupHeader(tr('播放'), first: true),
      SettingsCard(
        children: [
          if (television)
            ValueTile<double>(
              title: tr('默认倍速'),
              options: {
                for (final speed in playbackSpeedOptions(preferences.speed))
                  speed: '${speed}x',
              },
              value: preferences.speed,
              onChanged: (speed) =>
                  savePreferences(preferences.copyWith(speed: speed)),
            )
          else
            Padding(
              padding: EdgeInsets.fromLTRB(
                desktop ? 18 : 16,
                12,
                desktop ? 18 : 16,
                desktop ? 8 : 4,
              ),
              child: PlaybackSpeedSlider(
                title: tr('默认倍速'),
                speed: preferences.speed,
                onCommit: (speed) => saveSetting(
                  context,
                  () => store.setPlaybackPreferences(
                    store.playbackPreferences.copyWith(speed: speed),
                  ),
                ),
              ),
            ),
          ValueTile<double>(
            title: tr('长按倍速'),
            subtitle: tr('按住画面或方向键时的临时倍速'),
            options: {for (final speed in boostSpeeds) speed: '${speed}x'},
            value: preferences.boostSpeed,
            onChanged: (speed) =>
                savePreferences(preferences.copyWith(boostSpeed: speed)),
          ),
          ValueTile<int>(
            title: tr('默认清晰度'),
            subtitle: tr('不可用时自动使用源站画质'),
            options: {
              for (final quality in {
                ...DownloadPreferences.qualities,
                preferences.quality,
              }.toList()..sort((a, b) => b - a))
                quality: quality == 0 ? tr('自动（优先高清）') : '${quality}P',
            },
            value: preferences.quality,
            onChanged: (quality) =>
                savePreferences(preferences.copyWith(quality: quality)),
          ),
          ValueTile<VideoFit>(
            title: tr('默认画面比例'),
            options: {for (final fit in VideoFit.values) fit: fit.label},
            value: preferences.videoFit,
            onChanged: (fit) =>
                savePreferences(preferences.copyWith(videoFit: fit)),
          ),
        ],
      ),
      if (desktop) SettingsGroupHeader(tr('解码与连播')),
      SettingsCard(
        children: [
          if (Platform.isAndroid)
            ValueTile<AndroidPlayerEngine>(
              title: tr('播放内核'),
              subtitle: tr('失败自动回退 mpv，下次播放生效'),
              options: _androidEngines,
              value: preferences.androidEngine,
              onChanged: (engine) =>
                  savePreferences(preferences.copyWith(androidEngine: engine)),
            ),
          ValueTile<TelevisionDecoder>(
            title: tr('解码方式'),
            subtitle: Platform.isIOS
                ? tr('默认和硬解直通支持画中画，下次播放生效')
                : Platform.isAndroid &&
                      preferences.androidEngine == AndroidPlayerEngine.exoplayer
                ? tr('硬解失败自动回退软解，下次播放生效')
                : tr('黑屏或卡顿时可换兼容模式，下次播放生效'),
            options: Platform.isAndroid
                ? (preferences.androidEngine == AndroidPlayerEngine.exoplayer
                      ? _exoDecoders
                      : _androidDecoders)
                : Platform.isIOS
                ? _iosDecoders
                : _decoders,
            value:
                Platform.isAndroid &&
                    preferences.androidEngine ==
                        AndroidPlayerEngine.exoplayer &&
                    preferences.televisionDecoder != TelevisionDecoder.software
                ? TelevisionDecoder.optimized
                : preferences.televisionDecoder,
            onChanged: (decoder) => savePreferences(
              preferences.copyWith(televisionDecoder: decoder),
            ),
          ),
          if (Platform.isAndroid) ...[
            ValueTile<AndroidVideoOutput>(
              title: tr('视频输出方式'),
              subtitle: canChooseOutput
                  ? tr('有绿边可选「兼容」，下次播放生效')
                  : tr('仅支持 ExoPlayer 硬解优先或 mpv 硬解直通'),
              options: {
                AndroidVideoOutput.auto: tr('自动'),
                AndroidVideoOutput.standard: tr('标准'),
                AndroidVideoOutput.compatible: tr('兼容'),
              },
              value: store.androidVideoOutput,
              onChanged: canChooseOutput
                  ? (value) => saveSetting(
                      context,
                      () => store.setAndroidVideoOutput(value),
                    )
                  : null,
            ),
            const _RenderingTile(),
            SwitchTile(
              title: tr('持续刷新界面'),
              subtitle: tr('部分车机点击或滑动后画面不更新时可开启，可能增加功耗'),
              value: store.frameKeepAlive,
              onChanged: (value) =>
                  saveSetting(context, () => store.setFrameKeepAlive(value)),
            ),
          ],
          SwitchTile(
            title: tr('自动播放下一集'),
            subtitle: tr('本集播完后自动连播下一集'),
            value: preferences.autoAdvance,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(autoAdvance: value)),
          ),
          SwitchTile(
            title: tr('预加载下一集'),
            subtitle: tr('播放中提前解析并缓冲下一集'),
            value: preferences.preload,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(preload: value)),
          ),
          if (!Platform.isAndroid ||
              preferences.androidEngine == AndroidPlayerEngine.mpv)
            SwitchTile(
              title: tr('预开下一集'),
              subtitle: preferences.preload
                  ? tr('提前就绪下一集，切集更快')
                  : tr('需先开启预加载下一集'),
              value:
                  preferences.preload &&
                  preferences.preopens(television: television),
              onChanged: preferences.preload
                  ? (value) =>
                        savePreferences(preferences.copyWith(preopen: value))
                  : null,
            ),
          ?_editorError(),
          ValueTile<int>(
            title: tr('视频缓存上限'),
            subtitle: admin ? tr('回看时减少重复加载，关闭会清空本机视频缓存') : adminOnly,
            options: {
              0: tr('关闭'),
              for (final mib in _cachePresets) mib: _cacheLabel(mib),
              if (resource?.playbackCacheMiB case final mib?
                  when mib > 0 && !_cachePresets.contains(mib))
                mib: _cacheLabel(mib),
              _customCache: tr('自定义'),
            },
            value: resource?.playbackCacheMiB,
            onChanged: editable
                ? (value) => _setCacheLimit(context, value)
                : null,
          ),
          SwitchTile(
            title: tr('过滤 HLS 广告'),
            subtitle: admin ? tr('跳过插播广告切片，缺段时可关闭') : adminOnly,
            value: resource?.filterHlsAds ?? true,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    resource.copyWith(filterHlsAds: value),
                  )
                : null,
          ),
          if (!television)
            SwitchTile(
              title: tr('横屏视频竖屏看'),
              subtitle: AppScope.formFactorOf(context) == FormFactor.window
                  ? tr('竖长窗口居中播放，滚轮切集')
                  : tr('竖屏居中播放，上下滑切集'),
              value: preferences.portraitStyleForWide,
              onChanged: (value) => savePreferences(
                preferences.copyWith(portraitStyleForWide: value),
              ),
            ),
          if (!television)
            SwitchTile(
              title: tr('点开剧集直接播放'),
              subtitle: tr('跳过详情页直接播放'),
              value: preferences.directPlay,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(directPlay: value)),
            ),
        ],
      ),
      if ((Platform.isAndroid || Platform.isIOS) && !television)
        SettingsCard(
          children: [
            SwitchTile(
              title: tr('双击快退/快进'),
              subtitle: tr('左快退右快进，关闭时双击暂停'),
              value: preferences.doubleTapSeek,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(doubleTapSeek: value)),
            ),
            SwitchTile(
              title: tr('滑动调节亮度/音量'),
              subtitle: tr('左侧上下滑调亮度，右侧调音量，竖屏中间切集'),
              value: preferences.swipeLevels,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(swipeLevels: value)),
            ),
            SwitchTile(
              title: tr('横屏上下滑动切换剧集'),
              subtitle: preferences.swipeLevels
                  ? tr('需先关闭滑动调节亮度/音量')
                  : tr('横屏全屏时上下滑切集'),
              value: preferences.swipeEpisodes,
              onChanged: preferences.swipeLevels
                  ? null
                  : (value) => savePreferences(
                      preferences.copyWith(swipeEpisodes: value),
                    ),
            ),
            SwitchTile(
              title: tr('竖屏自动隐藏播控'),
              subtitle: tr('播放几秒后自动隐藏，点击恢复'),
              value: preferences.autoHideControls,
              onChanged: (value) => savePreferences(
                preferences.copyWith(autoHideControls: value),
              ),
            ),
            SwitchTile(
              title: tr('状态栏跟随播控隐藏'),
              subtitle: preferences.autoHideControls
                  ? tr('播控隐藏时收起状态栏与导航栏')
                  : tr('需先开启竖屏自动隐藏播控'),
              value: preferences.hideSystemBars,
              onChanged: preferences.autoHideControls
                  ? (value) => savePreferences(
                      preferences.copyWith(hideSystemBars: value),
                    )
                  : null,
            ),
            SwitchTile(
              title: tr('横屏底部进度线'),
              subtitle: tr('全屏隐藏播控后保留细进度条'),
              value: preferences.progressLine,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(progressLine: value)),
            ),
          ],
        ),
      if (desktop) SettingsGroupHeader(tr('画面信息')),
      SettingsCard(
        children: [
          SwitchTile(
            title: tr('全屏显示时间'),
            value: preferences.showClock,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(showClock: value)),
          ),
          SwitchTile(
            title: tr('全屏显示网速'),
            value: preferences.showNetworkSpeed,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(showNetworkSpeed: value)),
          ),
        ],
      ),
      if (MediaControls.backgroundToggleSupported || !television) ...[
        if (desktop) SettingsGroupHeader(tr('后台播放')),
        SettingsCard(
          children: [
            if (MediaControls.backgroundToggleSupported)
              SwitchTile(
                title: tr('后台播放'),
                subtitle: Platform.isAndroid || Platform.isIOS
                    ? tr('退回桌面或锁屏后继续播放')
                    : tr('最小化后继续播放'),
                value: preferences.backgroundPlayback,
                onChanged: (value) => savePreferences(
                  preferences.copyWith(backgroundPlayback: value),
                ),
              ),
            if (!television)
              SwitchTile(
                title: tr('退出后继续播放'),
                subtitle: tr('返回主页时在底栏继续播音'),
                value: preferences.keepPlayingOnExit,
                onChanged: (value) => savePreferences(
                  preferences.copyWith(keepPlayingOnExit: value),
                ),
              ),
          ],
        ),
      ],
      if ((Platform.isAndroid || Platform.isIOS) && !television)
        SettingsCard(
          children: [
            SwitchTile(
              title: tr('自动画中画'),
              subtitle: tr('退回桌面时自动进入小窗'),
              value: preferences.autoPictureInPicture,
              onChanged: (value) => savePreferences(
                preferences.copyWith(autoPictureInPicture: value),
              ),
            ),
          ],
        ),
      if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) ...[
        if (desktop) SettingsGroupHeader(tr('窗口')),
        SettingsCard(
          children: [
            ValueListenableBuilder(
              valueListenable: windowOnTop,
              builder: (context, enabled, _) => SwitchTile(
                title: tr('窗口置顶'),
                subtitle: tr('始终显示在其他窗口上方'),
                value: enabled,
                onChanged: (value) =>
                    saveSetting(context, () => setWindowOnTop(value)),
              ),
            ),
            if (Platform.isWindows)
              ValueListenableBuilder(
                valueListenable: miniWindowOnTop,
                builder: (context, enabled, _) => SwitchTile(
                  title: tr('小窗置顶'),
                  subtitle: tr('进入小窗时自动置顶'),
                  value: enabled,
                  onChanged: (value) =>
                      saveSetting(context, () => setMiniWindowOnTop(value)),
                ),
              ),
          ],
        ),
      ],
    ];
  }

  List<Widget> _privacy(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final television = AppScope.of(context).television;
    return [
      if (desktop) SettingsGroupHeader(tr('无痕浏览'), first: true),
      SettingsCard(
        children: [
          ValueTile<String>(
            title: tr('无痕浏览'),
            subtitle: tr('不记录观看、搜索与缓存，退出后回到原站源'),
            options: incognitoBrowseModes,
            value: store.incognitoBrowse,
            onChanged: (value) =>
                saveSetting(context, () => store.setIncognitoBrowse(value)),
          ),
        ],
      ),
      if (!television) ...[
        if (desktop) SettingsGroupHeader(tr('封面模糊')),
        SettingsCard(
          children: [
            SwitchTile(
              title: tr('封面模糊按钮'),
              subtitle: tr('在发现页顶栏显示眼睛开关'),
              value: store.blurCoversButton,
              onChanged: (value) =>
                  saveSetting(context, () => store.setBlurCoversButton(value)),
            ),
            SwitchTile(
              title: tr('全局模糊封面'),
              subtitle: store.blurCoversButton
                  ? tr('关闭时仅模糊发现页')
                  : tr('需先开启封面模糊按钮'),
              value: store.blurCoversButton && store.blurAllCovers,
              onChanged: store.blurCoversButton
                  ? (value) => saveSetting(
                      context,
                      () => store.setBlurAllCovers(value),
                    )
                  : null,
            ),
            ValueTile<String>(
              title: tr('开屏自动模糊'),
              subtitle: store.blurCoversButton ? null : tr('需先开启封面模糊按钮'),
              options: coverBlurLaunchModes,
              value: store.blurCoversLaunch,
              onChanged: store.blurCoversButton
                  ? (value) => saveSetting(
                      context,
                      () => store.setBlurCoversLaunch(value),
                    )
                  : null,
            ),
          ],
        ),
      ],
      if (Platform.isWindows || Platform.isMacOS) ...[
        if (desktop) SettingsGroupHeader(tr('老板键与小窗')),
        SettingsCard(
          children: [
            const BossKeySwitchTile(),
            const BossKeyTile(),
            const BossKeyResumeTile(),
            if (Platform.isWindows)
              ValueListenableBuilder(
                valueListenable: miniEdgeSnap,
                builder: (context, enabled, _) => SwitchTile(
                  title: tr('小窗贴边隐藏'),
                  subtitle: tr('小窗拖至屏幕边缘自动收起'),
                  value: enabled,
                  onChanged: (value) =>
                      saveSetting(context, () => setMiniEdgeSnap(value)),
                ),
              ),
            if (Platform.isWindows)
              ListenableBuilder(
                listenable: Listenable.merge([miniEdgeSnap, miniEdgePause]),
                builder: (context, _) => SwitchTile(
                  title: tr('贴边自动暂停'),
                  subtitle: miniEdgeSnap.value
                      ? tr('收起时暂停，展开后继续')
                      : tr('需先开启小窗贴边隐藏'),
                  value: miniEdgePause.value,
                  onChanged: miniEdgeSnap.value
                      ? (value) =>
                            saveSetting(context, () => setMiniEdgePause(value))
                      : null,
                ),
              ),
          ],
        ),
      ],
    ];
  }

  List<Widget> _download(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final canDownload = store.canDownload;
    final admin = store.profile.admin;
    final preferences = store.downloadPreferences;
    final settings = editor.settings;
    final editable = settings != null && !editor.saving;
    void savePreferences(DownloadPreferences next) =>
        saveSetting(context, () => store.setDownloadPreferences(next));
    return [
      if (canDownload) ...[
        if (desktop) SettingsGroupHeader(tr('存储位置'), first: true),
        StorageView(store: store),
      ],
      if (desktop) SettingsGroupHeader(tr('下载偏好'), first: !canDownload),
      SettingsCard(
        children: [
          ValueTile<int>(
            title: tr('默认画质'),
            subtitle: canDownload ? tr('不可用时自动使用源站画质') : _noDownload,
            options: {
              for (final quality in DownloadPreferences.qualities)
                quality: quality == 0 ? tr('自动（优先高清）') : '${quality}P',
            },
            value: preferences.quality,
            onChanged: canDownload
                ? (quality) =>
                      savePreferences(preferences.copyWith(quality: quality))
                : null,
          ),
          SwitchTile(
            title: tr('默认包含 VIP 集'),
            subtitle: canDownload ? tr('VIP 集可能仅支持试看') : _noDownload,
            value: preferences.includeVip,
            onChanged: canDownload
                ? (value) =>
                      savePreferences(preferences.copyWith(includeVip: value))
                : null,
          ),
          SwitchTile(
            title: tr('同时缓存弹幕'),
            subtitle: canDownload ? tr('离线播放时优先使用缓存弹幕') : _noDownload,
            value: preferences.downloadDanmaku,
            onChanged: canDownload
                ? (value) => savePreferences(
                    preferences.copyWith(downloadDanmaku: value),
                  )
                : null,
          ),
        ],
      ),
      if (desktop) SettingsGroupHeader(tr('并发与目录')),
      SettingsCard(
        children: [
          ?_editorError(),
          ValueTile<int>(
            title: tr('同时下载数量'),
            subtitle: admin ? null : adminOnly,
            options: _counts,
            value: settings?.downloadConcurrency,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    settings.copyWith(downloadConcurrency: value),
                  )
                : null,
          ),
          ValueTile<int>(
            title: tr('同时处理任务数'),
            subtitle: admin ? tr('仅影响下载完成后的文件处理') : adminOnly,
            options: {
              for (var i = 1; i <= store.maxConversionConcurrency; i++) i: '$i',
            },
            value: store.conversionConcurrency,
            onChanged: admin
                ? (value) => saveSetting(
                    context,
                    () => store.setConversionConcurrency(value),
                  )
                : null,
          ),
          SwitchTile(
            title: tr('按站源分类保存'),
            subtitle: admin ? tr('新任务按站源分子目录保存') : adminOnly,
            value: settings?.downloadBySource ?? false,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    settings.copyWith(downloadBySource: value),
                  )
                : null,
          ),
        ],
      ),
      if (Platform.isAndroid)
        SettingsCard(
          children: [
            SwitchTile(
              title: tr('下载后自动导出'),
              subtitle: canDownload ? tr('导出到 Movies/剧名/，卸载后保留') : _noDownload,
              value: store.autoExport,
              onChanged: canDownload
                  ? (value) => _setAutoExport(context, value)
                  : null,
            ),
            SwitchTile(
              title: tr('自动导出后删副本'),
              subtitle: canDownload ? tr('删除后无法在应用内离线播放') : _noDownload,
              value: store.deleteAfterAutoExport,
              onChanged: canDownload
                  ? (value) => saveSetting(
                      context,
                      () => store.setDeleteAfterAutoExport(value),
                    )
                  : null,
            ),
            SwitchTile(
              title: tr('手动导出后删副本'),
              subtitle: canDownload ? tr('手动导出后清理应用内文件') : _noDownload,
              value: store.deleteAfterManualExport,
              onChanged: canDownload
                  ? (value) => saveSetting(
                      context,
                      () => store.setDeleteAfterManualExport(value),
                    )
                  : null,
            ),
          ],
        ),
      if (Platform.isIOS) _Note(tr('iOS 下载需保持前台运行，切到后台会暂停。')),
    ];
  }

  Future<void> _setAutoExport(BuildContext context, bool value) =>
      saveSetting(context, () async {
        if (value && !await AppDevice.requestVideoExport()) {
          throw AppFailure(tr('未获得存储权限，无法自动导出'));
        }
        await store.setAutoExport(value);
      });

  List<Widget> _data(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    return [
      if (desktop) SettingsGroupHeader(tr('云同步'), first: true),
      WebDavCard(store: store),
      if (desktop) SettingsGroupHeader(tr('本地备份')),
      _BackupCard(store: store),
      if (desktop) SettingsGroupHeader(tr('缓存与数据')),
      DataCard(store: store),
    ];
  }

  List<Widget> _network(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final admin = store.profile.admin;
    final settings = editor.settings;
    final editable = settings != null && !editor.saving;
    final mode = settings?.proxyMode;
    return [
      if (desktop) SettingsGroupHeader(tr('代理与并发'), first: true),
      if (settings != null && settings.warning.isNotEmpty)
        _Note(localizeNativeMessage(settings.warning)),
      SettingsCard(
        children: [
          ?_editorError(),
          ValueTile<String>(
            title: tr('连接方式'),
            subtitle: !admin
                ? adminOnly
                : switch (mode) {
                    'auto' when settings!.systemProxyStatus.isNotEmpty =>
                      localizeNativeMessage(settings.systemProxyStatus),
                    'auto' => tr('跟随系统代理，未配置时直连'),
                    _ => null,
                  },
            options: _proxyModes,
            value: mode,
            onChanged: editable
                ? (value) => value == 'manual'
                      ? _editProxy(context, settings)
                      : _saveResource(
                          context,
                          settings.copyWith(proxyMode: value),
                        )
                : null,
          ),
          if (mode == 'manual')
            SettingsTile(
              title: tr('代理地址'),
              subtitle: tr('支持 HTTP / HTTPS / SOCKS5，仅存本机'),
              value: settings!.proxyUrl.isEmpty ? tr('未设置') : tr('已设置'),
              enabled: editable,
              onTap: () => _editProxy(context, settings),
            ),
          ValueTile<int>(
            title: tr('目录并发数'),
            subtitle: admin ? tr('同时请求站源目录与更新的连接数') : adminOnly,
            options: _counts,
            value: settings?.catalogConcurrency,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    settings.copyWith(catalogConcurrency: value),
                  )
                : null,
          ),
        ],
      ),
      if (settings != null) ..._sourceProxies(context, settings, editable),
    ];
  }

  List<Widget> _sourceProxies(
    BuildContext context,
    ResourceSettings settings,
    bool editable,
  ) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final groups = <String, String>{
      for (final site in SourceSite.allValues) site.groupId: site.groupName,
    };
    if (groups.isEmpty) return const [];
    return [
      if (desktop)
        SettingsGroupHeader(tr('站源独立连接'))
      else
        _Note(tr('可为单个站源指定独立连接方式')),
      SettingsCard(
        children: [
          for (final MapEntry(key: group, value: name) in groups.entries) ...[
            ValueTile<String>(
              title: name,
              options: _sourceProxyModes,
              value: settings.sourceProxies[group]?.mode ?? 'follow',
              onChanged: editable
                  ? (value) => switch (value) {
                      'manual' => _editSourceProxy(context, settings, group),
                      'follow' => _saveResource(
                        context,
                        settings.withSourceProxy(group, null),
                      ),
                      _ => _saveResource(
                        context,
                        settings.withSourceProxy(group, SourceProxy(value)),
                      ),
                    }
                  : null,
            ),
            if (settings.sourceProxies[group]?.mode == 'manual')
              SettingsTile(
                title: tr('{0} · 代理地址', [name]),
                value: tr('已设置'),
                enabled: editable,
                onTap: () => _editSourceProxy(context, settings, group),
              ),
          ],
        ],
      ),
    ];
  }

  Future<void> _editSourceProxy(
    BuildContext context,
    ResourceSettings settings,
    String group,
  ) async {
    final initial = settings.sourceProxies[group]?.url ?? '';
    final address = AppScope.formFactorOf(context) == FormFactor.window
        ? await showDesktopDialog<String>(
            context,
            builder: (_) => _ProxyDialog(initial: initial),
          )
        : await showDialog<String>(
            context: context,
            builder: (_) => _ProxyDialog(initial: initial),
          );
    if (address == null || !context.mounted) return;
    await _saveResource(
      context,
      settings.withSourceProxy(group, SourceProxy('manual', address)),
    );
  }

  Future<void> _editProxy(
    BuildContext context,
    ResourceSettings settings,
  ) async {
    final address = AppScope.formFactorOf(context) == FormFactor.window
        ? await showDesktopDialog<String>(
            context,
            builder: (_) => _ProxyDialog(initial: settings.proxyUrl),
          )
        : await showDialog<String>(
            context: context,
            builder: (_) => _ProxyDialog(initial: settings.proxyUrl),
          );
    if (address == null || !context.mounted) return;
    await _saveResource(
      context,
      settings.copyWith(proxyMode: 'manual', proxyUrl: address),
    );
  }

  List<Widget> _about(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final version = formatDisplayVersion(AppScope.of(context).version);
    final visibleLinks = [
      for (final links in _links)
        if (links.any((link) => link.$2.isNotEmpty)) links,
    ];
    return [
      if (desktop) SettingsGroupHeader(tr('应用信息'), first: true),
      SettingsCard(
        children: [
          SettingsTile(
            title: appName,
            value: version.isEmpty ? tr('版本未知') : tr('版本 {0}', [version]),
          ),
          const _UpdateCheckTile(),
          SwitchTile(
            title: tr('启动时检查更新'),
            value: store.checkUpdates,
            onChanged: (value) =>
                saveSetting(context, () => store.setCheckUpdates(value)),
          ),
          SwitchTile(
            title: tr('匿名使用统计'),
            subtitle: tr('仅上报匿名编号、版本与平台'),
            value: store.shareUsage,
            onChanged: (value) =>
                saveSetting(context, () => store.setShareUsage(value)),
          ),
        ],
      ),
      if (desktop) SettingsGroupHeader(tr('调试')),
      SettingsCard(
        children: [
          SettingsTile(
            title: tr('应用日志'),
            subtitle: tr('查看、筛选和导出运行与播放日志'),
            onTap: () => open(tr('应用日志'), (_) => const DiaryView()),
          ),
        ],
      ),
      if (desktop && visibleLinks.isNotEmpty) SettingsGroupHeader(tr('相关链接')),
      for (final links in visibleLinks)
        SettingsCard(
          children: [
            for (final (title, url) in links)
              if (url.isNotEmpty)
                SettingsTile(
                  title: title,
                  subtitle: url.replaceFirst('https://', ''),
                  onTap: () => _openLink(context, url),
                ),
          ],
        ),
    ];
  }

  Future<void> _openLink(BuildContext context, String url) async {
    final opened = await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    ).catchError((_) => false);
    if (opened) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('无法打开浏览器，链接已复制'))));
    }
  }
}

class _UpdateCheckTile extends StatefulWidget {
  const _UpdateCheckTile();

  @override
  State<_UpdateCheckTile> createState() => _UpdateCheckTileState();
}

class _UpdateCheckTileState extends State<_UpdateCheckTile> {
  var _busy = false;

  Future<void> _check() async {
    setState(() => _busy = true);
    try {
      await checkUpdateManually(context);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SettingsTile(
    title: tr('检查更新'),
    value: _busy ? tr('检查中') : null,
    enabled: !_busy,
    onTap: _check,
  );
}

class _BackupCard extends StatefulWidget {
  const _BackupCard({required this.store});
  final LocalStore store;

  @override
  State<_BackupCard> createState() => _BackupCardState();
}

class _BackupCardState extends State<_BackupCard> {
  var _busy = false;

  Future<void> _run(Future<String?> Function() task) async {
    setState(() => _busy = true);
    String? message;
    try {
      message = await task();
    } catch (failure) {
      message = '$failure';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (message != null && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final admin = widget.store.profile.admin;
    return SettingsCard(
      children: [
        SettingsTile(
          title: tr('导出备份'),
          subtitle: admin ? tr('导出用户、记录、设置与模块清单') : adminOnly,
          enabled: admin && !_busy,
          onTap: () => _run(() => exportBackupFile(context, widget.store)),
        ),
        SettingsTile(
          title: tr('恢复备份'),
          subtitle: admin ? tr('覆盖本地记录与设置，保留视频') : adminOnly,
          enabled: admin && !_busy,
          onTap: () => _run(() => restoreBackupFile(context, widget.store)),
        ),
      ],
    );
  }
}

class _RenderingTile extends StatefulWidget {
  const _RenderingTile();

  @override
  State<_RenderingTile> createState() => _RenderingTileState();
}

class _RenderingTileState extends State<_RenderingTile> {
  bool? _compatible;

  @override
  void initState() {
    super.initState();
    AppDevice.compatibleRendering().then((value) {
      if (mounted) setState(() => _compatible = value);
    });
  }

  Future<void> _switch(bool enabled) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(enabled ? tr('开启兼容渲染模式？') : tr('关闭兼容渲染模式？')),
        content: Text(tr('需要重启应用才能生效，正在进行的下载会中断。')),
        actions: [
          FocusRing(
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(tr('取消')),
            ),
          ),
          FocusRing(
            child: FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(tr('立即重启')),
            ),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    if (!await AppDevice.setCompatibleRendering(enabled) && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('兼容渲染模式未能保存，请重试'))));
    }
  }

  @override
  Widget build(BuildContext context) => SwitchTile(
    title: tr('兼容渲染'),
    subtitle: tr('关闭 Impeller 改用 Skia，需重启生效'),
    value: _compatible ?? false,
    onChanged: _compatible == null ? null : _switch,
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

class _CacheLimitDialog extends StatefulWidget {
  const _CacheLimitDialog({required this.current});
  final int current;

  @override
  State<_CacheLimitDialog> createState() => _CacheLimitDialogState();
}

class _CacheLimitDialogState extends State<_CacheLimitDialog> {
  late bool _gb = widget.current > 0 && widget.current % 1024 == 0;
  final _amount = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.current > 0) {
      final text = '${widget.current ~/ (_gb ? 1024 : 1)}';
      _amount.value = TextEditingValue(
        text: text,
        selection: TextSelection(baseOffset: 0, extentOffset: text.length),
      );
    }
  }

  void _submit(String text) {
    final limit = ResourceSettings.parsePlaybackCacheMiB(text, gigabytes: _gb);
    if (limit != null) Navigator.pop(context, limit);
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _amount,
    builder: (context, input, _) {
      final limit = ResourceSettings.parsePlaybackCacheMiB(
        input.text,
        gigabytes: _gb,
      );
      final max = ResourceSettings.maxPlaybackCacheMiB ~/ (_gb ? 1024 : 1);
      final title = tr('视频缓存上限');
      void cancel() => Navigator.pop(context);
      void save() => _submit(_amount.text);
      final content = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Expanded(
            child: FormTextField(
              controller: _amount,
              keyboardType: TextInputType.number,
              autofocus: true,
              onSubmitted: _submit,
              decoration: InputDecoration(
                hintText: _gb ? '5' : '512',
                errorMaxLines: 3,
                errorText: limit == null && input.text.isNotEmpty
                    ? tr('请输入 1 至 {0} 的整数', [max])
                    : null,
              ),
            ),
          ),
          DropdownButton<bool>(
            value: _gb,
            items: const [
              DropdownMenuItem(value: false, child: Text('MB')),
              DropdownMenuItem(value: true, child: Text('GB')),
            ],
            onChanged: (gb) {
              if (gb != null) setState(() => _gb = gb);
            },
          ),
        ],
      );
      if (AppScope.formFactorOf(context) == FormFactor.window) {
        return DesktopSettingsDialogFrame(
          title: title,
          maxWidth: 380,
          content: content,
          actions: [
            DesktopDialogButton(label: tr('取消'), onPressed: cancel),
            DesktopDialogButton(
              label: tr('保存'),
              tone: DesktopDialogButtonTone.primary,
              onPressed: limit == null ? null : save,
            ),
          ],
        );
      }
      return AlertDialog(
        scrollable: true,
        title: Text(title),
        content: SizedBox(width: 340, child: content),
        actions: [
          FocusRing(
            child: TextButton(onPressed: cancel, child: Text(tr('取消'))),
          ),
          FocusRing(
            child: FilledButton(
              onPressed: limit == null ? null : save,
              child: Text(tr('保存')),
            ),
          ),
        ],
      );
    },
  );
}

class _ProxyDialog extends StatefulWidget {
  const _ProxyDialog({required this.initial});
  final String initial;

  @override
  State<_ProxyDialog> createState() => _ProxyDialogState();
}

class _ProxyDialogState extends State<_ProxyDialog> {
  late final _address = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _submit() {
    final address = _address.text.trim();
    if (address.isNotEmpty) Navigator.pop(context, address);
  }

  @override
  Widget build(BuildContext context) {
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      final colors = Theme.of(context).colorScheme;
      final dark = colors.brightness == Brightness.dark;
      final border = SmoothInputBorder(
        borderSide: BorderSide(color: desktopSettingsBorderColor(colors)),
      );
      return DesktopSettingsDialogFrame(
        title: tr('代理地址'),
        maxWidth: 420,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            TextField(
              controller: _address,
              autofocus: true,
              keyboardType: TextInputType.url,
              onSubmitted: (_) => _submit(),
              style: const TextStyle(fontSize: 13.5),
              decoration: InputDecoration(
                hintText: 'http://127.0.0.1:7890',
                hintStyle: TextStyle(
                  fontSize: 13.5,
                  color: colors.onSurfaceVariant,
                ),
                isDense: true,
                filled: true,
                fillColor: dark
                    ? Colors.black.withValues(alpha: .22)
                    : Colors.white,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 11,
                ),
                enabledBorder: border,
                focusedBorder: border.copyWith(
                  borderSide: BorderSide(
                    color: colors.primary.withValues(alpha: .7),
                  ),
                ),
              ),
            ),
            Text(
              tr('支持 HTTP、HTTPS、SOCKS5'),
              style: TextStyle(fontSize: 12.5, color: colors.onSurfaceVariant),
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
            onPressed: _submit,
          ),
        ],
      );
    }
    return AlertDialog(
      title: Text(tr('代理地址')),
      content: SizedBox(
        width: 420,
        child: FormTextField(
          controller: _address,
          autofocus: true,
          url: true,
          onSubmitted: (_) => _submit(),
          decoration: InputDecoration(
            hintText: 'http://127.0.0.1:7890',
            helperText: tr('支持 HTTP、HTTPS、SOCKS5'),
          ),
        ),
      ),
      actions: [
        FocusRing(
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          child: FilledButton(onPressed: _submit, child: Text(tr('保存'))),
        ),
      ],
    );
  }
}

class _DanmakuColorDot extends StatelessWidget {
  const _DanmakuColorDot({
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final checkColor =
        ThemeData.estimateBrightnessForColor(color) == Brightness.dark
        ? Colors.white
        : Colors.black;
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          splashFactory: NoSplash.splashFactory,
          overlayColor: AppTheme.overlay(colors.onSurface),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color,
              border: Border.all(
                color: selected
                    ? colors.primary
                    : desktopSettingsBorderColor(colors),
                width: selected ? 2 : 1,
              ),
            ),
            child: selected
                ? Icon(Icons.check_rounded, size: 14, color: checkColor)
                : null,
          ),
        ),
      ),
    );
  }
}

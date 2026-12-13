import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../modules/modules_page.dart';
import '../settings/settings_page.dart';
import '../shell/app_shell.dart';
import '../widgets/group_card.dart';

class SourceWelcome extends StatelessWidget {
  const SourceWelcome({super.key, required this.store});

  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    final phone = AppScope.formFactorOf(context) == FormFactor.phone;
    final inset = phone ? 16.0 : 32.0;
    final profile = store.profile;
    final user = SettingsTile(
      title: profile.name,
      subtitle: tr('切换用户'),
      icon: Icons.person_outline_rounded,
      onTap: () => openUsers(context, store),
    );
    final settings = SettingsTile(
      title: tr('设置'),
      subtitle: tr('外观、播放、隐私与数据'),
      icon: Icons.tune_rounded,
      onTap: () => openPage<void>(context, (_) => SettingsPage(store: store)),
    );
    return ListView(
      padding: EdgeInsets.fromLTRB(
        inset,
        4,
        inset,
        MediaQuery.paddingOf(context).bottom + 24,
      ),
      children: [
        _SourceCard(store: store),
        const SizedBox(height: 20),
        LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth < 620) {
              return GroupCard(children: [user, settings]);
            }
            return Row(
              spacing: 20,
              children: [
                Expanded(child: GroupCard(children: [user])),
                Expanded(child: GroupCard(children: [settings])),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({required this.store});

  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    final empty = SourceSite.values.isEmpty;
    final admin = store.profile.admin;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final message = admin
        ? empty
              ? tr('安装站源模块后，就可以浏览和搜索剧集。')
              : tr('在模块管理中开启站源，即可浏览剧集。')
        : empty
        ? tr('请联系管理员安装站源模块。')
        : tr('请在 我的 › 模块 中开启站源，或联系管理员开放权限。');
    void manage() => openPage<void>(context, (_) => ModulesPage(store: store));
    return Card(
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 500;
          final art = (constraints.maxWidth * .36).clamp(94.0, 340.0);
          final inset = compact ? 16.0 : 24.0;
          return Stack(
            alignment: Alignment.centerRight,
            children: [
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                width: art,
                child: MouseRegion(
                  cursor: admin ? SystemMouseCursors.click : MouseCursor.defer,
                  child: GestureDetector(
                    excludeFromSemantics: true,
                    onTap: admin ? manage : null,
                    child: CustomPaint(
                      painter: _CinemaArt(colors.primary, colors.onPrimary),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(inset, inset, art + 4, inset),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      spacing: 7,
                      children: [
                        Icon(
                          Icons.extension_outlined,
                          color: colors.onSurfaceVariant,
                          size: 17,
                        ),
                        Flexible(
                          child: Text(
                            tr('站源模块'),
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    Text(
                      empty ? tr('还没有安装站源') : tr('暂无可用站源'),
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontSize: compact ? 18 : 22,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      message,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                        height: 1.55,
                      ),
                    ),
                    if (admin) ...[
                      const SizedBox(height: 22),
                      FilledButton.icon(
                        key: const ValueKey('manage-sources'),
                        onPressed: manage,
                        icon: const Icon(Icons.add_rounded, size: 19),
                        label: Text(tr('管理模块')),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _CinemaArt extends CustomPainter {
  const _CinemaArt(this.accent, this.foreground);
  final Color accent;
  final Color foreground;

  @override
  void paint(Canvas canvas, Size size) {
    final Size(:width, :height) = size;
    final wash = Path()
      ..moveTo(.18 * width, 0)
      ..cubicTo(
        .37 * width,
        .23 * height,
        -.19 * width,
        .30 * height,
        .12 * width,
        .53 * height,
      )
      ..cubicTo(
        .38 * width,
        .72 * height,
        .03 * width,
        .82 * height,
        .31 * width,
        height,
      )
      ..lineTo(width, height)
      ..lineTo(width, 0)
      ..close();
    canvas.drawPath(wash, Paint()..color = accent.withValues(alpha: .10));
    canvas.translate(width * .59, height / 2);
    final radius = math.min(width * .29, height * .29);
    canvas.scale(radius);
    final disc = Path();
    for (var i = 0; i <= 144; i++) {
      final angle = i * math.pi / 72;
      final r = .96 + .04 * math.cos(12 * angle);
      final x = math.cos(angle) * r;
      final y = math.sin(angle) * r;
      if (i == 0) {
        disc.moveTo(x, y);
      } else {
        disc.lineTo(x, y);
      }
    }
    disc.close();
    canvas.drawPath(
      disc.shift(const Offset(0, .12)),
      Paint()
        ..color = accent.withValues(alpha: .27)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, .16),
    );
    canvas.drawPath(disc, Paint()..color = accent);
    final play = Path()
      ..moveTo(-.24, -.33)
      ..quadraticBezierTo(-.24, -.48, -.10, -.40)
      ..lineTo(.44, -.08)
      ..quadraticBezierTo(.57, 0, .44, .08)
      ..lineTo(-.10, .40)
      ..quadraticBezierTo(-.24, .48, -.24, .33)
      ..close();
    canvas.drawPath(play, Paint()..color = foreground);
  }

  @override
  bool shouldRepaint(_CinemaArt oldDelegate) =>
      oldDelegate.accent != accent || oldDelegate.foreground != foreground;
}

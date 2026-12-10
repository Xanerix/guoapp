import 'dart:ui';

import 'package:flutter/material.dart';

import '../../models.dart';
import '../app_scope.dart';
import 'cover_image.dart';
import 'motion/motion_widgets.dart';

class CoverBackdrop extends StatelessWidget {
  const CoverBackdrop({
    super.key,
    required this.drama,
    required this.overlay,
    this.sigma = 32,
    this.opacity = 0.85,
  });
  static const _blurSize = Size(160, 90);
  static const _blurScale = 5.0;
  final Drama drama;
  final Gradient overlay;
  final double sigma;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final fallback = ColoredBox(
      color: Theme.of(context).colorScheme.primaryContainer,
    );
    final scaledSigma = sigma / _blurScale;
    return Stack(
      fit: StackFit.expand,
      children: [
        ClipRect(
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox.fromSize(
              size: _blurSize,
              child: RepaintBoundary(
                child: Opacity(
                  opacity: opacity,
                  child: ImageFiltered(
                    imageFilter: ImageFilter.blur(
                      sigmaX: scaledSigma,
                      sigmaY: scaledSigma,
                      tileMode: TileMode.clamp,
                    ),
                    child: FadeSwitcher(
                      child: SizedBox.expand(
                        key: ValueKey(drama.id),
                        child: DramaCover.imagesDisabled || drama.id.isEmpty
                            ? fallback
                            : CoverImage(
                                key: ValueKey(
                                  '${drama.id}\u0000${drama.cover}',
                                ),
                                drama: drama,
                                repository: AppScope.of(context).repository,
                                placeholder: fallback,
                                retryable: false,
                                decodeWidth: 96,
                              ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        IgnorePointer(
          child: DecoratedBox(decoration: BoxDecoration(gradient: overlay)),
        ),
      ],
    );
  }
}

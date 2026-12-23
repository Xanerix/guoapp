import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../cover_loader.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';

const vipGold = Color(0xFFF6C86B);
const onVipGold = Color(0xFF40300D);

class VipBadge extends StatelessWidget {
  const VipBadge({super.key});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: ShapeDecoration(
      color: vipGold,
      shape: smoothShape(AppRadius.tag),
    ),
    child: const Text(
      'VIP',
      style: TextStyle(
        color: onVipGold,
        fontSize: 11,
        fontWeight: FontWeight.w800,
        height: 1.2,
      ),
    ),
  );
}

class DramaCover extends StatelessWidget {
  const DramaCover({
    super.key,
    required this.drama,
    this.radius = 12,
    this.details = true,
    this.rank,
    this.showScore = false,
    this.exploreBlur = false,
    this.decodeWidth = CoverImage.defaultDecodeWidth,
  });
  final Drama drama;
  final double radius;
  final bool details;
  final bool exploreBlur;
  final bool showScore;
  final int? rank;
  final int decodeWidth;
  static const imagesDisabled = bool.fromEnvironment('DISABLE_REMOTE_IMAGES');

  static Widget buildOverlay(
    BuildContext context, {
    required Drama drama,
    bool details = true,
    int? rank,
    bool showScore = false,
  }) => IgnorePointer(
    child: Stack(
      fit: StackFit.expand,
      children: [
        if (details)
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.center,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Color(0xC7000000)],
              ),
            ),
          ),
        if (details && (drama.badge.isNotEmpty || drama.episodes > 0))
          Positioned(
            left: 9,
            bottom: 9,
            child: Text(
              drama.badge.isNotEmpty
                  ? drama.badge
                  : tr('共 {0} 集', [drama.episodes]),
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ),
        if (details && showScore && drama.score.isNotEmpty)
          Positioned(
            right: 9,
            bottom: 9,
            child: Text(
              drama.score,
              style: const TextStyle(
                color: Color(0xFFFFC542),
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        if (details && drama.vip)
          Positioned(
            left: rank == null ? 8 : null,
            right: rank == null ? null : 8,
            top: 8,
            child: const VipBadge(),
          ),
        if (rank case final rank?)
          Positioned(left: 0, top: 0, child: RankBadge(rank: rank)),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.movie_creation_outlined,
          size: 36,
          color: colors.onSurfaceVariant,
        ),
      ),
    );
    Widget image = !imagesDisabled && drama.id.isNotEmpty
        ? CoverImage(
            key: ValueKey(drama.id),
            drama: drama,
            repository: AppScope.of(context).repository,
            placeholder: placeholder,
            decodeWidth: decodeWidth,
          )
        : placeholder;
    final blurred =
        CoverBlurScope.of(context)?.blurs(drama, explore: exploreBlur) ?? false;
    if (blurred) {
      image = FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: 96,
          height: 144,
          child: RepaintBoundary(
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(
                sigmaX: 8,
                sigmaY: 8,
                tileMode: TileMode.clamp,
              ),
              child: image,
            ),
          ),
        ),
      );
    }
    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(radius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          image,
          if (details || rank != null)
            buildOverlay(
              context,
              drama: drama,
              details: details,
              rank: rank,
              showScore: showScore,
            ),
        ],
      ),
    );
  }
}

class RankBadge extends StatelessWidget {
  const RankBadge({super.key, required this.rank});
  final int rank;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final top = rank <= 3;
    return Container(
      constraints: const BoxConstraints(minWidth: 28),
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      alignment: Alignment.center,
      decoration: ShapeDecoration(
        color: !top
            ? const Color(0x8C000000)
            : theme.brightness == Brightness.dark
            ? theme.colorScheme.inversePrimary
            : theme.colorScheme.primary,
        shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.only(bottomRight: Radius.circular(10)),
        ),
      ),
      child: Text(
        '$rank',
        style: TextStyle(
          color: Colors.white,
          fontSize: top ? 15 : 13,
          fontWeight: FontWeight.w800,
          height: 1,
        ),
      ),
    );
  }
}

class CoverImage extends StatefulWidget {
  const CoverImage({
    super.key,
    required this.drama,
    required this.repository,
    required this.placeholder,
    this.retryable = true,
    this.decodeWidth = defaultDecodeWidth,
  });
  static const defaultDecodeWidth = 380;
  final Drama drama;
  final AppRepository repository;
  final Widget placeholder;
  final bool retryable;
  final int decodeWidth;

  @override
  State<CoverImage> createState() => _CoverImageState();
}

class _CoverImageState extends State<CoverImage>
    with SingleTickerProviderStateMixin {
  CoverRequest? _request;
  CoverAsset? _direct;
  CoverAsset? _resolvedAsset;
  CoverAsset? _previousAsset;
  int _loadToken = 0;
  bool _loading = false;
  bool _loadFailed = false;
  AnimationController? _fadeController;
  CurvedAnimation? _fadeOpacity;
  final _opacityProxy = ProxyAnimation(kAlwaysCompleteAnimation);
  Duration _fadeDuration = Motion.medium;
  bool _asyncDecoding = false;
  bool _fadeComplete = false;
  bool _hasPaintedFrame = false;
  int _revision = 0;
  bool _failed = false;
  bool _retryOnFailure = false;
  bool _retryQueued = false;
  bool _cacheRecovered = false;
  CoverAsset? _failedAsset;

  @override
  void initState() {
    super.initState();
    _revision = widget.repository.catalogUpdates.coverRevision(widget.drama.id);
    widget.repository.catalogUpdates.addDramaListener(
      widget.drama.id,
      _metadataChanged,
    );
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _fadeDuration = Motion.of(context, Motion.medium);
  }

  @override
  void didUpdateWidget(covariant CoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository ||
        oldWidget.drama.id != widget.drama.id) {
      oldWidget.repository.catalogUpdates.removeDramaListener(
        oldWidget.drama.id,
        _metadataChanged,
      );
      widget.repository.catalogUpdates.addDramaListener(
        widget.drama.id,
        _metadataChanged,
      );
    }
    if (oldWidget.repository != widget.repository ||
        oldWidget.drama.source != widget.drama.source ||
        oldWidget.drama.id != widget.drama.id ||
        oldWidget.drama.cover != widget.drama.cover) {
      final sameDrama =
          oldWidget.repository == widget.repository &&
          oldWidget.drama.source == widget.drama.source &&
          oldWidget.drama.id == widget.drama.id;
      if (sameDrama) {
        _previousAsset = _direct ?? _resolvedAsset ?? _previousAsset;
      } else {
        _previousAsset = null;
        _hasPaintedFrame = false;
      }
      _resolvedAsset = null;
      _failed = _retryOnFailure = _cacheRecovered = false;
      _failedAsset = null;
      _revision = widget.repository.catalogUpdates.coverRevision(
        widget.drama.id,
      );
      _load();
    }
  }

  void _resetFade() {
    _opacityProxy.parent = kAlwaysCompleteAnimation;
    _fadeOpacity?.dispose();
    _fadeOpacity = null;
    _fadeController?.dispose();
    _fadeController = null;
    _asyncDecoding = false;
    _fadeComplete = false;
  }

  void _startFade() {
    if (_fadeComplete || _fadeController != null) return;
    if (_fadeDuration == Duration.zero) {
      _fadeComplete = true;
      return;
    }
    final controller = _fadeController = AnimationController(
      vsync: this,
      duration: _fadeDuration,
    );
    final opacity = _fadeOpacity = CurvedAnimation(
      parent: controller,
      curve: Motion.standard,
    );
    _opacityProxy.parent = opacity;
    controller.addStatusListener((status) {
      if (status != AnimationStatus.completed) return;
      _opacityProxy.parent = kAlwaysCompleteAnimation;
      _fadeOpacity?.dispose();
      _fadeOpacity = null;
      _fadeController?.dispose();
      _fadeController = null;
      if (mounted) setState(() => _fadeComplete = true);
    });
    controller.forward();
  }

  @override
  void dispose() {
    _request?.cancel();
    _resetFade();
    widget.repository.catalogUpdates.removeDramaListener(
      widget.drama.id,
      _metadataChanged,
    );
    super.dispose();
  }

  void _load({bool allowCached = true}) {
    _request?.cancel();
    _request = null;
    final token = ++_loadToken;
    _loadFailed = false;
    _resetFade();
    if (allowCached) {
      final cached = widget.repository.cachedCover(widget.drama);
      if (cached != null) {
        _direct = cached;
        _resolvedAsset = null;
        _previousAsset = null;
        _loading = false;
        return;
      }
      _direct = null;
      final cachedFuture = CoverLoader.cached(widget.repository, widget.drama);
      if (cachedFuture != null) {
        _loading = true;
        _attachFuture(cachedFuture, token);
        return;
      }
    } else {
      _direct = null;
    }
    final request = _request = CoverLoader.request(
      widget.repository,
      widget.drama,
    );
    _loading = true;
    _attachFuture(request.asset, token);
  }

  void _attachFuture(Future<CoverAsset> future, int token) {
    future.then(
      (asset) {
        if (!mounted || token != _loadToken) return;
        setState(() {
          _loading = false;
          _loadFailed = false;
          _resolvedAsset = asset;
          _previousAsset = null;
        });
      },
      onError: (Object _) {
        if (!mounted || token != _loadToken) return;
        setState(() {
          _loading = false;
          _loadFailed = true;
        });
      },
    );
  }

  void _metadataChanged() {
    final revision = widget.repository.catalogUpdates.coverRevision(
      widget.drama.id,
    );
    if (revision == _revision) return;
    _revision = revision;
    _retryOnFailure = true;
    if (_failed) _queueRetry();
  }

  void _queueRetry() {
    if (_retryQueued || !_retryOnFailure) return;
    _retryQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _retryQueued = false;
      if (!mounted || !_retryOnFailure) return;
      _retryOnFailure = false;
      _retry(_failedAsset);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _retry(CoverAsset? asset) async {
    if (asset?.path case final filePath?) {
      await ResizeImage.resizeIfNeeded(
        widget.decodeWidth,
        null,
        FileImage(File(filePath)),
      ).evict();
    } else if (asset?.bytes case final bytes?) {
      await ResizeImage.resizeIfNeeded(
        widget.decodeWidth,
        null,
        MemoryImage(bytes),
      ).evict();
    }
    if (!mounted) return;
    _request?.cancel();
    final token = ++_loadToken;
    setState(() {
      _request = null;
      _direct = null;
      _resolvedAsset = null;
      _previousAsset = null;
      _hasPaintedFrame = false;
      _loading = true;
      _loadFailed = false;
      _resetFade();
      _failed = _retryOnFailure = false;
      _failedAsset = null;
      _attachFuture(
        widget.repository.cover(
          widget.repository.catalogUpdates.current(widget.drama),
          force: true,
        ),
        token,
      );
    });
  }

  Widget _failure(CoverAsset? asset) {
    if (_direct != null && !_cacheRecovered) {
      _cacheRecovered = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.repository.forgetCover(widget.drama);
        setState(() {
          _previousAsset = null;
          _resolvedAsset = null;
          _hasPaintedFrame = false;
          _load(allowCached: false);
        });
      });
      return widget.placeholder;
    }
    _failed = true;
    _failedAsset = asset;
    if (_retryOnFailure) _queueRetry();
    if (!widget.retryable) return widget.placeholder;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.placeholder,
        Center(
          child: IconButton(
            tooltip: tr('重试海报'),
            onPressed: () => _retry(asset),
            icon: Icon(
              Icons.refresh_rounded,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  Widget _frameBuilder(
    BuildContext context,
    Widget child,
    int? frame,
    bool wasSynchronouslyLoaded,
  ) {
    if (wasSynchronouslyLoaded || frame != null) {
      _hasPaintedFrame = true;
    }
    if (wasSynchronouslyLoaded || _fadeComplete) return child;
    if (frame == null) {
      if (_hasPaintedFrame) return child;
      _asyncDecoding = true;
      return widget.placeholder;
    }
    if (!_asyncDecoding) return child;
    if (_fadeController == null) {
      _startFade();
      if (_fadeComplete) return child;
    }
    return Stack(fit: StackFit.expand, children: [widget.placeholder, child]);
  }

  @override
  Widget build(BuildContext context) {
    final asset = _direct ?? _resolvedAsset ?? _previousAsset;
    if (asset != null) return _image(asset);
    if (_loading) return widget.placeholder;
    if (_loadFailed) return _failure(null);
    return widget.placeholder;
  }

  Widget _image(CoverAsset asset) {
    final opacity =
        _fadeController == null && (_fadeComplete || _hasPaintedFrame)
        ? null
        : _opacityProxy;
    if (asset.bytes case final bytes?) {
      return Image.memory(
        bytes,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        cacheWidth: widget.decodeWidth,
        opacity: opacity,
        excludeFromSemantics: true,
        frameBuilder: _frameBuilder,
        errorBuilder: (_, _, _) => _failure(asset),
      );
    }
    return Image.file(
      File(asset.path!),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      cacheWidth: widget.decodeWidth,
      opacity: opacity,
      excludeFromSemantics: true,
      frameBuilder: _frameBuilder,
      errorBuilder: (_, _, _) => _failure(asset),
    );
  }
}

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../models.dart';
import '../../slider_captcha_solver.dart';
import '../../source_account.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/motion/motion_widgets.dart';

bool _isVerificationError(Object failure) {
  final raw = rawFailureMessage(failure);
  return raw.contains('安全验证') || raw.contains('验证码');
}

String _resolveSourceName(String source, String? sourceName) {
  final given = sourceName?.trim() ?? '';
  if (given.isNotEmpty) return given;
  final siteName = SourceSite.byId(source).name.trim();
  return siteName.isNotEmpty ? siteName : source;
}

Future<SourceAccount?> showSourceAccountLogin(
  BuildContext context, {
  required String source,
  String? sourceName,
}) => showDialog<SourceAccount>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _SourceLoginDialog(
    repository: AppScope.of(context).repository,
    source: source,
    sourceName: _resolveSourceName(source, sourceName),
  ),
);

class SourceAccountButton extends StatefulWidget {
  const SourceAccountButton({
    super.key,
    required this.source,
    this.sourceName,
    required this.admin,
    this.revision = 0,
    this.style,
  });
  final String source;
  final String? sourceName;
  final bool admin;
  final int revision;
  final ButtonStyle? style;

  @override
  State<SourceAccountButton> createState() => _SourceAccountButtonState();
}

class _SourceAccountButtonState extends State<SourceAccountButton> {
  SourceAccount? _account;
  var _busy = false;

  AppRepository get _repository => AppScope.of(context).repository;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void didUpdateWidget(SourceAccountButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) {
      _account = null;
      _busy = false;
      _load();
    } else if (oldWidget.revision != widget.revision) {
      _load();
    }
  }

  Future<void> _load() async {
    final source = widget.source;
    final account = await _repository
        .sourceAccount(source)
        .catchError((_) => const SourceAccount());
    if (mounted && widget.source == source) setState(() => _account = account);
  }

  Future<void> _login() async {
    final source = widget.source;
    final account = await showSourceAccountLogin(
      context,
      source: source,
      sourceName: widget.sourceName,
    );
    if (account != null && mounted && widget.source == source) {
      setState(() => _account = account);
    }
  }

  Future<void> _logout() async {
    final source = widget.source;
    setState(() => _busy = true);
    try {
      final account = await _repository.sourceAccountLogout(source);
      if (mounted && widget.source == source) {
        setState(() => _account = account);
      }
    } catch (failure) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$failure')));
      }
    } finally {
      if (mounted && widget.source == source) setState(() => _busy = false);
    }
  }

  void _toggle() {
    final account = _account;
    if (account == null || _busy) return;
    account.loggedIn ? _logout() : _login();
  }

  @override
  Widget build(BuildContext context) {
    final loggedIn = _account?.loggedIn ?? false;
    return FocusRing(
      child: FilledButton.tonalIcon(
        style: loggedIn && AppScope.formFactorOf(context) == FormFactor.pad
            ? FilledButton.styleFrom(
                backgroundColor: Colors.transparent,
                foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
              )
            : widget.style,
        onPressed: widget.admin && _account != null && !_busy ? _toggle : null,
        icon: Icon(loggedIn ? Icons.logout_rounded : Icons.login_rounded),
        label: Text(loggedIn ? tr('退出登录') : tr('登录')),
      ),
    );
  }
}

class _SourceLoginDialog extends StatefulWidget {
  const _SourceLoginDialog({
    required this.repository,
    required this.source,
    required this.sourceName,
  });
  final AppRepository repository;
  final String source;
  final String sourceName;

  @override
  State<_SourceLoginDialog> createState() => _SourceLoginDialogState();
}

enum _LoginStage {
  loading,
  loadError,
  form,
  verifying,
  loadingCaptcha,
  captcha,
  captchaError,
}

class _SourceLoginDialogState extends State<_SourceLoginDialog> {
  static const _autoSolveAttempts = 3;

  SourceAccount? _config;
  String? _loadError;
  List<SourceAccountField> _fields = const [];
  final _controllers = <TextEditingController>[];
  final _focusNodes = <FocusNode>[];
  var _verifying = false;
  var _busy = false;
  var _reloading = false;
  var _captchaGeneration = 0;
  SliderCaptcha? _captcha;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  @override
  void dispose() {
    _clearFieldInputs();
    super.dispose();
  }

  void _clearFieldInputs() {
    for (final controller in _controllers) {
      controller.dispose();
    }
    for (final node in _focusNodes) {
      node.dispose();
    }
    _controllers.clear();
    _focusNodes.clear();
  }

  void _installFields(SourceAccount config) {
    _clearFieldInputs();
    final fields = config.effectiveFields;
    _fields = fields;
    for (var i = 0; i < fields.length; i++) {
      _controllers.add(TextEditingController());
      _focusNodes.add(FocusNode());
    }
    _config = config;
  }

  Future<void> _loadConfig() async {
    setState(() {
      _config = null;
      _loadError = null;
    });
    try {
      final config = await widget.repository.sourceAccount(widget.source);
      if (!mounted) return;
      setState(() => _installFields(config));
    } catch (failure) {
      if (mounted) setState(() => _loadError = '$failure');
    }
  }

  Map<String, Object?>? _collectPayload() {
    final payload = <String, Object?>{};
    for (var i = 0; i < _fields.length; i++) {
      final field = _fields[i];
      final raw = _controllers[i].text;
      final value = field.obscure ? raw : raw.trim();
      if (field.required && value.isEmpty) {
        setState(() => _error = tr('请输入{0}', [field.label]));
        _focusNodes[i].requestFocus();
        return null;
      }
      payload[field.key] = value;
    }
    return payload;
  }

  void _next() {
    final config = _config;
    if (config == null || _busy) return;
    final payload = _collectPayload();
    if (payload == null) return;
    if (config.usesSliderCaptcha) {
      setState(() {
        _verifying = true;
        _error = null;
        _captcha = null;
      });
      _autoSolve(payload, 1);
      return;
    }
    _submit(payload);
  }

  Future<void> _autoSolve(Map<String, Object?> payload, int attempt) async {
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final captcha = await widget.repository.sourceAccountCaptcha(
        widget.source,
      );
      if (!mounted) return;
      setState(() => _captcha = captcha);
      final track = await solveSliderCaptcha(captcha);
      if (!mounted) return;
      final body = Map<String, Object?>.from(payload);
      body['captchaId'] = captcha.id;
      body['track'] = track.toJson();
      final account = await widget.repository.sourceAccountLogin(
        widget.source,
        body,
      );
      if (mounted) Navigator.pop(context, account);
    } catch (failure) {
      if (!mounted) return;
      final message = '$failure';
      final retryable = _isVerificationError(failure);
      if (retryable && attempt < _autoSolveAttempts) {
        await _autoSolve(payload, attempt + 1);
        return;
      }
      setState(() {
        _busy = false;
        _error = message;
        if (!retryable) _verifying = false;
      });
      if (retryable) await _reloadCaptcha();
    }
  }

  Future<void> _reloadCaptcha({bool clearError = false}) async {
    final generation = ++_captchaGeneration;
    setState(() {
      _reloading = true;
      _captcha = null;
      if (clearError) _error = null;
    });
    try {
      final captcha = await widget.repository.sourceAccountCaptcha(
        widget.source,
      );
      if (mounted && _verifying && generation == _captchaGeneration) {
        setState(() {
          _captcha = captcha;
          _reloading = false;
        });
      }
    } catch (failure) {
      if (mounted && _verifying && generation == _captchaGeneration) {
        setState(() {
          _reloading = false;
          _error = '$failure';
        });
      }
    }
  }

  Future<void> _submitSlider(SliderCaptchaTrack track) async {
    final captcha = _captcha;
    if (captcha == null || _busy) return;
    final payload = _collectPayload();
    if (payload == null) {
      setState(() => _verifying = false);
      return;
    }
    payload['captchaId'] = captcha.id;
    payload['track'] = track.toJson();
    await _submit(payload, fromCaptcha: true);
  }

  Future<void> _submit(
    Map<String, Object?> payload, {
    bool fromCaptcha = false,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final account = await widget.repository.sourceAccountLogin(
        widget.source,
        payload,
      );
      if (mounted) Navigator.pop(context, account);
    } catch (failure) {
      if (!mounted) return;
      final message = '$failure';
      final captchaFailure = _isVerificationError(failure);
      setState(() {
        _busy = false;
        _error = message;
        if (fromCaptcha && !captchaFailure) _verifying = false;
      });
      if (_verifying) await _reloadCaptcha();
    }
  }

  Future<void> _register(String url) async {
    final opened = await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    ).catchError((_) => false);
    if (opened) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('无法打开浏览器，链接已复制'))));
    }
  }

  _LoginStage get _stage {
    if (_config == null) {
      return _loadError == null ? _LoginStage.loading : _LoginStage.loadError;
    }
    if (!_verifying) return _LoginStage.form;
    if (_busy) return _LoginStage.verifying;
    if (_reloading || (_captcha == null && _error == null)) {
      return _LoginStage.loadingCaptcha;
    }
    return _captcha == null ? _LoginStage.captchaError : _LoginStage.captcha;
  }

  Widget _errorText(String error) =>
      Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error));

  Widget _body() {
    final stage = _stage;
    return StaggeredEntrance(
      trigger: stage.index,
      animateInitial: false,
      offsetY: 0,
      child: switch (stage) {
        _LoginStage.loading => const SizedBox(
          height: 120,
          child: Center(child: CircularProgressIndicator()),
        ),
        _LoginStage.loadError => _errorText(_loadError!),
        _LoginStage.form => _form(_config!),
        _ => _verification(stage),
      },
    );
  }

  Widget _form(SourceAccount config) {
    final colors = Theme.of(context).colorScheme;
    final registerUrl = validAccountRegisterUrl(config.registerUrl)
        ? config.registerUrl
        : '';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (config.hint.isNotEmpty)
          Text(
            config.hint,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
          ),
        for (var i = 0; i < _fields.length; i++)
          FormTextField(
            controller: _controllers[i],
            focusNode: _focusNodes[i],
            autofocus: i == 0,
            enabled: !_busy,
            obscure: _fields[i].obscure,
            url: _fields[i].url,
            multiline: _fields[i].multiline,
            maxLength: _fields[i].effectiveMaxLength,
            onSubmitted: _fields[i].multiline
                ? null
                : (_) {
                    if (i + 1 < _focusNodes.length) {
                      _focusNodes[i + 1].requestFocus();
                    } else {
                      _next();
                    }
                  },
            decoration: InputDecoration(
              labelText: _fields[i].label,
              hintText: _fields[i].hint.isEmpty ? null : _fields[i].hint,
            ),
          ),
        if (_error case final error?)
          StaggeredEntrance(
            key: ValueKey(error),
            offsetY: 0,
            child: _errorText(error),
          ),
        if (registerUrl.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: FocusRing(
              child: TextButton(
                onPressed: _busy ? null : () => _register(registerUrl),
                child: Text(tr('没有账号？在浏览器中注册')),
              ),
            ),
          ),
      ],
    );
  }

  Widget _verification(_LoginStage stage) {
    final captcha = _captcha;
    final error = _error;
    final television = AppScope.of(context).television;
    final verifying = stage == _LoginStage.verifying;
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 12,
      children: [
        Text(
          verifying
              ? tr('正在完成安全验证')
              : television
              ? tr('按左右方向键移动拼图块，对齐后按确定键')
              : tr('拖动下方滑块，让拼图块与缺口重合'),
        ),
        if (verifying || stage == _LoginStage.loadingCaptcha)
          const SizedBox(
            height: 180,
            child: Center(child: CircularProgressIndicator()),
          )
        else if (captcha != null)
          _SliderCaptcha(
            key: ValueKey(captcha.id),
            captcha: captcha,
            enabled: !_busy && !_reloading,
            onTrack: _submitSlider,
          ),
        if (!verifying && error != null) _errorText(error),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final config = _config;
    return AlertDialog(
      title: FadeSwitcher(
        duration: Motion.short,
        alignment: AlignmentDirectional.centerStart,
        child: Text(
          _verifying ? tr('安全验证') : tr('登录{0}', [widget.sourceName]),
          key: ValueKey(_verifying),
        ),
      ),
      content: SizedBox(
        width: 352,
        child: SingleChildScrollView(child: _body()),
      ),
      actions: [
        FocusRing(
          child: TextButton(
            onPressed: _busy
                ? null
                : _verifying
                ? () {
                    ++_captchaGeneration;
                    setState(() {
                      _verifying = false;
                      _reloading = false;
                      _error = null;
                    });
                  }
                : () => Navigator.pop(context),
            child: Text(_verifying ? tr('返回') : tr('取消')),
          ),
        ),
        if (config == null && _loadError != null)
          FocusRing(
            child: FilledButton(onPressed: _loadConfig, child: Text(tr('重试'))),
          )
        else if (_verifying)
          FocusRing(
            child: TextButton(
              onPressed: _busy || _reloading
                  ? null
                  : () => _reloadCaptcha(clearError: true),
              child: Text(tr('换一张')),
            ),
          )
        else if (config != null)
          FocusRing(
            child: FilledButton(
              onPressed: _busy ? null : _next,
              child: Text(config.usesSliderCaptcha ? tr('下一步') : tr('登录')),
            ),
          ),
      ],
    );
  }
}

class _SliderCaptcha extends StatefulWidget {
  const _SliderCaptcha({
    super.key,
    required this.captcha,
    required this.enabled,
    required this.onTrack,
  });
  final SliderCaptcha captcha;
  final bool enabled;
  final ValueChanged<SliderCaptchaTrack> onTrack;

  @override
  State<_SliderCaptcha> createState() => _SliderCaptchaState();
}

class _SliderCaptchaState extends State<_SliderCaptcha> {
  static const _maxPoints = 4000;
  static const _keyStep = 4.0;
  final _points = <SliderCaptchaPoint>[];
  final _focus = FocusNode();
  Offset? _origin;
  DateTime? _started;
  double _offset = 0;
  bool _keyboard = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && AppScope.of(context).television) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _keyMove(double delta, double limit) {
    if (_origin == null) {
      _keyboard = true;
      _points.clear();
      _origin = Offset.zero;
      _started = DateTime.now();
      _record(Offset.zero, 'down', limit);
    } else if (!_keyboard) {
      return;
    }
    final x = (_offset + delta).clamp(0.0, limit);
    setState(() => _record(Offset(x, 0), 'move', limit));
  }

  KeyEventResult _keyEvent(
    KeyEvent event,
    Size background,
    Size template,
    double limit,
  ) {
    if (!widget.enabled || event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      _keyMove(
        key == LogicalKeyboardKey.arrowRight ? _keyStep : -_keyStep,
        limit,
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.gameButtonA) {
      if (_origin != null && _keyboard) {
        _up(Offset(_offset, 0), background, template, limit);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _record(Offset position, String type, double limit) {
    final origin = _origin!;
    final delta = position - origin;
    final x = delta.dx.clamp(0.0, limit);
    _offset = x;
    if (_points.length < _maxPoints || type == 'up') {
      _points.add(
        SliderCaptchaPoint(
          x.round(),
          delta.dy.round(),
          type,
          DateTime.now().difference(_started!).inMilliseconds,
        ),
      );
    }
  }

  void _down(PointerDownEvent event, double limit) {
    if (!widget.enabled || _origin != null) return;
    _keyboard = false;
    _points.clear();
    _origin = event.position;
    _started = DateTime.now();
    setState(() => _record(event.position, 'down', limit));
  }

  void _move(PointerMoveEvent event, double limit) {
    if (_origin == null || _keyboard) return;
    setState(() => _record(event.position, 'move', limit));
  }

  void _pointerUp(
    PointerUpEvent event,
    Size background,
    Size template,
    double limit,
  ) {
    if (_keyboard) return;
    _up(event.position, background, template, limit);
  }

  void _pointerCancel() {
    if (_origin == null || _keyboard) return;
    setState(() {
      _origin = null;
      _offset = 0;
    });
  }

  void _up(Offset position, Size background, Size template, double limit) {
    if (_origin == null) return;
    _record(position, 'up', limit);
    final started = _started!;
    _origin = null;
    if (_offset < 2 || _points.length < 2) {
      setState(() => _offset = 0);
      return;
    }
    setState(() {});
    widget.onTrack(
      SliderCaptchaTrack(
        backgroundWidth: background.width.round(),
        backgroundHeight: background.height.round(),
        templateWidth: template.width.round(),
        templateHeight: template.height.round(),
        startTime: started.millisecondsSinceEpoch,
        stopTime: DateTime.now().millisecondsSinceEpoch,
        points: List.of(_points),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final captcha = widget.captcha;
      final width = math.min(300.0, constraints.maxWidth).floorToDouble();
      final scale = width / captcha.backgroundWidth;
      final background = Size(width, captcha.backgroundHeight * scale);
      final template = Size(
        captcha.templateWidth * scale,
        captcha.templateHeight * scale,
      );
      final limit = width - template.width;
      final colors = Theme.of(context).colorScheme;
      return FocusRing(
        radius: 12,
        scale: 1,
        child: Focus(
          focusNode: _focus,
          onKeyEvent: (_, event) =>
              _keyEvent(event, background, template, limit),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              ClipRSuperellipse(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox.fromSize(
                  size: background,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: Image.memory(
                          captcha.background,
                          fit: BoxFit.fill,
                          gaplessPlayback: true,
                        ),
                      ),
                      Positioned(
                        left: _offset,
                        top: 0,
                        width: template.width,
                        height: template.height,
                        child: Image.memory(
                          captcha.template,
                          fit: BoxFit.fill,
                          gaplessPlayback: true,
                        ),
                      ),
                      if (!widget.enabled)
                        const Positioned.fill(
                          child: ColoredBox(
                            color: Color(0x66000000),
                            child: Center(child: CircularProgressIndicator()),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                width: width,
                height: 44,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(22),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: _offset + template.width,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.primaryContainer,
                          borderRadius: BorderRadius.circular(22),
                        ),
                      ),
                    ),
                    Positioned(
                      left: _offset,
                      top: 0,
                      bottom: 0,
                      width: template.width,
                      child: Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: (event) => _down(event, limit),
                        onPointerMove: (event) => _move(event, limit),
                        onPointerUp: (event) =>
                            _pointerUp(event, background, template, limit),
                        onPointerCancel: (_) => _pointerCancel(),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: widget.enabled
                                ? colors.primary
                                : colors.onSurface.withValues(alpha: 0.38),
                            borderRadius: BorderRadius.circular(22),
                          ),
                          child: Icon(
                            Icons.arrow_forward_rounded,
                            color: colors.onPrimary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

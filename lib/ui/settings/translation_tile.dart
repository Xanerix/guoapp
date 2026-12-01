import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../content_translation.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../widgets/focus_ring.dart';
import 'settings_rows.dart';

class TranslationTile extends StatefulWidget {
  const TranslationTile({super.key, required this.store});
  final LocalStore store;

  @override
  State<TranslationTile> createState() => _TranslationTileState();
}

class _TranslationTileState extends State<TranslationTile> {
  bool _enabling = false;

  Future<void> _enable(BuildContext context) async {
    if (_enabling) return;
    _enabling = true;
    try {
      if (await contentTranslation.modelReady()) {
        await widget.store.setTranslateContent(true);
        return;
      }
      if (!context.mounted) return;
      final download = contentTranslation.prepare();
      _showProgress(context, download);
      if (!await download) {
        throw AppFailure(tr('翻译模型下载失败，请检查网络后重试'));
      }
      await widget.store.setTranslateContent(true);
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(tr('翻译模型已就绪'))));
      }
    } finally {
      _enabling = false;
    }
  }

  void _showProgress(BuildContext context, Future<bool> download) => unawaited(
    showDialog<void>(
      context: context,
      builder: (_) => _DownloadDialog(download: download),
    ),
  );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: contentTranslation.downloadStarted,
    builder: (context, started, _) => TileFocus(
      builder: (focusNode) => SwitchListTile(
        focusNode: focusNode,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        title: Text(tr('翻译站源内容')),
        subtitle: started == null
            ? Text(tr('在标题和简介下方显示设备端翻译，首次开启需下载约 30 MB 翻译模型'))
            : _Elapsed(started: started, template: '正在下载翻译模型（约 30 MB），已用时 {0}'),
        value: started != null || widget.store.translateContent,
        onChanged: (value) {
          if (started != null) {
            final download = contentTranslation.ongoingDownload;
            if (download != null) _showProgress(context, download);
            return;
          }
          saveSetting(
            context,
            () => value
                ? _enable(context)
                : widget.store.setTranslateContent(false),
          );
        },
      ),
    ),
  );
}

class _DownloadDialog extends StatefulWidget {
  const _DownloadDialog({required this.download});
  final Future<bool> download;

  @override
  State<_DownloadDialog> createState() => _DownloadDialogState();
}

class _DownloadDialogState extends State<_DownloadDialog> {
  @override
  void initState() {
    super.initState();
    widget.download.whenComplete(() {
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
        Navigator.pop(context);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final started = contentTranslation.downloadStarted.value;
    return AlertDialog(
      title: Text(tr('正在下载翻译模型')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 16,
        children: [
          const LinearProgressIndicator(),
          Text(tr('约 30 MB，用时取决于网络速度。下载完成后会自动开启翻译，可以先关闭此窗口。')),
          if (started != null) _Elapsed(started: started, template: '已用时 {0}'),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('后台下载')),
        ),
      ],
    );
  }
}

class _Elapsed extends StatefulWidget {
  const _Elapsed({required this.started, required this.template});
  final DateTime started;
  final String template;

  @override
  State<_Elapsed> createState() => _ElapsedState();
}

class _ElapsedState extends State<_Elapsed> {
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = DateTime.now().difference(widget.started);
    final seconds = (elapsed.inSeconds % 60).toString().padLeft(2, '0');
    return Text(tr(widget.template, ['${elapsed.inMinutes}:$seconds']));
  }
}

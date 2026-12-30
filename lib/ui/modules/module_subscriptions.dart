import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../source_modules.dart';
import '../widgets/destructive_confirmation.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';

class ModuleRepositoryPicker extends StatelessWidget {
  const ModuleRepositoryPicker({
    super.key,
    required this.sources,
    required this.selected,
  });
  final List<ModuleSubscription> sources;
  final String selected;

  @override
  Widget build(BuildContext context) => SimpleDialog(
    title: Text(tr('模块仓库')),
    children: [
      for (final source in sources)
        ListTile(
          selected: selected == source.url,
          leading: Icon(
            selected == source.url
                ? Icons.check_circle_outline
                : Icons.storage_rounded,
          ),
          title: Text(source.name),
          subtitle: Text(
            source.enabled ? source.url : tr('已停用 · {0}', [source.url]),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => Navigator.pop(context, source.url),
        ),
      if (sources.length < maxModuleSubscriptions)
        ListTile(
          leading: const Icon(Icons.add_rounded),
          title: Text(tr('添加仓库')),
          onTap: () => Navigator.pop(context, ''),
        ),
    ],
  );
}

class ModuleRepositoryEditor extends StatefulWidget {
  const ModuleRepositoryEditor({
    super.key,
    required this.sources,
    this.initial,
  });
  final List<ModuleSubscription> sources;
  final ModuleSubscription? initial;

  @override
  State<ModuleRepositoryEditor> createState() => _ModuleRepositoryEditorState();
}

class _ModuleRepositoryEditorState extends State<ModuleRepositoryEditor> {
  late final _name = TextEditingController(text: widget.initial?.name);
  late final _address = TextEditingController(text: widget.initial?.url);
  late bool _enabled = widget.initial?.enabled ?? true;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    super.dispose();
  }

  void _submit() {
    try {
      final source = ModuleSubscription.fromJson({
        'name': _name.text,
        'url': _address.text,
        'enabled': _enabled,
      });
      if (widget.sources.any(
        (item) => item.url == source.url && item.url != widget.initial?.url,
      )) {
        throw FormatException(tr('已添加这个仓库地址'));
      }
      Navigator.pop(context, (value: source));
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  Future<void> _remove() async {
    final accepted = await showDestructiveConfirmation(
      context,
      title: tr('移除 {0}？', [widget.initial!.name]),
      message: tr('已安装的模块会保留，停止检查这个仓库的更新。'),
      action: tr('移除'),
    );
    if (mounted && accepted == true) Navigator.pop(context, (value: null));
  }

  Widget _field(String label, FormTextField input) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 6,
    children: [
      ExcludeSemantics(
        child: Text(label, style: Theme.of(context).textTheme.labelLarge),
      ),
      Semantics(label: label, child: input),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final editing = widget.initial != null;
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(editing ? tr('编辑仓库') : tr('添加仓库')),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            _field(
              tr('仓库名称'),
              FormTextField(
                controller: _name,
                maxLength: 64,
                autofocus: !editing,
                decoration: const InputDecoration(),
              ),
            ),
            _field(
              tr('索引地址'),
              FormTextField(
                controller: _address,
                url: true,
                maxLength: 2048,
                decoration: const InputDecoration(
                  hintText: 'https://…/index.json',
                ),
                onSubmitted: (_) => _submit(),
              ),
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('启用仓库')),
              value: _enabled,
              onChanged: (value) => setState(() => _enabled = value),
            ),
            Text(tr('仅添加信任的仓库。仓库提供的模块会在应用内运行。')),
            if (editing) Text(tr('修改地址不会更改已安装模块的更新来源。')),
            if (_error case final error?)
              Text(error, style: TextStyle(color: colors.error)),
          ],
        ),
      ),
      actions: [
        if (editing)
          FocusRing(
            child: TextButton(
              style: TextButton.styleFrom(foregroundColor: colors.error),
              onPressed: _remove,
              child: Text(tr('移除')),
            ),
          ),
        FocusRing(
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          child: FilledButton(
            onPressed: _submit,
            child: Text(editing ? tr('保存') : tr('添加')),
          ),
        ),
      ],
    );
  }
}

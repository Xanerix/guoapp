import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_video_bindings.dart';
import '../../models.dart';
import '../widgets/choice_panel.dart';

const localVideoExtensions = <String>[
  'mp4',
  'mkv',
  'mov',
  'm4v',
  'avi',
  'ts',
  'm2ts',
  'flv',
  'webm',
  'wmv',
  'mpg',
  'mpeg',
  'rmvb',
  '3gp',
  'm3u8',
];

Future<String?> pickLocalVideoFile(BuildContext context) async {
  try {
    final file = await FilePicker.pickFile(
      dialogTitle: tr('选择本地视频'),
      type: FileType.custom,
      allowedExtensions: localVideoExtensions,
    );
    return file?.path;
  } on PlatformException {
    throw AppFailure(tr('无法打开系统文件选择器，请检查系统权限后重试'));
  }
}

const _episodeGrid = ChoiceGrid(
  phone: 5,
  wide: 6,
  television: 5,
  wideWidth: 460,
  televisionWidth: 440,
);

Future<int?> pickLocalEpisode(
  BuildContext context, {
  required List<Episode> episodes,
  required int selected,
  required Set<int> bound,
}) => showChoicePanel<int>(
  context: context,
  title: tr('把本地视频当作哪一集播放'),
  options: [
    for (final (index, episode) in episodes.indexed)
      ChoiceOption(
        index,
        '${episode.number}',
        translate: bound.contains(episode.number) ? tr('已关联') : null,
      ),
  ],
  selected: selected,
  grid: _episodeGrid,
);

Future<void> showLocalVideoSheet(
  BuildContext context, {
  required Episode episode,
  required LocalVideoBinding binding,
  required VoidCallback onReplace,
  required VoidCallback onRemove,
}) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  useSafeArea: true,
  backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
  builder: (context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('第 {0} 集的本地视频', [episode.number]),
                  style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Text(
                  binding.exists ? binding.fileName : tr('文件已移动或删除'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodySmall?.copyWith(
                    color: binding.exists
                        ? colors.onSurfaceVariant
                        : colors.error,
                  ),
                ),
              ],
            ),
          ),
          ListTile(
            leading: const Icon(Icons.video_file_rounded),
            title: Text(tr('重新选择本地视频')),
            onTap: () {
              Navigator.pop(context);
              onReplace();
            },
          ),
          ListTile(
            leading: const Icon(Icons.link_off_rounded),
            title: Text(tr('解除本地视频关联')),
            onTap: () {
              Navigator.pop(context);
              onRemove();
            },
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  },
);

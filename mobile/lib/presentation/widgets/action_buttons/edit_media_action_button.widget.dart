import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/extensions/translate_extensions.dart';
import 'package:immich_mobile/presentation/pages/editor/media_editor.page.dart';
import 'package:immich_mobile/presentation/widgets/action_buttons/base_action_button.widget.dart';
import 'package:immich_mobile/providers/asset_viewer/asset_viewer.provider.dart';
import 'package:immich_mobile/providers/asset_viewer/video_player_provider.dart';

class EditMediaActionButton extends ConsumerWidget {
  const EditMediaActionButton({super.key});

  static bool supports(BaseAsset asset) => asset.isVideo || (asset.isImage && !asset.isAnimatedImage);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return BaseActionButton(
      iconData: Icons.tune,
      label: 'edit'.t(context: context),
      onPressed: () {
        final asset = ref.read(assetViewerProvider).currentAsset;
        if (asset == null) {
          return;
        }
        if (asset.isVideo) {
          unawaited(ref.read(videoPlayerProvider(asset.heroTag).notifier).pause());
        }
        unawaited(
          Navigator.of(
            context,
            rootNavigator: true,
          ).push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => MediaEditorPage(asset: asset))),
        );
      },
    );
  }
}

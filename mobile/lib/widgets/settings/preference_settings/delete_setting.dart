import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/translate_extensions.dart';
import 'package:immich_mobile/services/app_settings.service.dart';
import 'package:immich_mobile/utils/hooks/app_settings_update_hook.dart';
import 'package:immich_mobile/widgets/settings/setting_group_title.dart';
import 'package:immich_mobile/widgets/settings/settings_switch_list_tile.dart';

class DeleteSetting extends HookConsumerWidget {
  const DeleteSetting({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final deleteLocalWithRemote = useAppSettingsState(AppSettingsEnum.deleteLocalWithRemote);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingGroupTitle(
          title: 'delete_setting_title'.t(context: context),
          icon: Icons.delete_outline_rounded,
        ),
        SettingsSwitchListTile(
          valueNotifier: deleteLocalWithRemote,
          title: 'delete_setting_local_title'.t(context: context),
          subtitle: 'delete_setting_local_subtitle'.t(context: context),
        ),
      ],
    );
  }
}

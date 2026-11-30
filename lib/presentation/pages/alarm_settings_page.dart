import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/presentation/widgets/alarm_settings_block.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/presentation/widgets/settings_kit.dart';
import 'package:auvy/services/alarm_service.dart';

/// Wake up to music, as a page (like Hidden Songs and Recognised Songs beside it
/// in the Library panel) rather than a bottom sheet: sheets opened from a tab sit
/// under the floating mini-player, which would cover their lower rows, and this is
/// a full settings screen with a picker, slider, time wheel and permission
/// warnings. Drawn as Settings' pages are: the page title, then the rows in a
/// card under a group label.
class AlarmSettingsPage extends ConsumerWidget {
  const AlarmSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DynamicBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          bottom: false,
          child: CustomScrollView(
            physics: const BouncingScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: AuvyPageHeader(
                  title: 'Wake up',
                  actions: [
                    if (AlarmService.enabled)
                      Text(AlarmService.timeLabel, style: settingsSubtitleStyle(context)),
                  ],
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                  child: Text(
                    'Start your morning with a song instead of a ringtone. '
                    'Auvy downloads it in advance, so it plays even with no '
                    'connection.',
                    style: settingsSubtitleStyle(context),
                  ),
                ),
              ),
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SettingsGroupLabel('Alarm'),
                      SettingsCard(child: AlarmSettingsBlock()),
                    ],
                  ),
                ),
              ),
              // Clears the mini-player and nav bar so the last row is never
              // pinned under them.
              const SliverToBoxAdapter(child: SizedBox(height: 180)),
            ],
          ),
        ),
      ),
    );
  }
}

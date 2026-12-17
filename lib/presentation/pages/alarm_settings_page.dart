import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/presentation/widgets/alarm_settings_block.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/presentation/widgets/settings_kit.dart';

/// Wake up to music, as a full Flow settings page (beside Hidden Songs and
/// Recognised Songs in Library).
///
/// The page owns the header and scroll shell while [AlarmSettingsBlock] renders
/// the Flow hero time card, live readiness checks, and grouped [SettingsCard]
/// sections so everything stays reactive as toggles and permissions change.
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
            slivers: const [
              SliverToBoxAdapter(
                child: AuvyPageHeader(title: 'Wake up'),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 14),
                  child: AlarmSettingsBlock(),
                ),
              ),
              // Clears the mini-player and nav bar so the last row is never
              // pinned under them.
              SliverToBoxAdapter(child: SizedBox(height: 180)),
            ],
          ),
        ),
      ),
    );
  }
}

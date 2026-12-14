import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Keeps an auto-dispose provider's result for [duration] after its last
/// listener leaves, then lets it go.
///
/// Album, playlist and artist pages are family providers keyed per page. As
/// plain families every page opened stayed in memory for the whole session;
/// as plain auto-dispose ones, going back to a page fetched it again. This is
/// the middle: back within a few minutes is instant, and pages left long ago
/// are freed. Call first thing in the provider body.
void keepFor(AutoDisposeRef ref, Duration duration) {
  final link = ref.keepAlive();
  Timer? timer;
  ref.onCancel(() {
    timer?.cancel();
    timer = Timer(duration, link.close);
  });
  ref.onResume(() => timer?.cancel());
  ref.onDispose(() => timer?.cancel());
}

/// How long a page's data outlives the page.
const Duration kPageKeepAlive = Duration(minutes: 5);

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/providers/keep_for.dart';
import 'package:auvy/providers/search_provider.dart';
import 'package:auvy/services/page_cache_service.dart';

/// The official artist picture for an artist name, resolved lazily.
///
/// Followed artists store whatever image was on screen when they were liked
/// (often a track or album cover). `getArtistData` with a name resolves the
/// YouTube channel and reads its header picture, the same call the artist page
/// and onboarding use, so all three agree.
///
/// `autoDispose` with [keepFor] keeps entries warm while scrolling or switching
/// tabs and releases unmounted artist entries once left behind; resolved URLs
/// are also persisted in [PageCacheService] so revisiting later avoids network
/// lookups.
///
/// Returns '' instead of throwing, so the caller keeps its stored image.
final artistImageProvider =
    FutureProvider.autoDispose.family<String, String>((ref, artistName) async {
  keepFor(ref, kPageKeepAlive);
  final name = artistName.trim();
  if (name.isEmpty) return '';

  final cacheService = PageCacheService();
  final key = 'artist_image:${name.toLowerCase()}';
  final cached = await cacheService.getCachedSection(key);
  if (cached is String && cached.isNotEmpty) return cached;

  try {
    final data = await ref
        .read(searchServiceProvider)
        .getArtistData('', fallbackName: name);
    // Only a real answer is stored. Caching '' would pin a failed lookup for
    // days, so a one-off network blip would leave an artist faceless until it
    // expired — the opposite of the point.
    if (data.image.isNotEmpty) await cacheService.cacheSection(key, data.image);
    return data.image;
  } catch (_) {
    return '';
  }
});

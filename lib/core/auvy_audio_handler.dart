import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/widgets.dart'
    show WidgetsBinding, AppLifecycleState;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:audio_service/audio_service.dart';
import 'package:rxdart/rxdart.dart' show BehaviorSubject, ValueStream;
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/core/native_audio_engine.dart';
import 'package:auvy/core/desktop/desktop_platform.dart';
import 'package:auvy/providers/home_provider.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/core/app_colors.dart' show themedArtSuffix;
import 'package:auvy/data/dummy_data.dart' show LibraryCategory, Song;
import 'package:auvy/services/widget_service.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/services/app_commands.dart';
import 'package:auvy/services/device_presence_service.dart';
import 'package:auvy/services/music_link_resolver.dart';
import 'package:auvy/logic/music_link.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/services/audio_output_service.dart';
import 'package:auvy/logic/library_integrity.dart'
    show kSystemLibraryTitles, kWeeklyDiscoveryTitle, isFreshReserveKey;
import 'package:auvy/logic/track_identity.dart';
import 'package:auvy/services/search_service.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/logic/media_kind.dart';

/// Handles every playback control from outside the app: notification and lock
/// screen, headset buttons, Android Auto, Bluetooth devices, voice search, and the
/// commands Siri, Shortcuts, widgets and tiles send (see [AppCommands]).
///
/// audio_service registers this handler with the OS, which then calls play(),
/// pause(), skipToNext() and so on. It does not play audio itself; it forwards
/// each request to the app's player and mirrors the resulting state back to the
/// system.
///
/// Android sometimes delivers a play() the user never made (a car connecting,
/// a Bluetooth device waking, media resumption after a reboot), so
/// [_shouldIgnoreExternalPlay] decides which requests to honour.
class AuvyAudioHandler extends BaseAudioHandler with QueueHandler {
  final PlayerNotifier _playerNotifier;
  Timer? _idleKillTimer;
  static const Duration _maxIdleDuration = Duration(hours: 1);

  // When the last media-button click was accepted, to debounce repeated clicks
  // (see [click]).
  DateTime? _lastMediaClickAt;

  // Android Auto's "this list changed" (see [subscribeToChildren]), the pending
  // debounce, and the history length it last saw.
  final BehaviorSubject<Map<String, dynamic>> _browseChanged =
      BehaviorSubject.seeded(const {});
  Timer? _browseRefresh;
  int _historyLength = -1;
  String? _historyNewest;

  /// The queue as the car's Queue tab last saw it (length, position, song).
  String _queueSeen = '';

  /// Bounded window of the queue published to the OS media session (Android's
  /// Binder IPC cap is ~1 MB, so huge playlists are windowed around the active
  /// song). `skipToQueueItem` adds `_systemQueueOffset` back to resolve the
  /// real index in `PlayerState.queue`.
  int _systemQueueOffset = 0;
  String _lastSystemQueueSig = '';
  static const int _kMaxSystemQueueItems = 200;
  static const int _kSystemQueueLeadBack = 40;

  /// The last car search's results, for playing one with the rest queued.
  List<Song> _lastSearch = const [];

  // When a click was last turned away because another app was playing. The
  // accessory repeats it every couple of seconds, so it is logged once a while.
  DateTime? _otherAppClickLoggedAt;

  // Signature of the last broadcast. broadcastState() runs on every player state
  // change, so identical broadcasts are skipped to avoid needless platform calls.
  String? _lastBroadcastSig;

  // Where the last broadcast put the track, when, and whether it was moving: the
  // system (lock screen, notification, watch, Bluetooth) moves the progress on
  // from these by itself, so a playing track needs a new broadcast only when the
  // position jumps (see [positionJumped]).
  int _lastBroadcastPosMs = 0;
  int _lastBroadcastAtMs = 0;
  bool _lastBroadcastMoving = false;

  /// Whether [posMs] is off from where the system thinks the track is by more
  /// than a normal tick's drift: a seek, a restart, a heal. The progress itself
  /// is extrapolated by the system from the last broadcast, so broadcasting
  /// every second (four media-session calls a second, fanned out to the lock
  /// screen, watches and Bluetooth headphones) would only repeat what it
  /// already knows.
  @visibleForTesting
  static bool positionJumped({required int lastPosMs, required int lastAtMs, required bool moving,
      required double speed, required int posMs, required int nowMs}) {
    final expected = lastPosMs + (moving ? ((nowMs - lastAtMs) * speed).round() : 0);
    return (posMs - expected).abs() > 2500;
  }

  // True after stop() ended the session. Without it, the next state change would
  // re-post the media notification the user just dismissed. Cleared when playback
  // really restarts.
  bool _stopped = false;

  // Android Auto browse tree. Song entries are 'song/<folder>/<index>', so a tap
  // plays the list it was browsed from as the queue.
  static const String _folderLiked = 'liked';
  static const String _folderTop50 = 'top50';
  static const String _folderDownloads = 'Downloaded';
  static const String _folderCached = 'Cached';
  static const String _folderRecent = 'recent-played';

  /// The folder listing the user's own playlists, and the prefix for one of them.
  static const String _folderPlaylists = 'playlists';

  /// Playlists are addressed by index, not name: media ids are split on '/', and a
  /// playlist named "Chill / Focus" would split wrongly.
  static const String _playlistPrefix = 'pl';

  /// "Shuffle everything in this folder", shown as the first row of each track
  /// list (one tap instead of scrolling a long list while driving).
  static const String _shufflePrefix = 'shuffle';

  /// The car's tabs, Flow's (`AutoBrowseTree`): For You, Library, Playlists
  /// ([_folderPlaylists]) and Queue. Android Auto shows up to four top-level
  /// folders as tabs. 'home' is For You's id from before, still answered for a
  /// car that remembers it.
  static const String _tabForYou = 'for-you';
  static const String _tabHome = 'home';
  static const String _tabLibrary = 'tab-library';
  static const String _folderQueue = 'queue';

  /// For You's lists from the app's home, in the phone's order (Flow's):
  /// Speed dial, Rediscover, Quick picks.
  static const String _homeSpeedDial = 'home/speed-dial';
  static const String _homeRediscover = 'home/rediscover';
  static const String _homeQuickPicks = 'home/quick-picks';

  /// Home's tiles: 'mix/<collection>' plays a collection in order and
  /// 'mix/<collection>/shuffle' shuffled. The collections are the widgets' and
  /// Siri's (see [_playCollection]), so the car starts them the same way.
  static const String _mixPrefix = 'mix';

  /// A row of the last car search, 'search/<index>' (see [search]).
  static const String _searchPrefix = 'search';

  // How Android Auto lays out a folder's children, set on the folder: its
  // browsable children (_kBrowsableStyle) or its playable ones (_kPlayableStyle),
  // as a list (1) or a grid (2). Items sharing a group title are shown under it.
  static const String _kBrowsableStyle = 'android.media.browse.CONTENT_STYLE_BROWSABLE_HINT';
  static const String _kPlayableStyle = 'android.media.browse.CONTENT_STYLE_PLAYABLE_HINT';
  static const String _kGroupTitle = 'android.media.browse.CONTENT_STYLE_GROUP_TITLE_HINT';
  static const int _kList = 1;
  static const int _kGrid = 2;

  /// A row drawn as the app's Library menu row: the item's icon (a white
  /// vector the car tints) beside its title.
  static const int _kCategoryList = 3;

  /// Shows the car's "downloaded" mark on a song (2 = downloaded).
  static const String _kDownloadStatus = 'android.media.extra.DOWNLOAD_STATUS';

  /// The address CarArtProvider serves the library's collection tiles from (the
  /// car can't open the app's own images; see [_tile]).
  static const String _kTileAuthority = 'content://com.auvy.app.carart';

  /// Mirrors isPlaying so the listener below reacts only to play/pause changes,
  /// not to every state write.
  bool _wasPlaying = false;

  /// True once playback has started in this process. Distinguishes a live app from
  /// a process Android restarted just to deliver a stray media key.
  bool _playedInThisProcess = false;

  /// When playback last stopped for a reason other than the listener pausing in
  /// the app: a headset or lock-screen pause, Android taking audio focus, a
  /// device change. See [isEarbudBounce].
  DateTime? _autoPausedAt;

  /// When [pause] last ran (headset, lock screen, Siri, a widget). Its toggle
  /// stamps the in-app "deliberate" pause too, so this is what tells them apart.
  DateTime? _externalPauseAt;

  /// Whether Android Auto is showing Auvy right now. Checked every 10 s:
  /// while it is, the buttons follow the car's layout (see broadcastState).
  bool _inCar = false;

  /// The playlist the car's "+" adds to: the one last picked in the car's
  /// "Add to playlist" list (kept across launches).
  String? _carAddTarget;
  static const String carAddTargetKey = 'auvy_car_add_target';
  static AuvyAudioHandler? _activeInstance;

  /// Clears the remembered car playlist target on account reset so the
  /// outgoing account's playlist name never leaks to the next account.
  static void clearCarAddTarget() {
    final inst = _activeInstance;
    if (inst == null) return;
    inst._carAddTarget = null;
    inst._lastBroadcastSig = null;
  }

  /// The car's "Add to playlist" list (top of the Queue tab) and its rows.
  static const String _folderAddTo = 'addto';
  static const String _addToNew = 'addto/new';
  static const String _addToPrefix = 'addto/pl/';

  void _checkCar() async {
    final now = await NativeAudioEngine.androidAutoConnected();
    if (now == _inCar) return;
    _inCar = now;
    _lastBroadcastSig = null;
    broadcastState();
  }

  AuvyAudioHandler(this._playerNotifier) {
    _activeInstance = this;
    // Android Auto only exists on Android; avoid a 10 s channel wake-up on iOS/desktop.
    if (Platform.isAndroid) {
      // Lives as long as the handler (the whole process). Skip idle wake-ups
      // when paused/stopped and not in a car; play() and getChildren() probe
      // immediately when Android Auto connects.
      Timer.periodic(const Duration(seconds: 10), (_) {
        if (!_inCar && (_stopped || !_playerNotifier.currentState.isPlaying)) {
          return;
        }
        _checkCar();
      });
      _checkCar();
    }
    SharedPreferences.getInstance().then((p) {
      _carAddTarget = p.getString(carAddTargetKey);
    }).catchError((_) {});
    // Tell Android Auto when what it shows has changed: the library (likes,
    // playlists, downloads) and, below, Recently Played.
    try {
      _playerNotifier.ref.listen(libraryProvider, (_, __) => _scheduleBrowseRefresh());
    } catch (_) {}
    // For You shows the home's lists: refresh when they're built or rebuilt.
    try {
      _playerNotifier.ref.listen<String>(
          homeProvider.select((h) =>
              '${h.speedDial.length}:${h.forgottenFavorites.length}:${h.quickPicks.length}:'
              '${h.quickPicks.isEmpty ? '' : h.quickPicks.first.id}'),
          (_, __) => _scheduleBrowseRefresh());
    } catch (_) {}
    // Push player state changes to the lock screen and notification.
    _playerNotifier.addListener((state) {
       // The newest entry too: history is capped, so once full its length
       // never changes and Recently Played in the car went stale.
       final newest = state.history.isEmpty ? null : state.history.first.id;
       if (state.history.length != _historyLength || newest != _historyNewest) {
         _historyLength = state.history.length;
         _historyNewest = newest;
         _scheduleBrowseRefresh();
       }
       // The Queue tab and OS media session queue follow live queue edits
       // (reorders, shuffles, additions, removals, skips), not only track changes.
       final queueChanged = !_stopped &&
           syncSystemQueue(state.queue, state.currentIndex);
       final queueNow =
           '${state.queue.length}:${state.currentIndex}:${state.currentSong?.id}';
       if (queueChanged || queueNow != _queueSeen) {
         _queueSeen = queueNow;
         _scheduleBrowseRefresh();
       }
       // Record real listening activity on both play and pause; pausing then pressing
       // play on headphones is the case the resume window exists for.
       if (state.isPlaying != _wasPlaying) {
         _wasPlaying = state.isPlaying;
         if (state.isPlaying) _playedInThisProcess = true;
         if (!state.isPlaying) {
           // A pause from inside the app stamps lastDeliberatePauseAt a moment
           // before isPlaying turns false; anything else is a pause the
           // listener didn't make here.
           final now = DateTime.now();
           bool recent(DateTime? t) => t != null && now.difference(t) < const Duration(seconds: 2);
           final byTap = !recent(_externalPauseAt) && recent(_playerNotifier.lastDeliberatePauseAt);
           _autoPausedAt = byTap ? null : now;
         }
         markUserPlayback();
         // The idle shutdown timer follows the player state rather than which control
         // was used. In-app play/pause bypasses this handler, so arming and cancelling
         // the timer only in the handler's own methods could stop the service mid-track.
         // The per-method calls below remain as an earlier, harmless trigger.
         if (state.isPlaying) {
           _cancelIdleKillTimer();
         } else if (!_stopped) {
           _scheduleIdleKillTimer();
         }
       }
       broadcastState();
    });
    // Home-screen widget: receive its like taps. State pushes happen in
    // broadcastState.
    WidgetService.configure();
    WidgetService.onToggleLike = _toggleLikeFromSystem;
    // Siri, Shortcuts, widgets, Control Center, the Quick Settings tile and the
    // icon's shortcuts. See AppCommands.
    AppCommands.attachPlayback(_runCommand);
    // Your other phones' controls (the output sheet's "Your other devices").
    // Only the commands DevicePresenceService lets through reach here; a
    // take-over never comes from AppCommands.
    DevicePresenceService.instance.onCommand = (name, args) async {
      if (name == 'takeOver') {
        final h = args['handoff'];
        if (h is Map) await _playerNotifier.takeOverHandoff(Map<String, dynamic>.from(h));
        return;
      }
      await _runCommand(name, args);
    };
    _publishPlaylists();
    try {
      _playerNotifier.ref.listen(
        libraryProvider.select((l) => l.playlistSongs.keys.join('\n')),
        (_, __) => _publishPlaylists(),
      );
      // A new accent repaints the widgets' play button straight away, and the
      // car's tiles (they are drawn in it).
      _playerNotifier.ref.listen(themeProvider, (_, __) {
        _lastBroadcastSig = null;
        broadcastState();
        _scheduleBrowseRefresh();
      });
    } catch (_) {
      // No live library to follow (a test container); the startup list stands.
    }
  }

  /// Where the song is playing from, for the widgets' small label: the
  /// playlist or album, or what the autoplay picked it for ("Based on …").
  String _widgetContext(PlayerState state) {
    final title = (state.contextTitle ?? '').trim();
    if (title.isNotEmpty) return title;
    return (state.locationName ?? '').trim();
  }

  /// The accent the widgets draw their play button in: the user's chosen
  /// colour, as an ARGB int.
  int? _widgetAccent() {
    try {
      return _playerNotifier.ref.read(themeProvider).toARGB32();
    } catch (_) {
      return null;
    }
  }

  // --- Commands from outside the app's screens (AppCommands) ---

  String? _lastPublishedPlaylists;

  /// Sends the playlist names to native when they change, for Siri's playlist
  /// picker and Android's pinned shortcuts.
  void _publishPlaylists() {
    final names = _playlistNames();
    final sig = names.join('\n');
    if (sig == _lastPublishedPlaylists) return;
    _lastPublishedPlaylists = sig;
    AppCommands.publishPlaylists(names);
  }

  /// Runs a playback command and returns what Siri should say (null: nothing,
  /// the system's now-playing speaks for itself).
  Future<String?> _runCommand(String name, Map<String, dynamic> args) async {
    if (name == 'playCollection' || name == 'playPlaylist' || name == 'searchPlay') {
      try {
        await _playerNotifier.ref
            .read(libraryProvider.notifier)
            .firstLoad
            .timeout(const Duration(seconds: 6));
      } catch (_) {/* play what there is */}
    }
    final source = switch ((args['from'] ?? '').toString()) {
      'siri' => 'Siri',
      'widget' => 'Widget',
      'control' => 'Control Center',
      'tile' => 'Quick Settings',
      'voice' => 'Voice search',
      'connect' => 'Another device',
      _ => 'Shortcut',
    };
    final current = _playerNotifier.currentState.currentSong;
    switch (name) {
      case 'togglePlay':
        if (_playerNotifier.currentState.isPlaying ||
            _playerNotifier.currentState.isLoading) {
          _pauseFrom = source;
          await pause();
          return 'Paused';
        }
        return _resumeOnRequest();
      case 'play':
        if (_playerNotifier.currentState.isPlaying ||
            _playerNotifier.currentState.isLoading) {
          return null;
        }
        return _resumeOnRequest();
      case 'pause':
        if (!_playerNotifier.currentState.isPlaying &&
            !_playerNotifier.currentState.isLoading) {
          return null;
        }
        _pauseFrom = source;
        await pause();
        return 'Paused';
      case 'next':
        if (current == null) return 'Nothing is playing';
        await skipToNext();
        return null;
      case 'previous':
        if (current == null) return 'Nothing is playing';
        await skipToPrevious();
        return null;
      case 'toggleLike':
        if (current == null) return 'Nothing is playing';
        _toggleLikeFromSystem();
        return _isSongLiked(current.id)
            ? 'Added ${current.title} to Liked Songs'
            : 'Removed ${current.title} from Liked Songs';
      case 'playCollection':
        return _playCollection((args['id'] ?? '').toString(),
            shuffle: args['shuffle'] == true, source: source);
      case 'playPlaylist':
        final wanted = (args['name'] ?? '').toString();
        // The library's own lists by their shown names (a pinned shortcut for
        // "Downloads" carries that name, not the folder key).
        final builtIn = switch (wanted.trim().toLowerCase()) {
          'downloads' => 'downloads',
          'weekly discovery' => 'weekly',
          'my top 50' => 'top50',
          _ => null,
        };
        if (builtIn != null) {
          return _playCollection(builtIn, shuffle: args['shuffle'] == true, source: source);
        }
        final key = _findPlaylistKey(wanted);
        if (key == null) return "Couldn't find a playlist called $wanted";
        if (key == _folderLiked) {
          return _playCollection('liked', shuffle: args['shuffle'] == true, source: source);
        }
        return _playList(key, _songsForFolder(key), shuffle: args['shuffle'] == true, source: source);
      case 'searchPlay':
        final query = (args['query'] ?? '').toString().trim();
        if (query.isEmpty) return 'What should I play?';
        return await _playFromQuery(query, source: source) ?? "Couldn't find $query";
      case 'openLink':
        return _openLinkInBackground((args['url'] ?? '').toString());
    }
    return null;
  }

  /// Resumes because the listener asked (Siri, a widget, a tile): no
  /// stray-press guard, since none of these can be pressed by accident from
  /// another device. With nothing loaded, picks up the last song played.
  Future<String?> _resumeOnRequest() async {
    _cancelIdleKillTimer();
    _stopped = false;
    final state = _playerNotifier.currentState;
    if (state.currentSong == null) {
      await playFromMediaId(_resumeMediaId);
      final now = _playerNotifier.currentState.currentSong;
      return now == null ? 'Nothing to resume yet' : 'Playing ${now.title}';
    }
    if (!state.isPlaying && !state.isLoading) _playerNotifier.togglePlay(haptic: false);
    broadcastState();
    return null;
  }

  Future<String> _playCollection(String id, {required bool shuffle, required String source}) async {
    switch (id) {
      case 'liked':
        return _playList('Liked Songs', _songsForFolder(_folderLiked), shuffle: shuffle, source: source);
      case 'weekly':
        return _playList(kWeeklyDiscoveryTitle, _songsForFolder(kWeeklyDiscoveryTitle),
            shuffle: shuffle, source: source);
      case 'top50':
        return _playList('My Top 50', _songsForFolder(_folderTop50), shuffle: shuffle, source: source);
      case 'downloads':
        // The library's own name as the context, so "playing from" matches
        // the Downloads row.
        return _playList('Downloads', _songsForFolder(_folderDownloads),
            shuffle: shuffle, source: source);
      case 'recent':
        return _playList('Recently played', _songsForFolder(_folderRecent),
            shuffle: shuffle, source: source, contextKey: 'Recently played');
      case 'library':
        // Always shuffled: in order it would just be Liked Songs followed by the
        // first playlist.
        return _playList('your library', _librarySongs(),
            shuffle: true, source: source, contextKey: 'Library');
    }
    return "Auvy doesn't have that list";
  }

  /// Plays [songs] the way the playlist page does, so the queue context (and
  /// what "playing from" says) is the same whichever way it was started.
  Future<String> _playList(String label, List<Song> songs,
      {required bool shuffle, required String source, String? contextKey}) async {
    if (songs.isEmpty) {
      return label == 'your library' ? 'Your library is empty' : '$label is empty';
    }
    final queue = List<Song>.from(songs);
    if (shuffle) queue.shuffle();
    _cancelIdleKillTimer();
    _stopped = false;
    final key = contextKey ?? label;
    await _playerNotifier.playSong(queue.first,
        newQueue: queue,
        index: 0,
        source: source,
        locationName: label,
        contextId: key,
        contextType: 'playlist',
        contextTitle: label);
    return shuffle ? 'Shuffling $label' : 'Playing $label';
  }

  /// The library key for a playlist the listener named: exact (ignoring case)
  /// first, then the closest one containing it.
  String? _findPlaylistKey(String wanted) {
    final w = wanted.trim().toLowerCase();
    if (w.isEmpty) return null;
    if (w == 'liked songs' || w == 'liked' || w == 'my likes') return _folderLiked;
    final names = [..._playlistNames(), kWeeklyDiscoveryTitle, 'My Top 50'];
    for (final n in names) {
      if (n.toLowerCase() == w) return n;
    }
    final partial = names.where((n) => n.toLowerCase().contains(w) || w.contains(n.toLowerCase())).toList()
      ..sort((a, b) => a.length.compareTo(b.length));
    return partial.isEmpty ? null : partial.first;
  }

  Future<String> _openLinkInBackground(String text) async {
    if (ListeningPolicy.offlineMode) {
      return "Offline Mode is on — can't open links right now";
    }
    final link = MusicLink.find(text);
    if (link == null) return "That isn't a Spotify, Apple Music or YouTube link";
    try {
      final library = _playerNotifier.ref.read(libraryProvider.notifier);
      final resolver = MusicLinkResolver(library);
      final resolved = await resolver.resolve(link);
      final played = await MusicLinkPlayer(resolver, _playerNotifier, library).play(resolved);
      return played ? 'Playing ${resolved.title}' : "Couldn't find those songs on YouTube Music";
    } on MusicLinkException catch (e) {
      return e.message;
    }
  }

  /// Toggles the current track's like from the notification or widget heart, then
  /// re-broadcasts so both icons update.
  void _toggleLikeFromSystem() {
    final song = _playerNotifier.currentState.currentSong;
    if (song == null) return;
    try {
      _playerNotifier.ref.read(libraryProvider.notifier).toggleSongLike(song);
    } catch (_) {
      return;
    }
    _lastBroadcastSig = null; // like isn't in the player state — force re-send
    broadcastState();
  }

  /// The notification heart is a setRating control (see broadcastState).
  @override
  Future<void> setRating(Rating rating, [Map<String, dynamic>? extras]) async {
    _toggleLikeFromSystem();
  }

  @override
  Future<dynamic> customAction(String name, [Map<String, dynamic>? extras]) async {
    if (name == 'toggleLike') {
      _toggleLikeFromSystem();
      return null;
    }
    // The notification's repeat button, using the same method as the player page.
    if (name == 'cycleRepeat') {
      _playerNotifier.cycleRepeatMode();
      return null;
    }
    if (name == 'carPlus') {
      _carPlus();
      return null;
    }
    if (name == 'toggleShuffle') {
      _playerNotifier.toggleShuffle();
      broadcastState();
      return null;
    }
    return super.customAction(name, extras);
  }

  // --- Background control overrides ---

  /// The play/pause media button. The default toggles on every click.
  ///
  /// On Android, audio_service turns an accessory's PAUSE and PLAY keys into
  /// this same click (it can't tell them from a toggle), so a PAUSE could start
  /// Auvy. With another app playing a video over Bluetooth, a headset can send
  /// PAUSE every second or two to the session that last played (Auvy), and each
  /// one flipped Auvy between playing and paused. So:
  ///  • a click that would START Auvy while another app is audible is ignored
  ///    (Bluetooth routes keys to the last media session, not to what's playing,
  ///    and starting over another app is never what that press meant);
  ///  • and only the first click in a one-second window counts.
  /// Notification and lock-screen buttons don't come through here (they call
  /// [play] and [pause] directly), so they still work over another app.
  @override
  Future<void> click([MediaButton button = MediaButton.media]) async {
    if (button == MediaButton.media) {
      final now = DateTime.now();
      final last = _lastMediaClickAt;
      _lastMediaClickAt = now;
      if (last != null && now.difference(last) < const Duration(milliseconds: 1000)) {
        print('media controls: repeated ${button.name} click within 1 s ignored');
        return; // swallow the spurious repeated click
      }
      if (!_playerNotifier.currentState.isPlaying &&
          await NativeAudioEngine.otherAppIsPlaying()) {
        final logged = _otherAppClickLoggedAt;
        if (logged == null || now.difference(logged) > const Duration(seconds: 30)) {
          _otherAppClickLoggedAt = now;
          print('STOP: Ignoring a headset play/pause click while another app is '
              'playing (it would start Auvy over it; further ones are not logged '
              'for 30 s)');
        }
        return;
      }
    }
    print('media controls: ${button.name} button click (headset or accessory)');
    return super.click(button);
  }

  /// When an external PLAY was last ignored because Auvy had been idle longer
  /// than [_kResumeWindow]. A deliberate second press shortly after overrides
  /// the idle guard (a stray multipoint Bluetooth key fires once; a human who
  /// gets silence presses Play again).
  DateTime? _ignoredIdlePlayAt;

  /// True when the PLAY currently being handled came from an on-screen Android
  /// media UI controller (notification shade, lock screen, launcher widget).
  bool _lastPlayWasFromUi = false;

  /// Minimum spacing for a deliberate second press after an idle rejection so a
  /// duplicate hardware bounce firing within a single click isn't mistaken for
  /// a human tapping again.
  static const Duration kIdleRepressMin = Duration(milliseconds: 200);

  /// Window in which a second external PLAY after an idle rejection is treated
  /// as deliberate and honoured.
  static const Duration kIdleRepressWindow = Duration(seconds: 10);

  /// Whether a PLAY at [now] is a deliberate second press after an idle
  /// rejection at [ignoredAt].
  static bool isIdleRepress({required DateTime? ignoredAt, required DateTime now}) {
    if (ignoredAt == null) return false;
    final since = now.difference(ignoredAt);
    return since >= kIdleRepressMin && since < kIdleRepressWindow;
  }

  /// Built-in speaker or HDMI: no Bluetooth or wired headset is attached, so an
  /// external PLAY can only come from an on-screen system control (iOS Lock
  /// Screen / Control Center / Dynamic Island, Android media card), never a
  /// stray multipoint headset key.
  static bool isNonHeadsetRoute(String? route) =>
      route == 'speaker' || route == 'hdmi';

  /// Rejects a PLAY that was not meant for Auvy.
  ///
  /// Every call to [play] comes from outside the app (in-app play/pause goes
  /// straight to `PlayerNotifier.togglePlay()`). A Bluetooth headset connected to
  /// both a phone and a computer sends its play key to both, so pressing play for
  /// the computer can start Auvy on the phone.
  ///
  /// `isMusicActive()` only knows about this device, so it cannot detect audio
  /// coming from the other host. The main signal is how recently the user was
  /// listening: a genuine "resume on my headphones" follows a recent pause, while a
  /// misrouted key arrives with no recent listening. The last-listening time is
  /// persisted so a real resume still works after Android kills the process.
  Future<bool> _shouldIgnoreExternalPlay() async {
    _lastPlayWasFromUi = false;
    final state = _playerNotifier.currentState;

    // Already playing, nothing to guard.
    if (state.isPlaying) return false;

    // Nothing loaded: a play with no track would only wake an unused process.
    if (state.currentSong == null) {
      print('STOP: Ignoring external PLAY: nothing loaded to play');
      return true;
    }

    // The app is in the foreground, so the user is here: trust them.
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      return false;
    }

    // Desktop (macOS / Windows): Auvy only runs when explicitly opened; keyboard
    // media keys, macOS Control Center, and the Windows media flyout are always
    // deliberate even when another window has focus or after hours paused.
    if (DesktopPlatform.isComputer) return false;

    // Android Auto or iOS CarPlay is connected: the car's screen is where the
    // user is, and its play button is as deliberate as the app's. Without this,
    // the car's play button was refused when the app had been idle a long while.
    if (await NativeAudioEngine.androidAutoConnected()) return false;
    if (Platform.isIOS && await AudioOutputService.isCarMode()) return false;

    // An on-screen Android media controller (notification shade, lock screen
    // media player, launcher widget) tapped Play directly — never a stray
    // multipoint Bluetooth headset key.
    if (await NativeAudioEngine.consumeRecentPlayFromUi()) {
      _lastPlayWasFromUi = true;
      return false;
    }

    // On mobile when no Bluetooth or wired headset is attached (built-in
    // speaker or HDMI), an external PLAY cannot be a stray multipoint headset
    // key — it came from the iOS Lock Screen / Control Center / Dynamic Island
    // or Android's media controls.
    if (isNonHeadsetRoute(await AudioOutputService.currentRoute())) {
      _lastPlayWasFromUi = true;
      return false;
    }

    // This process has been playing: trust the press.
    //
    // Checking `isMusicActive()` here would misread Auvy's own output (which lingers
    // for a moment after pausing) as another app playing, and drop a real press from
    // the notification. The misrouted-key case is a restarted or never-played
    // process, handled below.
    if (_playedInThisProcess) return false;

    // The "start from headset button" setting. Checked after the trust above,
    // because notification buttons arrive as the same media-button events as a
    // headset press and would otherwise be blocked too.
    if (!ListeningPolicy.allowExternalPlayStart) {
      // On iOS, Lock Screen / Control Center taps with AirPods/headphones
      // connected are indistinguishable from headset keys, so honour a
      // deliberate second press within kIdleRepressWindow instead of locking
      // out the iOS Lock Screen forever.
      if (Platform.isIOS) {
        final now = DateTime.now();
        if (isIdleRepress(ignoredAt: _ignoredIdlePlayAt, now: now)) {
          _ignoredIdlePlayAt = null;
          print('media controls: second PLAY on iOS with headset toggle off — treating as deliberate');
          return false;
        }
        _ignoredIdlePlayAt = now;
      }
      print('STOP: Ignoring external PLAY: "Start from headset button" is off '
          'and nothing has played in this process');
      return true;
    }

    // Another app on this device owns the output.
    if (await NativeAudioEngine.isMusicActive()) {
      print('STOP: Ignoring external PLAY: another app on this device is already '
          'playing (misrouted media button)');
      return true;
    }

    final now = DateTime.now();
    final lastUse = await _lastUserPlaybackAt();
    if (lastUse == null) {
      if (isIdleRepress(ignoredAt: _ignoredIdlePlayAt, now: now)) {
        _ignoredIdlePlayAt = null;
        print('media controls: second PLAY after idle rejection — treating as deliberate');
        return false;
      }
      _ignoredIdlePlayAt = now;
      // No playback in this process and no recent history: almost certainly a
      // resumption restart triggered by a stray key.
      print('STOP: Ignoring external PLAY: no recent playback by this user '
          '(press play again within ${kIdleRepressWindow.inSeconds}s to start anyway)');
      return true;
    }
    final idle = now.difference(lastUse);
    if (idle > _kResumeWindow) {
      if (isIdleRepress(ignoredAt: _ignoredIdlePlayAt, now: now)) {
        _ignoredIdlePlayAt = null;
        print('media controls: second PLAY after idle rejection — treating as deliberate');
        return false;
      }
      _ignoredIdlePlayAt = now;
      print('STOP: Ignoring external PLAY: Auvy has been idle for '
          '${idle.inMinutes}m (> ${_kResumeWindow.inMinutes}m) and is not in the '
          'foreground — treating as a misrouted media button '
          '(press play again within ${kIdleRepressWindow.inSeconds}s to start anyway)');
      return true;
    }
    _ignoredIdlePlayAt = null;
    return false;
  }

  /// How soon after a pause nobody made in the app a headset PLAY is taken for
  /// the earbud's own doing: earbuds that send one do so about 2.7 to 5.9 s
  /// after the pause, on iPhone and Android alike.
  static const Duration kEarbudBounceWindow = Duration(seconds: 7);

  /// Sooner than this, a PLAY after the pause is a press: the buds' own come
  /// 2.7 s and more after it, and a listener re-pressing a headset button is
  /// quicker (often under 2 s).
  static const Duration kEarbudBounceMin = Duration(milliseconds: 2500);

  /// How soon after an ignored PLAY another one shows the first was a press.
  /// An earbud's own PLAY comes once, as it goes into its case; a listener whose
  /// press did nothing presses again within seconds.
  static const Duration kRepressWindow = Duration(seconds: 12);

  /// Headsets whose quick PLAY after a pause has turned out to be a press,
  /// by name. Learned on the device, so it is not backed up.
  static const String kPressNotBounceDevicesKey = 'auvy_press_not_bounce_devices';

  /// Whether a headset PLAY now is an earbud sensor rather than a press: the
  /// setting is on, headphones are the output, the headset has not shown that
  /// its quick plays are presses ([knownPresser]), and playback stopped between
  /// [kEarbudBounceMin] and [kEarbudBounceWindow] ago for a reason other than
  /// the listener pausing in the app.
  static bool isEarbudBounce({
    required bool enabled,
    required DateTime? autoPausedAt,
    required DateTime now,
    required String? route,
    bool knownPresser = false,
  }) {
    if (!enabled || autoPausedAt == null || knownPresser) return false;
    if (route != 'bluetooth' && route != 'headphones' && route != 'usb') return false;
    final since = now.difference(autoPausedAt);
    return since >= kEarbudBounceMin && since < kEarbudBounceWindow;
  }

  /// Whether a PLAY at [now] is the listener pressing again after the PLAY
  /// ignored at [ignoredAt] did nothing.
  static bool isRepress({required DateTime? ignoredAt, required DateTime now}) {
    if (ignoredAt == null) return false;
    final since = now.difference(ignoredAt);
    return !since.isNegative && since < kRepressWindow;
  }

  /// When the last PLAY was ignored as an earbud's own, and on which headset.
  DateTime? _bouncedPlayAt;
  String? _bouncedPlayDevice;

  /// The headset playing now, by its name; null when it has none to give
  /// (an iPhone, or no headset).
  static Future<String?> _currentHeadsetName(String? route) async {
    if (route == null) return null;
    final outputs = (await AudioOutputService.list()).where((o) => o.kind == route).toList();
    if (outputs.isEmpty) return null;
    final current = outputs.firstWhere((o) => o.isDefault, orElse: () => outputs.first);
    final name = current.name.trim();
    return name.isEmpty ? null : name;
  }

  static Future<Set<String>> _knownPressers() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(kPressNotBounceDevicesKey) ?? const <String>[]).toSet();
    } catch (_) {
      return <String>{};
    }
  }

  /// A PLAY that follows one this handler ignored: the first was a press, so
  /// this headset's quick plays are presses from now on.
  Future<void> _learnFromRepress() async {
    final ignoredAt = _bouncedPlayAt;
    final device = _bouncedPlayDevice;
    _bouncedPlayAt = null;
    _bouncedPlayDevice = null;
    if (!isRepress(ignoredAt: ignoredAt, now: DateTime.now()) || device == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final known = (prefs.getStringList(kPressNotBounceDevicesKey) ?? const <String>[]).toSet();
      if (known.add(device)) {
        await prefs.setStringList(kPressNotBounceDevicesKey, known.toList());
        // Not named: a headset's name often carries its owner's ("Ann's
        // headphones"), and this log is exported to be shared.
        print('headset: pressed again after an ignored PLAY — its quick plays are '
            'presses, so they are no longer taken for an earbud');
      }
    } catch (_) {}
  }

  Future<bool> _isEarbudBounceNow() async {
    if (_lastPlayWasFromUi || DesktopPlatform.isComputer) return false;
    final pausedAt = _autoPausedAt;
    if (pausedAt == null || !ListeningPolicy.ignoreEarbudBounce) return false;
    final route = await AudioOutputService.currentRoute();
    final device = await _currentHeadsetName(route);
    final knownPresser = device != null && (await _knownPressers()).contains(device);
    final now = DateTime.now();
    if (!isEarbudBounce(
        enabled: ListeningPolicy.ignoreEarbudBounce,
        autoPausedAt: pausedAt,
        now: now,
        route: route,
        knownPresser: knownPresser)) {
      return false;
    }
    print('STOP: Ignoring headset PLAY ${now.difference(pausedAt).inMilliseconds} ms after a pause '
        "nobody made in the app (an earbud going into its case or back in, not a press). "
        'Pressing play again plays, and teaches Auvy that this headset was pressed. '
        'Settings → Playback → "Ignore earbud play after a pause" turns this off.');
    // Said once: a second press after this one is honoured, and learned from.
    _autoPausedAt = null;
    _bouncedPlayAt = now;
    _bouncedPlayDevice = device;
    broadcastState();
    return true;
  }

  /// How long after the user's last playback an external PLAY is still honoured:
  /// long enough to pause, walk away and resume from the headset; short enough that
  /// a stray key later in the day cannot start the app.
  static const Duration _kResumeWindow = Duration(minutes: 30);

  static const String _kLastPlaybackPref = 'auvy_last_playback_at';

  /// Persisted, because Android media resumption starts from a fresh process where
  /// an in-memory value would be empty.
  Future<DateTime?> _lastUserPlaybackAt() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ms = prefs.getInt(_kLastPlaybackPref);
      if (ms == null) return null;
      return DateTime.fromMillisecondsSinceEpoch(ms);
    } catch (_) {
      return null;
    }
  }

  /// Recorded whenever playback runs, so the window measures real listening.
  static Future<void> markUserPlayback() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(
          _kLastPlaybackPref, DateTime.now().millisecondsSinceEpoch);
    } catch (_) {
      // A missed stamp only costs one rejected resume, never a wrong play.
    }
  }

  /// Whether a resume nobody asked for (play when a device connects) is plausible.
  ///
  /// Stricter than [_shouldIgnoreExternalPlay]: a device connection is not a
  /// gesture aimed at Auvy, so the media-button setting does not apply here, and a
  /// live session is required rather than trusted.
  Future<bool> unsolicitedResumeIsPlausible() async {
    // Another app is already playing through the new device; don't start on top.
    // Safe to check here because it runs after the route settles and only when Auvy
    // has been paused since before the connection.
    if (await NativeAudioEngine.isMusicActive()) {
      print('STOP: not resuming on device connect: another app on this device '
          'already owns the output');
      return false;
    }

    // Requires playback in this process. Unlike a button press, a device
    // connection must not revive an app the user closed, so persisted history is
    // not accepted here.
    if (!_playedInThisProcess) {
      print('STOP: not resuming on device connect: nothing has played in this '
          'process, so there is no session to continue — a device connection is '
          'not a request aimed at Auvy');
      return false;
    }
    return true;
  }

  @override
  Future<void> play() async {
    if (Platform.isAndroid) _checkCar();
    await _awaitRestoredTrack();
    if (await _shouldIgnoreExternalPlay()) {
      // Re-sync paused state to OS controls so iOS Lock Screen / Control Center
      // does not linger in an optimistic playing/spinner state on a rejected tap.
      if (!_stopped) {
        _lastBroadcastSig = null;
        broadcastState();
      }
      return;
    }
    _ignoredIdlePlayAt = null;
    if (await _isEarbudBounceNow()) return;
    // A PLAY right after one that was ignored: that one was a press.
    if (_bouncedPlayAt != null) unawaited(_learnFromRepress());
    // Logged like pause() below: without it, music an earbud started looked the
    // same in the activity log as music that started by itself.
    if (!_playerNotifier.currentState.isPlaying &&
        !_playerNotifier.currentState.isLoading) {
      print('media controls: play (headset, notification, lock screen or watch)');
    }
    _cancelIdleKillTimer();
    _stopped = false;
    // Only resume when actually paused and not already loading. Calling
    // togglePlay() while loading would abort and restart stream resolution.
    if (!_playerNotifier.currentState.isPlaying &&
        !_playerNotifier.currentState.isLoading) {
      _playerNotifier.togglePlay();
    }
    broadcastState();
  }

  /// Cold media-resumption start: AudioService may replay a queued Play before
  /// `_initPersistence()` finishes restoring `currentSong` and the queue.
  Future<void> _awaitRestoredTrack() async {
    if (_playerNotifier.currentState.currentSong != null) return;
    await _playerNotifier.persistenceReady
        .timeout(const Duration(seconds: 4), onTimeout: () {});
  }

  /// Who is pausing, for the log line in [pause]: set by [_runCommand] for Siri
  /// and the widgets, which reach [pause] the same way a headset does.
  String _pauseFrom = 'headset, notification, lock screen or watch';

  @override
  Future<void> pause() async {
    _externalPauseAt = DateTime.now();
    final from = _pauseFrom;
    _pauseFrom = 'headset, notification, lock screen or watch';
    if (_playerNotifier.currentState.isPlaying ||
        _playerNotifier.currentState.isLoading) {
      // Only external controls reach here, so this line tells a pause the listener
      // asked for from one that "happened by itself".
      print('media controls: pause ($from)');
      _playerNotifier.togglePlay();
    }
    _scheduleIdleKillTimer();
    broadcastState();
  }

  @override
  Future<void> skipToNext() async {
    _cancelIdleKillTimer();
    await _playerNotifier.playNext();
  }

  @override
  Future<void> skipToPrevious() async {
    _cancelIdleKillTimer();
    await _playerNotifier.playPrevious();
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    final q = _playerNotifier.currentState.queue;
    final targetIndex = _systemQueueOffset + index;
    if (targetIndex < 0 || targetIndex >= q.length) return;
    _cancelIdleKillTimer();
    _stopped = false;
    _playerNotifier.jumpToQueueIndex(targetIndex);
  }

  @override
  Future<void> seek(Duration position) async {
    // Goes through the notifier's seek so the in-app and system seek bars both jump
    // at once.
    _lastBroadcastSig = null;
    _playerNotifier.seek(position);
    broadcastState();
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    final targetMode = switch (repeatMode) {
      AudioServiceRepeatMode.none => RepeatMode.off,
      AudioServiceRepeatMode.one => RepeatMode.one,
      AudioServiceRepeatMode.all || AudioServiceRepeatMode.group => RepeatMode.all,
    };
    print('AuvyAudioHandler: setRepeatMode $repeatMode -> $targetMode');
    _playerNotifier.setRepeatMode(targetMode);
    broadcastState();
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    final targetShuffle = shuffleMode != AudioServiceShuffleMode.none;
    print('AuvyAudioHandler: setShuffleMode $shuffleMode -> targetShuffle=$targetShuffle');
    if (_playerNotifier.currentState.isShuffle != targetShuffle) {
      _playerNotifier.toggleShuffle();
      broadcastState();
    }
  }

  @override
  Future<void> fastForward([Duration interval = const Duration(seconds: 15)]) async {
    final livePos = currentPositionProvider.value;
    final currentPos = livePos > Duration.zero ? livePos : _playerNotifier.currentState.position;
    final duration = _playerNotifier.currentState.duration;
    final newPos = currentPos + interval;
    print('AuvyAudioHandler: fastForward +$interval ($currentPos -> $newPos)');
    await seek(duration > Duration.zero && newPos > duration ? duration : newPos);
  }

  @override
  Future<void> rewind([Duration interval = const Duration(seconds: 15)]) async {
    final livePos = currentPositionProvider.value;
    final currentPos = livePos > Duration.zero ? livePos : _playerNotifier.currentState.position;
    final newPos = currentPos - interval;
    print('AuvyAudioHandler: rewind -$interval ($currentPos -> $newPos)');
    await seek(newPos < Duration.zero ? Duration.zero : newPos);
  }

  @override
  Future<void> setSpeed(double speed) async {
    print('AuvyAudioHandler: setSpeed $speed');
    _playerNotifier.setSpeed(speed);
    broadcastState();
  }

  /// Serves both Android Auto's browse root and the Android 11+ media-resumption
  /// root.
  ///
  /// For the resumption root the last played track is returned, so the system
  /// media control can resume Auvy after it was closed. Unwanted starts are still
  /// blocked by [_shouldIgnoreExternalPlay]: a play into a cold process with no
  /// recent listening is refused.
  @override
  Future<MediaItem?> getMediaItem(String mediaId) async {
    if (mediaId == _resumeMediaId) return await _lastPlayedItem();
    return null;
  }

  @override
  Future<List<MediaItem>> getChildren(String parentMediaId,
      [Map<String, dynamic>? options]) async {
    if (Platform.isAndroid) _checkCar();
    // Diagnostics: how long each car list takes and how often the car asks.
    final sw = Stopwatch()..start();
    final out = await _children(parentMediaId, options);
    print('car: list "$parentMediaId" ${out.length} rows in ${sw.elapsedMicroseconds / 1000} ms');
    return out;
  }

  Future<List<MediaItem>> _children(String parentMediaId,
      [Map<String, dynamic>? options]) async {
    if (parentMediaId == AudioService.recentRootId) {
      final item = await _lastPlayedItem();
      return item == null ? const [] : [item];
    }

    // Flow's four tabs, in its order. For You and Playlists are grids of
    // covers; Library and Queue are lists.
    if (parentMediaId == AudioService.browsableRootId) {
      return [
        _folderItem(_tabForYou, 'For You',
            art: _tabIcon('for_you'),
            childStyle: const {_kBrowsableStyle: _kGrid, _kPlayableStyle: _kGrid}),
        _folderItem(_tabLibrary, 'Library',
            art: _tabIcon('library'), childStyle: const {_kBrowsableStyle: _kCategoryList}),
        _folderItem(_folderPlaylists, 'Playlists',
            art: _tabIcon('playlists'), childStyle: const {_kBrowsableStyle: _kGrid}),
        _folderItem(_folderQueue, 'Queue',
            art: _tabIcon('queue'), childStyle: const {_kPlayableStyle: _kList}),
      ];
    }

    if (parentMediaId == _tabForYou || parentMediaId == _tabHome) return _forYou();

    if (parentMediaId == _folderAddTo) return _addToRows();

    // Library, as the app's Library menu (Flow's): a row per list with the
    // app's own icon for it, each opening to its songs. History lives here (it
    // was a tab of its own); Cached shows when it has songs.
    if (parentMediaId == _tabLibrary) {
      return [
        for (final (id, title, icon) in const [
          (_folderLiked, 'Liked Songs', 'liked'),
          (_folderDownloads, 'Downloads', 'download'),
          (_folderRecent, 'History', 'history'),
          (_folderCached, 'Cached', 'cached'),
        ])
          if (id != _folderCached || _songsForFolder(id).isNotEmpty)
            _folderItem(id, title, songs: _songsForFolder(id), art: _rowIcon(icon)),
      ];
    }

    // Queue, as Flow's: what's playing and what's next. A tap moves within
    // the queue, as tapping a row of the app's queue does.
    if (parentMediaId == _folderQueue) {
      final upNext = _upNext();
      final playing = _addable();
      return [
        // Spotify's "add to playlist" for the playing song: Android Auto can't
        // open a menu from Now Playing, so the choice lives here.
        if (playing != null)
          MediaItem(
            id: _folderAddTo,
            title: 'Add to playlist',
            artist: playing.title,
            artUri: _carIcon('ic_car_add'),
            playable: false,
            extras: const {_kPlayableStyle: _kList},
          ),
        for (var i = 0; i < upNext.length && i < 200; i++)
          _songItem('song/$_folderQueue/$i|${Uri.encodeComponent(upNext[i].id)}', upNext[i]),
      ];
    }

    // The Playlists tab: the user's playlists, addressed by index, each with a
    // cover (a grid item without one is drawn as a warning triangle).
    if (parentMediaId == _folderPlaylists) {
      final names = _playlistNames();
      // Each playlist's own picture, found in one pass over the library
      // rather than a pass per playlist (a long library made this tab slow).
      final pictures = <String, Uri>{};
      try {
        for (final item in _playerNotifier.ref.read(libraryProvider).allItems) {
          if (pictures.containsKey(item.title) || !item.image.startsWith('http')) continue;
          final uri = Uri.tryParse(item.image);
          if (uri != null) pictures[item.title] = uri;
        }
      } catch (_) {}
      return [
        for (var i = 0; i < names.length; i++)
          _folderItem(_playlistId(names[i]), names[i],
              songs: _songsForFolder(_playlistId(names[i])),
              art: pictures[names[i]] ?? _tile('playlist')),
      ];
    }

    final songs = _songsForFolder(parentMediaId);
    if (songs.isEmpty) return const [];
    // The whole list goes to the car in one Binder transaction (about 1 MB):
    // a few thousand liked songs failed it, and the folder showed empty. A
    // paged request gets its page; an unpaged one the first 500 rows
    // ("Shuffle all" still plays the whole folder).
    final page = options?['android.media.browse.extra.PAGE'];
    final pageSize = options?['android.media.browse.extra.PAGE_SIZE'];
    const unpagedCap = 500;
    var from = 0;
    var to = songs.length < unpagedCap ? songs.length : unpagedCap;
    if (page is int && pageSize is int && page >= 0 && pageSize > 0) {
      from = page * pageSize;
      if (from >= songs.length) return const [];
      to = from + pageSize > songs.length ? songs.length : from + pageSize;
    }
    return [
      // One tap to shuffle the whole folder (see [_shufflePrefix]), under the
      // folder's own picture. On the first page only.
      if (from == 0) MediaItem(
        id: '$_shufflePrefix/$parentMediaId',
        title: 'Shuffle all',
        artist: '${songs.length} songs',
        artUri: _folderArt(parentMediaId, songs),
        playable: true,
      ),
      for (var i = from; i < to; i++)
        _songItem('song/$parentMediaId/$i|${Uri.encodeComponent(songs[i].id)}', songs[i]),
    ];
  }

  /// A browsable car folder. [songs] gives it a count; [art] is its picture (a
  /// tab's icon, a tile or a cover); [childStyle] sets how its children are laid
  /// out.
  MediaItem _folderItem(String id, String title,
          {List<Song>? songs, required Uri art, Map<String, dynamic>? childStyle}) =>
      MediaItem(
        id: id,
        title: title,
        artist: songs == null ? null : '${songs.length} songs',
        artUri: art,
        playable: false,
        extras: childStyle,
      );

  static Uri _carIcon(String name) =>
      Uri.parse('android.resource://com.auvy.app/drawable/$name');

  /// The playing song, when it can go in a playlist (not live radio).
  Song? _addable() {
    final song = _playerNotifier.currentState.currentSong;
    if (song == null || song.mediaKind == MediaKind.liveStream) return null;
    return song;
  }

  /// The user's own playlists a song can be added to, empty ones included
  /// (one just made in the car, say).
  List<String> _addTargets() {
    try {
      final lib = _playerNotifier.ref.read(libraryProvider);
      final names = <String>{
        for (final i in lib.allItems)
          // The app's own "Add to playlist" sheet's rule.
          if (i.category == LibraryCategory.playlist && !i.isSystemFolder)
            i.title,
      }.toList()
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      return names;
    } catch (_) {
      return const [];
    }
  }

  bool _inPlaylist(String name, Song song) {
    try {
      return (_playerNotifier.ref.read(libraryProvider).playlistSongs[name] ?? const [])
          .any((s) => s.id == song.id);
    } catch (_) {
      return false;
    }
  }

  /// "Add to playlist": a new playlist first (the car can't type a name, so
  /// it is named for the day; rename it on the phone), then every playlist,
  /// the one "+" adds to first.
  List<MediaItem> _addToRows() {
    final song = _addable();
    if (song == null) return const [];
    final targets = _addTargets();
    if (_carAddTarget != null && targets.remove(_carAddTarget)) {
      targets.insert(0, _carAddTarget!);
    }
    return [
      MediaItem(
        id: _addToNew,
        title: 'New playlist',
        artist: _newCarPlaylistName(),
        artUri: _carIcon('ic_car_add'),
        playable: true,
      ),
      for (final name in targets)
        MediaItem(
          id: '$_addToPrefix${Uri.encodeComponent(name)}',
          title: name,
          artist: _inPlaylist(name, song)
              ? 'Added'
              : '${_songsForFolder(name).length} songs',
          artUri: _inPlaylist(name, song) ? _carIcon('ic_car_added') : _playlistArt(name),
          playable: true,
        ),
    ];
  }

  /// "Car mix – 13 Dec", or "Car mix – 13 Dec (2)" when that is taken.
  String _newCarPlaylistName() {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final now = DateTime.now();
    final base = 'Car mix – ${now.day} ${months[now.month - 1]}';
    final taken = _addTargets().toSet();
    if (!taken.contains(base)) return base;
    for (var n = 2;; n++) {
      if (!taken.contains('$base ($n)')) return '$base ($n)';
    }
  }

  /// Adds the playing song to [name] (made first when [create]) and makes it
  /// what "+" adds to. Playback is left alone.
  void _carAddTo(String name, {bool create = false}) {
    final song = _addable();
    if (song == null) return;
    try {
      final notifier = _playerNotifier.ref.read(libraryProvider.notifier);
      if (create) notifier.addPlaylist(name);
      notifier.addSongToPlaylist(name, song);
    } catch (_) {
      return;
    }
    _carAddTarget = name;
    SharedPreferences.getInstance().then((p) => p.setString(carAddTargetKey, name)).catchError((_) => false);
    _lastBroadcastSig = null;
    broadcastState();
    _scheduleBrowseRefresh();
  }

  /// The "+" button: adds the playing song to the last playlist picked in
  /// the car (a new one the first time), or takes it out again when it is
  /// already there (Spotify's toggle).
  void _carPlus() {
    final song = _addable();
    if (song == null) return;
    final target = _carAddTarget;
    if (target == null || !_addTargets().contains(target)) {
      _carAddTo(_newCarPlaylistName(), create: true);
      return;
    }
    if (_inPlaylist(target, song)) {
      try {
        _playerNotifier.ref.read(libraryProvider.notifier).removeSongFromPlaylist(target, song.id);
      } catch (_) {}
      _lastBroadcastSig = null;
      broadcastState();
      _scheduleBrowseRefresh();
      return;
    }
    _carAddTo(target);
  }

  /// A tab's icon: the app's own (ic_car_tab_*), white; the car tints it.
  static Uri _tabIcon(String name) =>
      Uri.parse('android.resource://com.auvy.app/drawable/ic_car_tab_$name');

  /// A Library row's icon, the one the app's Library menu draws for it
  /// (ic_car_row_*), white; the car tints it.
  static Uri _rowIcon(String name) =>
      Uri.parse('android.resource://com.auvy.app/drawable/ic_car_row_$name');

  /// A song's picture for the car: its web cover, or a downloaded song's own
  /// cover through CarArtProvider (the car can't open the app's files; only
  /// cover files of the audio cache are served, and only to Android Auto).
  static final RegExp _cacheCover = RegExp(r'[/\\]audio_cache[/\\]((?:col)?cover_[A-Za-z0-9_-]{1,120}\.jpg)$');
  Uri? _songArt(Song song) {
    if (song.image.startsWith('http')) return Uri.tryParse(song.image);
    String path = song.image;
    if (_cacheCover.firstMatch(path) == null) {
      try {
        path = AudioCacheManager().getTrackInfo(song.id)?.localImagePath ?? '';
      } catch (_) {
        path = '';
      }
    }
    final m = _cacheCover.firstMatch(path);
    return m == null ? null : Uri.parse('$_kTileAuthority/cover/${m[1]}');
  }

  /// The library's own tile for a collection (the shattered heart, the 50, …) in
  /// the user's accent: [name] is the image's name without its colour
  /// (liked_songs, top_50, weekly_discovery, download, cached or playlist).
  Uri _tile(String name) {
    var colour = 'cyan';
    try {
      colour = themedArtSuffix(_playerNotifier.ref.read(themeProvider));
    } catch (_) {
      // No live theme (a test container): the default accent's tiles.
    }
    return Uri.parse('$_kTileAuthority/${name}_$colour');
  }

  /// A folder's picture, as the library draws it: its tile for the built-in
  /// ones, the playlist's own picture, or the latest song's cover for Recent.
  Uri _folderArt(String folderId, List<Song> songs) {
    switch (folderId) {
      case _folderLiked:
        return _tile('liked_songs');
      case _folderTop50:
        return _tile('top_50');
      case _folderDownloads:
        return _tile('download');
      case _folderCached:
        return _tile('cached');
    }
    if (folderId.startsWith('$_playlistPrefix/')) {
      final name = _playlistNameOf(folderId);
      if (name != null) return _playlistArt(name);
    }
    return _coverFor(songs);
  }

  /// A playlist's picture, as the library shows it: its own when that is a web
  /// address the car can load (an imported list's first cover, say), otherwise
  /// the themed playlist tile.
  Uri _playlistArt(String name) {
    try {
      final items = _playerNotifier.ref.read(libraryProvider).allItems;
      for (final item in items) {
        if (item.title == name && item.image.startsWith('http')) {
          final uri = Uri.tryParse(item.image);
          if (uri != null) return uri;
        }
      }
    } catch (_) {
      // No live library (a test container): the tile below.
    }
    return _tile('playlist');
  }

  /// A song row: its cover when the car can load it (a web address; downloaded
  /// art lives in the app's own files), and the downloaded mark when it plays
  /// without signal.
  MediaItem _songItem(String id, Song song) {
    final offline = AudioCacheManager().isExplicitlyDownloaded(song.id) ||
        AudioCacheManager().isCached(song.id);
    // The length beside the artist, as the app's queue rows show it.
    final length = song.duration.trim();
    return MediaItem(
      id: id,
      title: song.title,
      artist: length.isEmpty || length == '0:00' ? song.artist : '${song.artist} • $length',
      album: song.albumTitle,
      artUri: _songArt(song),
      playable: true,
      extras: offline ? const {_kDownloadStatus: 2} : null,
    );
  }

  /// The first web cover in [songs], or the themed playlist tile.
  Uri _coverFor(List<Song> songs) {
    for (final song in songs.take(20)) {
      final uri = _songArt(song);
      if (uri != null) return uri;
    }
    return _tile('playlist');
  }

  /// For You, as Flow's: the mixes as covers that open to their songs, then
  /// Auvy's one-tap starts. Empty ones are left out rather than shown as tiles
  /// that do nothing.
  List<MediaItem> _forYou() {
    final out = <MediaItem>[];
    void mix(String folderId, String title, Uri art) {
      final songs = _songsForFolder(folderId);
      if (songs.isEmpty) return;
      out.add(MediaItem(
        id: folderId,
        title: title,
        artist: '${songs.length} songs',
        artUri: art,
        playable: false,
        extras: const {_kGroupTitle: 'Your mixes', _kPlayableStyle: _kList},
      ));
    }

    // The home's own lists first, each under its first song's cover.
    for (final (id, title) in const [
      (_homeSpeedDial, 'Speed dial'),
      (_homeRediscover, 'Rediscover'),
      (_homeQuickPicks, 'Quick picks'),
    ]) {
      mix(id, title, _coverFor(_songsForFolder(id)));
    }
    mix(kWeeklyDiscoveryTitle, kWeeklyDiscoveryTitle, _tile('weekly_discovery'));
    mix(_folderTop50, 'My Top 50', _tile('top_50'));
    out.addAll(_homeTiles());
    return out;
  }

  /// The one-tap starts under For You's mixes, each under the library's own
  /// tile for it (Recently Played shows what was last on).
  List<MediaItem> _homeTiles() {
    final out = <MediaItem>[];
    void tile(String collection, String title, List<Song> songs,
        {required Uri art, bool shuffle = false}) {
      if (songs.isEmpty) return;
      out.add(MediaItem(
        id: '$_mixPrefix/$collection${shuffle ? '/shuffle' : ''}',
        title: title,
        artist: '${songs.length} songs',
        artUri: art,
        playable: true,
        extras: const {_kGroupTitle: 'Play now'},
      ));
    }

    tile('liked', 'Shuffle Liked Songs', _songsForFolder(_folderLiked),
        art: _tile('liked_songs'), shuffle: true);
    final recent = _songsForFolder(_folderRecent);
    tile('recent', 'Recently Played', recent, art: _coverFor(recent));
    // Downloads play with no signal, which is often the point in a car.
    tile('downloads', 'Shuffle Downloads', _songsForFolder(_folderDownloads),
        art: _tile('download'), shuffle: true);
    tile('library', 'Shuffle My Library', _librarySongs(),
        art: _tile('playlist'), shuffle: true);
    return out;
  }

  /// Everything saved, once each: Liked Songs, then every playlist.
  List<Song> _librarySongs() {
    final seen = <String>{};
    return <Song>[
      for (final s in _songsForFolder(_folderLiked)) if (seen.add(s.id)) s,
      for (final name in _playlistNames())
        for (final s in _songsForFolder(name)) if (seen.add(s.id)) s,
    ];
  }

  /// Fires Android Auto's "this list changed" for every list it has open, so a
  /// list opened before the library loaded (or before a like) doesn't stay
  /// stale. Debounced: the library changes in bursts.
  void _scheduleBrowseRefresh() {
    if (_inCar && _carAddTarget != null) broadcastState();
    _browseRefresh?.cancel();
    _browseRefresh = Timer(const Duration(seconds: 2), () {
      print('car: lists changed, the car reloads what it shows');
      _browseChanged.add(const {});
    });
  }

  @override
  ValueStream<Map<String, dynamic>> subscribeToChildren(String parentMediaId) =>
      _browseChanged;

  /// The car's search box: the library first (it plays with no signal, and it's
  /// usually what's asked for), then the catalogue. Matching is the voice
  /// search's ([_voiceScore]).
  @override
  Future<List<MediaItem>> search(String query, [Map<String, dynamic>? extras]) async {
    final q = normalizedTrackTitle(query);
    if (q.isEmpty) return const [];
    final seen = <String>{};
    final scored = <(double, Song)>[];
    for (final song in _searchCandidates()) {
      if (!seen.add(song.id)) continue;
      final score = _voiceScore(q, song);
      if (score >= 0.5) scored.add((score, song));
    }
    scored.sort((a, b) => b.$1.compareTo(a.$1));
    final found = [for (final e in scored.take(10)) e.$2];
    if (!ListeningPolicy.offlineMode) {
      try {
        for (final song in await SearchService().search(query, 'song')) {
          if (found.length >= 25) break;
          if (seen.add(song.id)) found.add(song);
        }
      } catch (_) {
        // No signal: the library's matches are still shown.
      }
    }
    _lastSearch = found;
    return [for (var i = 0; i < found.length; i++) _songItem('$_searchPrefix/$i', found[i])];
  }

  /// A playlist's browse id: its name, not its place in the list. Positions
  /// shifted when a playlist was added, renamed, synced in or emptied, and a
  /// tap inside one then played a row of another.
  String _playlistId(String name) =>
      '$_playlistPrefix/${Uri.encodeComponent(name)}';

  String? _playlistNameOf(String folderId) {
    try {
      final name =
          Uri.decodeComponent(folderId.substring(_playlistPrefix.length + 1));
      return _playlistNames().contains(name) ? name : null;
    } catch (_) {
      return null;
    }
  }

  /// The user's playlists in a stable order (sorted by name).
  List<String> _playlistNames() {
    try {
      final lib = _playerNotifier.ref.read(libraryProvider);
      final names = lib.playlistSongs.keys
          .where((k) =>
              !kSystemLibraryTitles.contains(k) &&
              !isFreshReserveKey(k) &&
              k != _folderDownloads &&
              k != _folderCached &&
              (lib.playlistSongs[k]?.isNotEmpty ?? false))
          .toList()
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      return names;
    } catch (_) {
      return const [];
    }
  }

  /// The Queue tab: the playing song and what follows it.
  List<Song> _upNext() {
    final st = _playerNotifier.currentState;
    final q = st.queue;
    if (q.isEmpty) {
      final cur = st.currentSong;
      return cur == null ? const [] : [cur];
    }
    final from = st.currentIndex.clamp(0, q.length - 1);
    return q.sublist(from);
  }

  /// Resolves a browse folder id to its songs from live state, so the car always
  /// matches the phone.
  List<Song> _songsForFolder(String folderId) {
    try {
      final lib = _playerNotifier.ref.read(libraryProvider);
      // 'pl/<index>': a user playlist, using the same stable order.
      if (folderId.startsWith('$_playlistPrefix/')) {
        final name = _playlistNameOf(folderId);
        if (name == null) return const [];
        return lib.playlistSongs[name] ?? const [];
      }
      switch (folderId) {
        case _folderLiked:
          return lib.likedSongs;
        case _folderTop50:
          return lib.playlistSongs['My Top 50'] ?? const [];
        // The library's folder is 'Downloads'; 'Downloaded' is only this
        // folder's id in the browse tree. Looked up under the id, the car's
        // Downloads and "play my downloads" were always empty.
        case _folderDownloads:
          return lib.playlistSongs['Downloads'] ?? const [];
        case _folderCached:
          return lib.playlistSongs['Cached'] ?? const [];
        case _folderRecent:
          return _playerNotifier.currentState.history;
        case _folderQueue:
          return _upNext();
        case _homeSpeedDial:
          return _playerNotifier.ref.read(homeProvider).speedDial;
        case _homeRediscover:
          return _playerNotifier.ref.read(homeProvider).forgottenFavorites;
        case _homeQuickPicks:
          return _playerNotifier.ref.read(homeProvider).quickPicks;
        default:
          // Any other id is a user playlist name.
          return lib.playlistSongs[folderId] ?? const [];
      }
    } catch (_) {
      return const [];
    }
  }

  /// The media id the resumption control plays. A constant, because a raw stream
  /// URL (podcast or audiobook) is not safe to round-trip as a browse id.

  static const String _resumeMediaId = 'resume/last';

  /// The last played track, read from saved history so it works in a cold process,
  /// where live player state is still empty.
  Future<MediaItem?> _lastPlayedItem() async {
    // Live state wins when there is one.
    final live = _playerNotifier.currentState.currentSong;
    if (live != null) return _asResumeItem(live);
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('auvy_history_v2');
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! List || decoded.isEmpty) return null;
      // History is newest-first; each entry is {'s': <song>, 't': <timestamp>}.
      final first = decoded.first;
      if (first is! Map) return null;
      final songMap = first['s'];
      if (songMap is! Map) return null;
      return _asResumeItem(Song.fromMap(Map<String, dynamic>.from(songMap)));
    } catch (_) {
      // Malformed history must not break the browse tree Android Auto shares.
      return null;
    }
  }

  MediaItem _asResumeItem(Song s) => MediaItem(
        id: _resumeMediaId,
        title: s.title,
        artist: s.artist,
        album: s.albumTitle,
        artUri: s.image.startsWith('http') ? Uri.tryParse(s.image) : null,
        playable: true,
      );

  /// Plays an item chosen on a car display or the resumption control. A track
  /// plays with the folder it came from as its queue, so next and previous
  /// behave as they do in the app.
  @override
  Future<void> playFromMediaId(String mediaId,
      [Map<String, dynamic>? extras]) async {
    // The resumption control. Routed through play() so the misrouted-key guard
    // still applies; the normal launch path restores the queue.
    if (mediaId == _resumeMediaId) {
      _cancelIdleKillTimer();
      _stopped = false;
      await _awaitRestoredTrack();
      final live = _playerNotifier.currentState.currentSong;
      if (live != null) {
        await play();
        return;
      }
      final item = await _lastPlayedItem();
      if (item == null) return;
      // Cold start: load the saved history entry so play() has something to resume.
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('auvy_history_v2');
      if (raw == null || raw.isEmpty) return;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! List || decoded.isEmpty) return;
        final first = decoded.first;
        if (first is! Map) return;
        final songMap = first['s'];
        if (songMap is! Map) return;
        await _playerNotifier.playSong(
          Song.fromMap(Map<String, dynamic>.from(songMap)),
          source: 'Resumed',
        );
      } catch (_) {
        // Nothing playable in history: do nothing rather than crash the service.
      }
      return;
    }

    // 'addto/…': a row of "Add to playlist". Adds the playing song; what is
    // playing doesn't change.
    if (mediaId == _addToNew) {
      _carAddTo(_newCarPlaylistName(), create: true);
      return;
    }
    if (mediaId.startsWith(_addToPrefix)) {
      _carAddTo(Uri.decodeComponent(mediaId.substring(_addToPrefix.length)));
      return;
    }

    // 'mix/<collection>[/shuffle]': a Home tile.
    if (mediaId.startsWith('$_mixPrefix/')) {
      final parts = mediaId.split('/');
      if (parts.length < 2) return;
      await _playCollection(parts[1],
          shuffle: parts.length > 2 && parts[2] == 'shuffle', source: 'Android Auto');
      return;
    }

    // 'search/<index>': a row of the last car search, with the rest as the queue.
    if (mediaId.startsWith('$_searchPrefix/')) {
      final index = int.tryParse(mediaId.substring(_searchPrefix.length + 1)) ?? -1;
      final results = _lastSearch;
      if (index < 0 || index >= results.length) return;
      _cancelIdleKillTimer();
      _stopped = false;
      await _playerNotifier.playSong(results[index],
          newQueue: results, index: index, source: 'Android Auto search');
      return;
    }

    // 'shuffle/<folderId>': play the folder in random order.
    if (mediaId.startsWith('$_shufflePrefix/')) {
      final folderId = mediaId.substring(_shufflePrefix.length + 1);
      final songs = List<Song>.from(_songsForFolder(folderId))..shuffle();
      if (songs.isEmpty) return;
      _cancelIdleKillTimer();
      _stopped = false;
      await _playerNotifier.playSong(songs.first,
          newQueue: songs, index: 0, source: 'Android Auto');
      return;
    }

    if (!mediaId.startsWith('song/')) return;
    // 'song/<folderId>/<index>'. A folder id can contain a slash ('pl/3'), so the
    // index is taken from the end.
    final parts = mediaId.split('/');
    if (parts.length < 3) return;
    // '<index>|<song id>': the id finds the song if the list moved since the
    // car showed it (a new play shifts Recently Played, a like shifts Liked
    // Songs), and the index is the fallback.
    final last = parts.last.split('|');
    var index = int.tryParse(last.first) ?? -1;
    final folderId = parts.sublist(1, parts.length - 1).join('/');
    final songs = _songsForFolder(folderId);
    if (last.length > 1) {
      final wanted = Uri.decodeComponent(last[1]);
      if (index < 0 || index >= songs.length || songs[index].id != wanted) {
        index = songs.indexWhere((s) => s.id == wanted);
      }
    }
    if (index < 0 || index >= songs.length) return;
    _cancelIdleKillTimer();
    _stopped = false;
    if (folderId == _folderQueue) {
      // Within the queue, as the app's queue rows do; preserve context/repeat
      // and jump cleanly instead of toggling pause on index 0.
      final qIdx = _playerNotifier.currentState.queue
          .indexWhere((s) => s.id == songs[index].id);
      if (qIdx >= 0) {
        _playerNotifier.jumpToQueueIndex(qIdx);
      } else {
        await _playerNotifier.playSong(songs[index], source: 'Queue');
      }
      return;
    }
    await _playerNotifier.playSong(
      songs[index],
      newQueue: songs,
      index: index,
      source: 'Android Auto',
    );
  }

  /// What the library offers a search: liked songs, history, every playlist
  /// (duplicates included; callers skip repeats).
  List<Song> _searchCandidates() {
    final candidates = <Song>[];
    try {
      final lib = _playerNotifier.ref.read(libraryProvider);
      candidates
        ..addAll(lib.likedSongs)
        ..addAll(_playerNotifier.currentState.history);
      for (final list in lib.playlistSongs.values) {
        candidates.addAll(list);
      }
    } catch (_) {}
    return candidates;
  }

  /// Android's voice search ("play … on Auvy"), from whichever assistant or car
  /// system supports the media session's play-from-search.
  ///
  /// Looks in the library first (what people ask for in the car is usually already
  /// saved, and a local match plays instantly or with no signal), then searches
  /// the catalogue. Matching uses the same normalisation as [isSameTrack], so
  /// "play dandelions" finds "Dandelions (Official Video)".
  @override
  Future<void> playFromSearch(String query,
      [Map<String, dynamic>? extras]) async {
    await _playFromQuery(query, source: 'Voice search');
  }

  /// Plays what [query] asks for and says what that was, or null when nothing
  /// matched. A list first ("liked songs", "weekly discovery", a playlist's
  /// name), then the library, then the catalogue. Shared by Android's voice
  /// search and Siri's "Search Auvy".
  Future<String?> _playFromQuery(String query, {required String source}) async {
    // Assistant's "play Road Trip" at a cold start: the library first.
    try {
      await _playerNotifier.ref
          .read(libraryProvider.notifier)
          .firstLoad
          .timeout(const Duration(seconds: 6));
    } catch (_) {}
    final lower = query.toLowerCase().trim();
    final asked = lower.replaceFirst(RegExp(r'^(my |the )'), '').replaceFirst(RegExp(r' playlist$'), '').trim();
    if (asked == 'liked songs' || asked == 'likes' || asked == 'liked' || asked == 'favourites' ||
        asked == 'favorites') {
      return _playCollection('liked', shuffle: false, source: source);
    }
    if (asked == 'weekly discovery' || asked == 'discovery') {
      return _playCollection('weekly', shuffle: false, source: source);
    }
    if (asked == 'top 50' || asked == 'top fifty') {
      return _playCollection('top50', shuffle: false, source: source);
    }
    for (final name in _playlistNames()) {
      if (name.toLowerCase() == asked) {
        return _playList(name, _songsForFolder(name), shuffle: false, source: source);
      }
    }

    final q = normalizedTrackTitle(query);
    if (q.isEmpty) return null;

    final candidates = _searchCandidates();

    Song? best;
    var bestScore = 0.0;
    final seen = <String>{};
    for (final song in candidates) {
      if (!seen.add(song.id)) continue;
      final score = _voiceScore(q, song);
      if (score > bestScore) {
        bestScore = score;
        best = song;
      }
    }

    // 0.5 means the artist matched but not the title, a valid "play some <artist>"
    // request; anything lower is a coincidence and would play the wrong thing.
    if (best != null && bestScore >= 0.5) {
      _cancelIdleKillTimer();
      _stopped = false;
      // For an artist-shaped request, queue the artist's tracks so playback continues.
      final queue = bestScore < 0.9
          ? candidates
              .where((s) =>
                  normalizedPrimaryArtist(s.artist) ==
                  normalizedPrimaryArtist(best!.artist))
              .toList()
          : <Song>[best];
      final index = queue.indexWhere((s) => s.id == best!.id);
      await _playerNotifier.playSong(best,
          newQueue: queue.isEmpty ? [best] : queue,
          index: index < 0 ? 0 : index,
          source: source);
      return bestScore < 0.9 ? 'Playing ${best.artist}' : 'Playing ${best.title}';
    }

    // Nothing in the library: search the catalogue unless Offline Mode is on.
    if (ListeningPolicy.offlineMode) return null;
    try {
      final results = await SearchService().search(query, 'song');
      if (results.isEmpty) return null;
      _cancelIdleKillTimer();
      _stopped = false;
      await _playerNotifier.playSong(results.first,
          newQueue: results.take(25).toList(),
          index: 0,
          source: source);
      return 'Playing ${results.first.title} by ${results.first.artist}';
    } catch (_) {
      return null;
    }
  }

  /// 1.0 exact title · 0.9 title contains the query · 0.5 artist match.
  /// Deliberately simple: voice input produces well-formed words, so fuzzy
  /// matching would only add chances to play the wrong song.
  double _voiceScore(String normalizedQuery, Song song) {
    final title = normalizedTrackTitle(song.title);
    if (title.isEmpty) return 0;
    if (title == normalizedQuery) return 1.0;
    // Whole words only, and a title found inside the query must be most of
    // it (or the rest must be its artist): as plain substrings, "Lose
    // Yourself" played a saved "Lose", "7 rings" a saved "7", and "something"
    // matched "ME!".
    final q = ' $normalizedQuery ';
    final t = ' $title ';
    final artist = normalizedPrimaryArtist(song.artist);
    if (t.contains(q)) return 0.9;
    if (q.contains(t)) {
      final rest = q.replaceFirst(t, ' ').trim();
      if (title.length >= normalizedQuery.length * 0.6) return 0.9;
      if (artist.isNotEmpty && ' $rest '.contains(' $artist ')) return 0.9;
    }
    if (artist.isNotEmpty &&
        (artist == normalizedQuery || q.contains(' $artist '))) {
      return 0.5;
    }
    return 0;
  }

  @override
  Future<void> stop() async {
    _cancelIdleKillTimer();
    _stopped = true;
    await NativeAudioEngine.pause();
    if (_playerNotifier.mounted) {
      final state = _playerNotifier.currentState;
      _pushWidgetAndPresence(
        state,
        isPlaying: false,
        isLiked: _isSongLiked(state.currentSong?.id),
      );
    }
    // Broadcast a final idle state with no controls, so every controller treats
    // the session as ended, then let audio_service stop the service.
    _lastBroadcastSig = null;
    _lastSystemQueueSig = '';
    playbackState.add(playbackState.value.copyWith(
      controls: const [],
      systemActions: const {},
      processingState: AudioProcessingState.idle,
      playing: false,
    ));
    await super.stop();
  }

  /// The app was swiped out of recents. If music is playing, keep playing (the
  /// foreground service keeps the process alive); only tear down when paused or
  /// idle.
  @override
  Future<void> onTaskRemoved() async {
    // Loading counts as playing: during a track transition isPlaying is briefly
    // false, and a swipe then must not end the session.
    if (_playerNotifier.currentState.isPlaying ||
        _playerNotifier.currentState.isLoading) {
      return; // playing → survive the swipe, like every other music app
    }
    _cancelIdleKillTimer();
    await NativeAudioEngine.stop();
    // The engine is now empty, so a later play reloads the track.
    _playerNotifier.markNativeUnloaded();
    await stop();
  }

  // --- State broadcasting ---

  /// Mirrors current state to home-screen widgets and other devices' Connect
  /// output sheets without re-posting a dismissed OS media notification.
  void _pushWidgetAndPresence(
    PlayerState state, {
    required bool isPlaying,
    required bool isLiked,
  }) {
    final hideWidgetDetails = ListeningPolicy.privateSession;
    WidgetService.push(
      title: hideWidgetDetails
          ? (state.currentSong != null ? 'Private session' : '')
          : (state.currentSong?.title ?? ''),
      artist: hideWidgetDetails ? '' : (state.currentSong?.displayArtist ?? ''),
      // The widgets draw the cover at 200-300 px and fetch it themselves,
      // outside the image cache: the full-size original was ~250 KB per song,
      // whether or not a widget was on the home screen.
      imageUrl: hideWidgetDetails
          ? ''
          : AuvyImage.sizedUrl(state.currentSong?.image ?? '', 360),
      isPlaying: isPlaying,
      isLiked: hideWidgetDetails ? false : isLiked,
      hasSong: state.currentSong != null,
      accent: _widgetAccent(),
      context: hideWidgetDetails ? '' : _widgetContext(state),
      positionMs: state.position.inMilliseconds,
      durationMs: state.duration.inMilliseconds,
      upNext: hideWidgetDetails
          ? const []
          : [
              for (final s in state.upNext.take(3))
                s.displayArtist.isEmpty ? s.title : '${s.title} — ${s.displayArtist}',
            ],
    );

    // Your other phones' output sheets (it has its own dedupe and throttle).
    DevicePresenceService.instance.publish(
      hasSong: state.currentSong != null,
      playing: isPlaying,
      songId: state.currentSong?.id ?? '',
      title: state.currentSong?.title ?? '',
      artist: state.currentSong?.displayArtist ?? '',
      image: state.currentSong?.image ?? '',
      positionMs: state.position.inMilliseconds,
      durationMs: state.duration.inMilliseconds,
    );
  }

  void broadcastState() {
    final state = _playerNotifier.currentState;
    final isPlaying = state.isPlaying;
    final isLiked = _isSongLiked(state.currentSong?.id);

    // Session ended: keep the dismissed media notification dismissed until
    // playback really restarts, while still pushing widget/Connect updates
    // (e.g. heart toggle or final paused state after external STOP).
    if (_stopped) {
      if (state.isPlaying || state.isLoading) {
        _stopped = false; // a real new play — revive the session
      } else {
        _pushWidgetAndPresence(state, isPlaying: false, isLiked: isLiked);
        return;
      }
    }

    final isRadio = state.currentSong?.mediaKind == MediaKind.liveStream;
    final isSpokenWord = state.currentSong?.mediaKind == MediaKind.podcast ||
        state.currentSong?.mediaKind == MediaKind.audiobook;
    final canDialRadio = isRadio && _playerNotifier.radioStations.length >= 2;
    // In the car, Spotify's layout: "+" (into a playlist) where Previous
    // was, then Next. Android Auto's small card beside the map shows two
    // buttons and puts the first extra one in Previous's place when there is
    // no Previous. Only while the car is connected: the phone, headphones and
    // lock screen keep Previous.
    final carLayout = _inCar && !isRadio;
    final target = _carAddTarget;
    final inTarget = target != null && state.currentSong != null && _inPlaylist(target, state.currentSong!);

    // Nothing the system cares about changed: skip the platform call. The position
    // isn't in the signature: the system moves the progress on by itself, so only a
    // jump (a seek) is news. Car layout / "+" state / radio dial count are included
    // so phone-side playlist edits immediately update the car's button.
    final sig = '$isPlaying|$isLiked|${state.isLoading}|${state.repeatMode}|'
        '${state.isShuffle}|${state.speed}|'
        '${state.duration.inSeconds}|${state.currentSong?.id}|'
        '${state.currentIndex}|${state.queue.length}|$_systemQueueOffset|'
        '$isRadio|$isSpokenWord|$carLayout|$target|$inTarget|$canDialRadio';
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final posMs = state.position.inMilliseconds;
    final jumped = positionJumped(
        lastPosMs: _lastBroadcastPosMs, lastAtMs: _lastBroadcastAtMs, moving: _lastBroadcastMoving,
        speed: state.speed, posMs: posMs, nowMs: nowMs);
    if (sig == _lastBroadcastSig && !jumped) return;
    _lastBroadcastSig = sig;
    _lastBroadcastPosMs = posMs;
    _lastBroadcastAtMs = nowMs;
    _lastBroadcastMoving = isPlaying && !state.isLoading;

    _pushWidgetAndPresence(state, isPlaying: isPlaying, isLiked: isLiked);

    final addControl = MediaControl.custom(
      androidIcon: inTarget ? 'drawable/ic_car_added' : 'drawable/ic_car_add',
      label: target == null ? 'Add to playlist' : (inTarget ? 'In $target' : 'Add to $target'),
      name: 'carPlus',
    );

    // Convert to audio_service constants.
    final repeatMode = state.repeatMode == RepeatMode.one 
        ? AudioServiceRepeatMode.one 
        : (state.repeatMode == RepeatMode.all ? AudioServiceRepeatMode.all : AudioServiceRepeatMode.none);

    final hasValidQueuePos = !isRadio &&
        state.queue.isNotEmpty &&
        state.currentIndex >= 0 &&
        state.currentIndex < state.queue.length;
    final int? activeQueueIndex = hasValidQueuePos
        ? (state.currentIndex - _systemQueueOffset).clamp(0, state.queue.length - 1)
        : null;

    playbackState.add(playbackState.value.copyWith(
      // Live radio: show prev/next when a station dial is available (>=2 stations),
      // otherwise only play/pause.
      controls: isRadio
          ? (canDialRadio
              ? [
                  MediaControl.skipToPrevious,
                  isPlaying ? MediaControl.pause : MediaControl.play,
                  MediaControl.skipToNext,
                ]
              : [
                  isPlaying ? MediaControl.pause : MediaControl.play,
                ])
          : carLayout
              ? [
                  addControl,
                  isPlaying ? MediaControl.pause : MediaControl.play,
                  MediaControl.skipToNext,
                  _repeatControl(state.repeatMode),
                  _shuffleControl(state.isShuffle),
                ]
          : [
              _repeatControl(state.repeatMode),
              MediaControl.skipToPrevious,
              isPlaying ? MediaControl.pause : MediaControl.play,
              MediaControl.skipToNext,
              // A custom action, not setRating: Android Auto shows only custom
              // actions beside the transport buttons, so as a rating it never
              // appeared in the car. The notification shows either kind.
              MediaControl.custom(
                androidIcon: isLiked ? 'drawable/ic_liked' : 'drawable/ic_notliked',
                label: isLiked ? 'Unlike' : 'Like',
                name: 'toggleLike',
              ),
              // Flow's car has Shuffle beside Repeat and Like. Last, so the
              // phone's notification (two extra buttons) keeps Repeat and Like.
              _shuffleControl(state.isShuffle),
            ],
      systemActions: isRadio
          ? {
              MediaAction.play,
              MediaAction.pause,
              MediaAction.playPause,
              MediaAction.stop,
              if (canDialRadio) MediaAction.skipToNext,
              if (canDialRadio) MediaAction.skipToPrevious,
            }
          : {
              MediaAction.play,
              MediaAction.pause,
              MediaAction.playPause,
              MediaAction.seek,
              MediaAction.skipToNext,
              if (!carLayout) MediaAction.skipToPrevious,
              MediaAction.setRepeatMode,
              MediaAction.setShuffleMode,
              // Only advertise skip-interval rewind/fast-forward for podcasts & audiobooks:
              // Apple's MPRemoteCommandCenter (macOS Control Center, iOS Lock Screen,
              // Dynamic Island, Apple Watch) replaces Previous/Next Track buttons
              // with -15s/+15s skip icons whenever skipBackward/skipForward are enabled.
              if (isSpokenWord) MediaAction.fastForward,
              if (isSpokenWord) MediaAction.rewind,
              MediaAction.setRating,
            },
      // Collapsed notification: three transport buttons when a radio dial is active,
      // one button for standalone radio, three transport buttons for normal playback.
      androidCompactActionIndices: isRadio
          ? (canDialRadio ? const [0, 1, 2] : const [0])
          : (carLayout ? const [0, 1, 2] : const [1, 2, 3]),
      // Loading counts as playing for the service: during an auto-advance isPlaying
      // is briefly false, and dropping out of the foreground then would let Doze cut
      // the network mid-resolve. The play/pause icon still follows the real isPlaying.
      playing: isPlaying || state.isLoading,
      // A loaded track is ready whether playing or paused. Reporting idle while paused
      // made controllers treat playback as ended and re-issue play.
      processingState:
          state.isLoading ? AudioProcessingState.loading : AudioProcessingState.ready,
      // Live position for the system seek bar; zero for live radio, which has none.
      updatePosition: isRadio ? Duration.zero : state.position,
      bufferedPosition: isRadio ? Duration.zero : state.position,
      speed: state.speed <= 0 ? 1.0 : state.speed,
      repeatMode: repeatMode,
      shuffleMode: state.isShuffle ? AudioServiceShuffleMode.all : AudioServiceShuffleMode.none,
      queueIndex: activeQueueIndex,
    ));

    // The system seek bar also needs the item's duration (which arrives after
    // the item is set), and external controllers read TRACK_NUMBER / NUM_TRACKS /
    // queueIndex / queueCount from mediaItem extras (which shift on live queue
    // edits). Radio keeps a null duration (live broadcast).
    final mi = mediaItem.value;
    if (mi != null && !isRadio) {
      final durationChanged =
          state.duration > Duration.zero && mi.duration != state.duration;
      final extras = mi.extras;
      final queueMetaChanged = hasValidQueuePos &&
          (extras?['queueIndex'] != state.currentIndex ||
              extras?['queueCount'] != state.queue.length ||
              extras?['android.media.metadata.TRACK_NUMBER'] !=
                  state.currentIndex + 1 ||
              extras?['android.media.metadata.NUM_TRACKS'] !=
                  state.queue.length);
      if (durationChanged || queueMetaChanged) {
        mediaItem.add(mi.copyWith(
          duration: durationChanged ? state.duration : mi.duration,
          extras: queueMetaChanged
              ? {
                  ...?extras,
                  'android.media.metadata.TRACK_NUMBER': state.currentIndex + 1,
                  'android.media.metadata.NUM_TRACKS': state.queue.length,
                  'queueIndex': state.currentIndex,
                  'queueCount': state.queue.length,
                }
              : extras,
        ));
      }
    }
  }

  bool _isSongLiked(String? songId) {
    if (songId == null || songId.isEmpty) return false;
    try {
      return _playerNotifier.ref.read(libraryProvider).likedSongIds.contains(songId);
    } catch (e) {
      return false;
    }
  }

  void _scheduleIdleKillTimer() {
    _cancelIdleKillTimer();
    _idleKillTimer = Timer(_maxIdleDuration, () {
      if (DesktopPlatform.isComputer) return;
      print('1 hour idle — releasing background service');
      unawaited(_playerNotifier.releaseIdleSession());
    });
  }

  void _cancelIdleKillTimer() {
    _idleKillTimer?.cancel();
    _idleKillTimer = null;
  }

  void setCurrentMediaItem(MediaItem item) {
    _stopped = false; // a new track is being staged — session is live again
    final currentSong = _playerNotifier.currentState.currentSong;
    final isLiveRadio = currentSong?.mediaKind == MediaKind.liveStream ||
        (item.id.startsWith('http') && item.album != 'Podcast' && currentSong?.mediaKind != MediaKind.audiobook);
    // A null duration tells Android this is a live broadcast with no seek bar.
    Duration? validDuration = isLiveRadio ? null : item.duration;
    if (validDuration == Duration.zero) validDuration = null;

    // The picture as an address Android Auto can load itself. The phone gets
    // a local file (instant, and Samsung's Now Bar keeps the first publish),
    // which the car can't open: its full Now Playing drew the bitmap, but the
    // small card beside the map loads the picture by address and stayed
    // blank. A web cover, or a downloaded song's cover through CarArtProvider.
    final carArt = (currentSong != null && currentSong.id == item.id && !isLiveRadio)
        ? _songArt(currentSong)
        : (item.artUri != null && item.artUri!.scheme.startsWith('http') ? item.artUri : null);
    final st = _playerNotifier.currentState;
    final hasQueuePos = !isLiveRadio &&
        st.queue.isNotEmpty &&
        st.currentIndex >= 0 &&
        st.currentIndex < st.queue.length;
    final updatedItem = item.copyWith(
      duration: validDuration,
      extras: {
        ...?item.extras,
        'isLive': isLiveRadio,
        if (carArt != null) 'android.media.metadata.ALBUM_ART_URI': carArt.toString(),
        if (carArt != null) 'android.media.metadata.ART_URI': carArt.toString(),
        if (hasQueuePos) 'android.media.metadata.TRACK_NUMBER': st.currentIndex + 1,
        if (hasQueuePos) 'android.media.metadata.NUM_TRACKS': st.queue.length,
        if (hasQueuePos) 'queueIndex': st.currentIndex,
        if (hasQueuePos) 'queueCount': st.queue.length,
      },
    );
    mediaItem.add(updatedItem);
    broadcastState();
  }

  /// Publishes a bounded, deduped window of [songs] around [currentIndex] to
  /// the OS media session so huge playlists never exceed Android's 1 MB Binder
  /// transaction limit and track skips inside the same window avoid redundant
  /// IPC churn. Returns true when the published window actually changed.
  bool syncSystemQueue(
    List<Song> songs,
    int currentIndex, [
    Uri? Function(String)? artUriFor,
  ]) {
    if (songs.isEmpty) {
      _systemQueueOffset = 0;
      if (_lastSystemQueueSig.isNotEmpty) {
        _lastSystemQueueSig = '';
        updateQueue(const []);
        return true;
      }
      return false;
    }
    final safeIdx = currentIndex.clamp(0, songs.length - 1);
    final start = songs.length <= _kMaxSystemQueueItems
        ? 0
        : (safeIdx - _kSystemQueueLeadBack)
            .clamp(0, songs.length - _kMaxSystemQueueItems);
    final end = (start + _kMaxSystemQueueItems).clamp(0, songs.length);
    final buf = StringBuffer()..write(start);
    for (var i = start; i < end; i++) {
      buf
        ..write('\u0001')
        ..write(songs[i].id);
    }
    final sig = buf.toString();
    if (sig == _lastSystemQueueSig) return false;
    _lastSystemQueueSig = sig;
    _systemQueueOffset = start;
    updateQueue([
      for (var i = start; i < end; i++)
        MediaItem(
          id: songs[i].id,
          album: songs[i].albumTitle,
          title: songs[i].title,
          artist: songs[i].artist,
          artUri: _songArt(songs[i]) ??
              (artUriFor != null
                  ? artUriFor(songs[i].image)
                  : (songs[i].image.startsWith('http')
                      ? Uri.tryParse(songs[i].image)
                      : null)),
        ),
    ]);
    return true;
  }

  void setQueueIndex(int index) {
    broadcastState();
  }


  /// Repeat, named for its current mode: the label is read by TalkBack and
  /// shown by Android Auto.
  static MediaControl _repeatControl(RepeatMode mode) => MediaControl.custom(
        androidIcon: switch (mode) {
          RepeatMode.one => 'drawable/ic_repeat_one',
          RepeatMode.all => 'drawable/ic_repeat_on',
          _ => 'drawable/ic_repeat_off',
        },
        label: switch (mode) {
          RepeatMode.one => 'Repeat one',
          RepeatMode.all => 'Repeat all',
          _ => 'Repeat off',
        },
        name: 'cycleRepeat',
      );

  static MediaControl _shuffleControl(bool on) => MediaControl.custom(
        androidIcon: on ? 'drawable/ic_shuffle_on' : 'drawable/ic_shuffle_off',
        label: on ? 'Shuffle on' : 'Shuffle off',
        name: 'toggleShuffle',
      );

}
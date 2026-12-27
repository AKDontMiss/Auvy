import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:auvy/core/desktop/hosted_channels.dart';
import 'package:auvy/core/desktop/track_fetcher.dart';
import 'package:auvy/core/desktop/fetch_server.dart';
import 'package:auvy/core/utils/safe_network.dart';
import 'package:auvy/services/catalog_api_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

/// The Windows side of `com.auvy.app/native_player`: libmpv through media_kit.
///
/// The counterpart of NativePlayerManager.kt and AuvyPlayer.swift, answering
/// the same method names with the same argument shapes and sending the same
/// events, so native_audio_engine.dart and the player logic work unchanged.
///
/// A YouTube song is fetched whole (TrackFetcher) and its file played, as on
/// both phones; the next song is fetched in the current one's last 25 seconds,
/// so a change starts from disk. Radio, podcasts and a song too long to fetch
/// first stream straight from their URL. As on iOS, the next song is never
/// queued inside the player: the song ends, Dart hears onTrackEnded and starts
/// the next one, already on disk.
///
/// The loudness trim is applied through mpv's volume. The equaliser, key shift
/// and the glow's level meter are FFmpeg audio filters in mpv's `af` chain
/// (see [effectsChain]). Silence skipping is not offered: FFmpeg's silence
/// filter leaves mpv's clock behind the song. There is no decoder to read a
/// waveform with, so the slider shows its neutral shape.
class WindowsPlayerHost implements ChannelHost {
  static const String channel = 'com.auvy.app/native_player';
  static WindowsPlayerHost? _activeInstance;
  static bool _watchingOutputs = false;

  WindowsPlayerHost() {
    _activeInstance = this;
  }

  static void setWatchingOutputs(bool enable) {
    _watchingOutputs = enable;
  }

  /// Current active desktop output kind (`bluetooth`, `headphones`, `usb`,
  /// `hdmi`, `speaker`, or `other`) for the player icon and Listen Together
  /// Bluetooth latency compensation.
  static String? currentRouteKind() => _activeInstance?._currentRouteKind();

  @override
  String get name => channel;

  Player? _player;
  Future<Player>? _playerInit;
  TrackFetcher? _fetcher;

  /// Hands mpv a song while it is fetched (see FetchServer).
  FetchServer? _fetchServer;
  final List<StreamSubscription<dynamic>> _subs = [];

  /// The song the app asked for last.
  String _currentVideoId = '';

  /// The song whose media is actually in the player. The previous song stays
  /// in the player while the next one is fetched; ticks name this one, so the
  /// app can tell the previous song's ticks apart.
  String _itemVideoId = '';

  /// The file or URL in the player, for promotion and the waveform question.
  String _itemUri = '';

  /// The listener's play/pause intent, which survives an error and a fetch.
  bool _playWhenReady = false;

  /// A song is being fetched: the player still holds the previous one, so a
  /// seek is held for the new song and play/pause only set how it starts.
  bool _awaitingItem = false;
  int _heldStartMs = 0;

  /// Bumped on every start, so a fetch that finishes after the listener moved
  /// on is dropped instead of taking over the player.
  int _generation = 0;

  /// A seek asked for before the opened file reported its duration.
  int? _pendingSeekMs;
  bool _itemReady = false;
  bool _itemEnded = false;

  /// Ref-counted while the player is being stopped or replaced, so overlapping
  /// calls never clear the guard prematurely and its end-of-file signal isn't
  /// read as the song ending.
  int _switchingCount = 0;
  bool get _switching => _switchingCount > 0;

  bool _lastPlaying = false;
  bool _lastBuffering = false;
  int _stallCount = 0;
  DateTime _lastSeekAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastPlayAt = DateTime.fromMillisecondsSinceEpoch(0);

  double _speed = 1.0;
  double _volume = 1.0;
  bool _normEnabled = false;
  int _normGainMb = 0;

  /// The next song, named by the app, fetched in the current one's last
  /// seconds (see [_prefetchIfDue]).
  String _nextVideoId = '';
  StreamSource? _upcomingSource;
  static const Duration _prefetchLead = Duration(seconds: 25);

  Timer? _positionTimer;
  final Set<String> _reportedUnsupported = {};

  /// Audio output devices as libmpv lists them, in a stable order for ids.
  List<AudioDevice> _devices = const [];
  String _preferredDevice = 'auto';

  /// The song that stopped because there was no audio output at all, held
  /// until one appears (see [_onError], [_outputsChanged]).
  ({String uri, String videoId, String? userAgent, int positionMs, bool play})?
      _waitingForOutput;

  /// The last position reported to the app, for [_waitingForOutput]: after
  /// the failure mpv's own position may already read zero.
  int _lastPositionMs = 0;

  /// The current item's user agent, so a held item reopens as it was opened.
  String? _itemUserAgent;

  /// Generation for which `onPlayerError` has already been emitted so
  /// `TrackFetcher` failure and `mpv`'s `FetchServer` 404 cannot double-fire.
  int _errorSentGeneration = -1;

  // ── Setup ────────────────────────────────────────────────────────────

  bool _disposed = false;

  Future<Player> _ensurePlayer() {
    final existing = _player;
    if (existing != null) return Future.value(existing);
    final inFlight = _playerInit;
    if (inFlight != null) return inFlight;
    final init = _initPlayer();
    _playerInit = init;
    return init.catchError((Object e, StackTrace st) {
      if (identical(_playerInit, init)) _playerInit = null;
      Error.throwWithStackTrace(e, st);
    });
  }

  Future<Player> _initPlayer() async {
    final player = Player(
      configuration: const PlayerConfiguration(
        title: 'Auvy',
        logLevel: MPVLogLevel.warn,
      ),
    );
    final native = player.platform;
    if (native is NativePlayer) {
      // Audio only: never open a video window for a music video's stream.
      await native.setProperty('vid', 'no');
      await native.setProperty('audio-display', 'no');
      // Identify Auvy (not "mpv") in Windows Volume Mixer (WASAPI) and macOS CoreAudio.
      await native.setProperty('audio-client-name', 'Auvy');
      // Never hand a web address to an external downloader (libmpv's ytdl
      // hook runs yt-dlp from the PATH): Auvy resolves every stream itself.
      await native.setProperty('ytdl', 'no');
      // HTTPS streams must present a valid certificate. The 2023 engine
      // accepted self-signed and wrong-host certificates, so anyone on the
      // network could feed it a forged radio or podcast stream; mpv 0.41's curl
      // reader verifies already, and this makes FFmpeg's own HTTP verify too.
      await native.setProperty('tls-verify', 'yes');
      // The Mac's FFmpeg verifies with mbedTLS, which trusts nothing until it
      // is given roots: without them every HTTPS stream (podcasts, many
      // stations) failed its handshake (-0x2700). macOS keeps its trusted
      // roots as a PEM bundle at /etc/ssl/cert.pem.
      if (Platform.isMacOS && File(_macRoots).existsSync()) {
        await native.setProperty('tls-ca-file', _macRoots);
      }
      // media_kit keeps a stream's cache on disk. Since mpv 0.38 that cache goes
      // under ~~cache, which a library without a config folder can't resolve
      // ("Failed to create file cache"); set the fallback dir anyway, then keep
      // the cache in RAM on both macOS and Windows: a song is only a few MB and
      // avoiding %TEMP% writes prevents AV real-time scan stalls during playback.
      await native.setProperty('demuxer-cache-dir', Directory.systemTemp.path);
      await native.setProperty('cache-on-disk', 'no');
      // Audio-only playback does not need mpv's tight 0.2s video-sync buffer;
      // 0.5s prevents WASAPI/CoreAudio underrun dropouts under CPU spikes or
      // Bluetooth jitter while keeping pause, seek, and volume responsive.
      await native.setProperty('audio-buffer', '0.5');
      // Room above 100 for the loudness trim's boost (see _applyVolume).
      await native.setProperty('volume-max', '200');
    }
    // Publish _player only AFTER ytdl=no and tls-verify=yes are configured so
    // no concurrent caller can open a stream before security properties apply.
    _player = player;
    // A new player starts with no filters; the chain persists across songs.
    _effectsShape = '';
    await _applyEffects();
    _subs.add(player.stream.playing.listen(_onPlaying));
    _subs.add(player.stream.buffering.listen(_onBuffering));
    _subs.add(player.stream.completed.listen(_onCompleted));
    _subs.add(player.stream.error.listen(_onError));
    // mpv's own warnings and errors (the level the player is configured for):
    // the error stream alone says only "Failed to open", never why.
    _subs.add(player.stream.log.listen(_onMpvLog));
    _subs.add(player.stream.duration.listen(_onDuration));
    _subs.add(player.stream.audioDevices.listen(_outputsChanged));
    await _applyVolume();
    return player;
  }

  TrackFetcher _ensureFetcher(Directory tmp) {
    final existing = _fetcher;
    if (existing != null) return existing;
    final fetcher = TrackFetcher(
      Directory('${tmp.path}${Platform.pathSeparator}auvy-tracks'),
      _resolve,
      log: _note,
      protectedPath: () => _itemUri.startsWith('http')
          ? (_fetcher?.fileFor(_itemVideoId)?.path ?? '')
          : _itemUri,
      isVideoRefused: CatalogApiClient.recentlyRefused,
    )..sweepPartials();
    _fetcher = fetcher;
    return fetcher;
  }

  Future<TrackFetcher> _fetcherReady() async =>
      _fetcher ?? _ensureFetcher(await getTemporaryDirectory());

  /// Asks the app for a fresh URL, as the phones' players do through
  /// `resolveStream`.
  Future<StreamSource?> _resolve(String videoId, int expect) async {
    try {
      final reply = await HostedChannels.send(channel, 'resolveStream',
          {'videoId': videoId, 'expectContentLength': expect});
      if (reply is! Map) return null;
      final url = '${reply['url'] ?? ''}';
      if (url.isEmpty) return null;
      final len = reply['contentLength'];
      final length = len is num ? len.toInt() : int.tryParse('${len ?? ''}') ?? 0;
      return StreamSource(url,
          userAgent: '${reply['userAgent'] ?? ''}',
          contentLength: length > 0 ? length : expect);
    } catch (_) {
      return null;
    }
  }

  // ── Channel ──────────────────────────────────────────────────────────

  @override
  Future<Object?> handle(MethodCall call) async {
    // Quitting: a media key pressed during the exit flush created a new
    // libmpv player and played again until the process ended.
    if (_disposed) return null;
    final args = (call.arguments as Map?) ?? const {};
    switch (call.method) {
      case 'playVideo':
        await _playVideo(args);
        return null;
      case 'pause':
        await _pause();
        return null;
      case 'resume':
        await _resume();
        return null;
      case 'stop':
        await _stop();
        return null;
      case 'seek':
        await _seek((args['positionMs'] as num?)?.toInt() ?? 0);
        return null;
      case 'setSpeed':
        final rawSpeed = (args['speed'] as num?)?.toDouble();
        if (rawSpeed != null && rawSpeed.isFinite) {
          _speed = rawSpeed.clamp(0.25, 4.0);
          await _player?.setRate(_speed);
        }
        return null;
      case 'setVolume':
        final rawVol = (args['volume'] as num?)?.toDouble();
        if (rawVol != null && rawVol.isFinite) {
          _volume = rawVol.clamp(0.0, 1.0);
          await _applyVolume();
        }
        return null;
      case 'setUpcoming':
      case 'prewarmNext':
        _setUpcoming(args);
        return null;
      case 'advanceToUpcoming':
        // Nothing is ever queued in the player (see the class note), so the
        // app prepares the next song the ordinary way, from its fetched file.
        return false;
      case 'clearUpcoming':
        _nextVideoId = '';
        _upcomingSource = null;
        return null;
      case 'drainAudioBytes':
        return _fetcher?.drainAudioBytes() ?? 0;
      case 'clearUrlCache':
        // URLs are asked for when a fetch needs one and never kept here; still
        // recycle TrackFetcher's HTTP pool so dead sockets after sleep/wake or
        // network switches are dropped immediately.
        _fetcher?.resetHttpClient();
        return null;
      case 'repairAudioFile':
        // Only iOS misreads YouTube's fragmented MP4s; mpv reads them right.
        return false;
      case 'promoteFromPlayCache':
        return _promote(args);
      case 'isMusicActive':
      case 'otherAppIsPlaying':
        // Windows doesn't tell an app whether another one is audible. False
        // never blocks a real play.
        return false;
      case 'getNetworkStats':
        final stalls = _stallCount;
        _stallCount = 0;
        return {
          'bitrateEstimate': _fetcher?.bandwidthEstimateBps() ?? -1,
          'stalls': stalls,
        };
      case 'setNormalizationGain':
        _normEnabled = args['enabled'] == true;
        _normGainMb = (args['gainMb'] as num?)?.toInt() ?? 0;
        await _applyVolume();
        return null;
      case 'setEqualizer':
        _eqEnabled = args['enabled'] == true;
        final bands = args['bands'];
        if (bands is List) {
          for (var i = 0; i < math.min(5, bands.length); i++) {
            _eqBandsDb[i] = (bands[i] as num?)?.toDouble() ?? 0.0;
          }
        }
        await _applyEffects();
        // Recompute volume headroom whenever EQ boost changes so positive bands never clip.
        await _applyVolume();
        return null;
      case 'setPitch':
        final rawPitch = (args['pitch'] as num?)?.toDouble();
        if (rawPitch != null && rawPitch.isFinite) {
          _pitch = rawPitch.clamp(0.25, 4.0);
          await _applyEffects();
        }
        return null;
      case 'setSkipSilence':
        // See DesktopPlatform.skipSilenceUnavailable.
        if (_reportedUnsupported.add(call.method)) {
          _note('${call.method} is not available on a computer');
        }
        return null;
      case 'setMetering':
        // The Mac's FFmpeg has no astats, the meter's filter: the glow
        // rests there rather than take the equaliser down with it.
        if (!hasMeterFilter) return null;
        _metering = args['on'] == true;
        if (_metering != _meterInChain) {
          _meterInChain = _metering;
          await _applyEffects();
        }
        return null;
      case 'getLevel':
        return _readLevel();
      case 'waveform':
        // No decoder to read a file's loudness from; the slider shows its
        // neutral shape.
        return null;
      case 'listOutputs':
        return _listOutputs();
      case 'setOutput':
        return _setOutput((args['id'] as num?)?.toInt() ?? -1);
      case 'watchOutputs':
        _watchingOutputs = args['enable'] == true;
        return null;
    }
    return HostedChannels.notImplemented;
  }

  // ── Playback ─────────────────────────────────────────────────────────

  Future<void> _playVideo(Map args) async {
    final videoId = '${args['videoId'] ?? ''}';
    final autoPlay = args['autoPlay'] as bool? ?? true;
    final url = '${args['url'] ?? ''}';
    final localPath = '${args['localPath'] ?? ''}';
    final ua = '${args['userAgent'] ?? ''}';
    // Recover contentLength from the URL's &clen= parameter when omitted (C14).
    final rawLength = (args['contentLength'] as num?)?.toInt() ?? 0;
    final length = rawLength > 0
        ? rawLength
        : int.tryParse(RegExp(r'[?&]clen=(\d+)').firstMatch(url)?.group(1) ?? '') ?? 0;

    final generation = ++_generation;
    _currentVideoId = videoId;
    _nextVideoId = '';
    _upcomingSource = null;
    _awaitingItem = false;
    _heldStartMs = 0;
    _playWhenReady = autoPlay;

    // A downloaded or cached file.
    if (localPath.isNotEmpty) {
      _sendBuffering(false);
      await _start(localPath, videoId, autoPlay: autoPlay, expectedGeneration: generation);
      if (_generation == generation) {
        HostedChannels.send(channel, 'onFetched', {'videoId': videoId});
      }
      return;
    }

    // A podcast or radio stream: a direct http(s) URL id, no YouTube song to fetch first.
    if (videoId.startsWith('http')) {
      final target = url.isNotEmpty ? url : videoId;
      if (!isPublicHttpUrl(target)) {
        _note('playVideo refused non-public stream URL');
        HostedChannels.send(channel, 'onPlayerError', {'playWhenReady': _playWhenReady});
        return;
      }
      _awaitingItem = true;
      _sendBuffering(true);
      await _silencePreviousSong();
      if (_generation != generation) return;
      // mpv follows redirects unchecked: walk them here first (every hop
      // public by DNS, no https to http), as Android's radio client does.
      final resolved = await resolvePublicStreamUrl(target, userAgent: ua);
      if (_generation != generation) return;
      if (resolved == null) {
        _awaitingItem = false;
        _sendBuffering(false);
        _note('playVideo refused a stream redirecting to a non-public address');
        HostedChannels.send(channel, 'onPlayerError', {'playWhenReady': _playWhenReady});
        return;
      }
      _sendBuffering(false);
      await _start(resolved, videoId,
          autoPlay: _playWhenReady, userAgent: ua, expectedGeneration: generation);
      return;
    }

    // A YouTube song: fetched whole, and played from the moment its first
    // bytes are in (FetchServer reads them to mpv while the fetch runs), so a
    // tap costs the link and the first second of audio, not the whole
    // download. If the fetch can't be read along, the song waits for its file
    // as before: the player holds the previous song (see _awaitingItem).
    final fetcher = await _fetcherReady();
    if (_generation != generation) return;
    final ready = fetcher.take(videoId);
    if (ready != null) {
      _note('playVideo $videoId: on disk, starting from the file');
      _sendBuffering(false);
      await _start(ready.path, videoId,
          autoPlay: _playWhenReady, expectedGeneration: generation);
      if (_generation == generation) {
        HostedChannels.send(channel, 'onFetched', {'videoId': videoId});
      }
      return;
    }
    final seed = url.isNotEmpty
        ? StreamSource(url, userAgent: ua, contentLength: length)
        : null;
    // Wanted for as long as this is the song, paused or not: a stopped fetch
    // would leave mpv waiting on half a song.
    final fetched = fetcher.fetch(videoId,
        seed: seed, wanted: () => _generation == generation);
    if (fetcher.progressOf(videoId) != null) {
      final server = _fetchServer ??= FetchServer(fetcher, log: _note);
      final address = await server.urlFor(videoId);
      if (_generation != generation) return;
      // The fetch may have already completed or failed while `urlFor` yielded:
      // never hand mpv a dead localhost URL (which caused HTTP 404 + double
      // onPlayerError + fake 12ms tap-to-sound).
      if (fetcher.progressOf(videoId) == null) {
        final done = fetcher.take(videoId);
        if (done != null) {
          _note('playVideo $videoId: on disk, starting from the file');
          _sendBuffering(false);
          await _start(done.path, videoId,
              autoPlay: _playWhenReady, expectedGeneration: generation);
          if (_generation == generation) {
            HostedChannels.send(channel, 'onFetched', {'videoId': videoId});
          }
          return;
        }
        _note('playVideo $videoId: fetch failed before start');
        _sendBuffering(false);
        if (_errorSentGeneration != generation) {
          _errorSentGeneration = generation;
          HostedChannels.send(channel, 'onPlayerError', {'playWhenReady': _playWhenReady});
        }
        return;
      }
      _note('playVideo $videoId: playing while it is fetched');
      _sendBuffering(false);
      await _start(address, videoId,
          autoPlay: _playWhenReady, expectedGeneration: generation);
      // Do NOT await `fetched` here (C6): handle('playVideo') returns as soon as
      // playback starts so Dart updates UI/cache/preload immediately while the
      // remainder of the file downloads in the background.
      unawaited(fetched.then((file) async {
        if (_generation != generation) return;
        if (file != null) {
          _note('playVideo $videoId: whole on disk');
          HostedChannels.send(channel, 'onFetched', {'videoId': videoId});
          return;
        }
        if (fetcher.isLong(videoId)) {
          // Too long to fetch (a mix, a long video): streamed from where it got to.
          final at = _player?.state.position.inMilliseconds ?? 0;
          final src = seed ?? await _resolve(videoId, 0);
          if (_generation != generation) return;
          if (src != null && isPublicHttpUrl(src.url)) {
            _note('playVideo $videoId: too long to fetch; streaming it from ${at}ms');
            _heldStartMs = at;
            await _start(src.url, videoId,
                autoPlay: _playWhenReady,
                userAgent: src.userAgent,
                expectedGeneration: generation);
            return;
          }
        }
        if (_errorSentGeneration == generation) return;
        _errorSentGeneration = generation;
        _note('playVideo $videoId: fetch failed while playing');
        HostedChannels.send(channel, 'onPlayerError', {'playWhenReady': _playWhenReady});
      }));
      return;
    }
    _awaitingItem = true;
    _sendBuffering(true);
    await _silencePreviousSong();
    unawaited(fetched.then((file) async {
      if (_generation != generation) return;
      if (file != null) {
        _sendBuffering(false);
        await _start(file.path, videoId,
            autoPlay: _playWhenReady, expectedGeneration: generation);
        if (_generation == generation) {
          HostedChannels.send(channel, 'onFetched', {'videoId': videoId});
        }
        return;
      }
      if (fetcher.isLong(videoId)) {
        // Too long to wait for whole (a mix, a long video): stream it.
        final src = seed ?? await _resolve(videoId, 0);
        if (_generation != generation) return;
        if (src != null && isPublicHttpUrl(src.url)) {
          _sendBuffering(false);
          await _start(src.url, videoId,
              autoPlay: _playWhenReady,
              userAgent: src.userAgent,
              expectedGeneration: generation);
          return;
        }
      }
      _awaitingItem = false;
      _sendBuffering(false);
      HostedChannels.send(channel, 'onPlayerError', {'playWhenReady': _playWhenReady});
    }));
  }

  Future<void> _start(String uri, String videoId,
      {required bool autoPlay, String? userAgent, int? expectedGeneration}) async {
    final player = await _ensurePlayer();
    if (expectedGeneration != null && _generation != expectedGeneration) return;
    final startAt = _heldStartMs;
    _heldStartMs = 0;
    _awaitingItem = false;
    // Opening anything supersedes a song held for a missing output.
    _waitingForOutput = null;
    _itemUserAgent = userAgent;
    // A quiet pause whose event never came must not swallow a real one later.
    _quietPause = false;
    _lastBuffering = false;
    _itemReady = false;
    _itemEnded = false;
    _pendingSeekMs = null;
    _switchingCount++;
    _itemVideoId = videoId;
    _itemUri = uri;
    _mpvLogsThisItem = 0;
    _lastMpvLog = '';
    _playWhenReady = autoPlay;
    try {
      await player.open(
        Media(
          uri,
          start: startAt > 0 ? Duration(milliseconds: startAt) : null,
          httpHeaders: (userAgent != null && userAgent.isNotEmpty)
              ? {'User-Agent': userAgent}
              : null,
        ),
        play: autoPlay,
      );
      if (player.state.rate != _speed) await player.setRate(_speed);
    } finally {
      _switchingCount = math.max(0, _switchingCount - 1);
    }
    // Fast local/cached files often emit duration while _switchingCount > 0,
    // which _onDuration drops. Catch up now so seeks aren't swallowed forever.
    if (!_switching && !_itemReady && player.state.duration > Duration.zero) {
      _onDuration(player.state.duration);
    }
    if (autoPlay) _lastPlayAt = DateTime.now();
    if (startAt > 0) _note('held seek ${startAt}ms applied at the start');
    _reassertState();
    _syncPositionTimer();
  }

  Future<void> _pause() async {
    _playWhenReady = false;
    await _player?.pause();
    _reassertState();
  }

  /// Guard against infinite reopen loops if an audio output is listed by the OS
  /// yet persistently refuses to open.
  int _outputReopenAttempts = 0;

  Future<void> _resume() async {
    final held = _waitingForOutput;
    if (held != null) {
      // No output to play on: remember that the listener wants it playing, and
      // reopen now if Windows lists an output after all. Otherwise it stays
      // paused rather than claiming to play into nothing.
      _outputReopenAttempts = 0;
      _waitingForOutput = (
        uri: held.uri,
        videoId: held.videoId,
        userAgent: held.userAgent,
        positionMs: held.positionMs,
        play: true,
      );
      _outputsChanged(_devices);
      if (_waitingForOutput != null) {
        _note('play pressed with no audio output — it plays once one appears');
        _reassertState();
      }
      return;
    }
    _playWhenReady = true;
    if (_awaitingItem) {
      // Played once the new song is in (see _start); playing now would
      // restart the previous one.
      _reassertState();
      return;
    }
    if (_player == null || _itemUri.isEmpty) {
      // Nothing loaded in libmpv (e.g. after failed cold load or stop): tell
      // Dart to reload instead of faking a playing state with zero audio.
      _playWhenReady = false;
      _reassertState();
      HostedChannels.send(channel, 'onPlayerError', {'playWhenReady': true});
      return;
    }
    if (_itemEnded) {
      // libmpv closes the item on EOF; reopen from start/held position so
      // Repeat One and manual replay restart cleanly.
      await _start(_itemUri, _itemVideoId,
          autoPlay: true, userAgent: _itemUserAgent);
      return;
    }
    _lastPlayAt = DateTime.now();
    await _player!.play();
    _reassertState();
  }

  Future<void> _stop() async {
    _playWhenReady = false;
    _awaitingItem = false;
    _itemEnded = false;
    _heldStartMs = 0;
    _pendingSeekMs = null;
    _waitingForOutput = null;
    _outputReopenAttempts = 0;
    _lastPlaying = false;
    _generation++;
    _currentVideoId = '';
    _itemVideoId = '';
    _itemUri = '';
    _switchingCount++;
    try {
      await _player?.stop();
    } finally {
      _switchingCount = math.max(0, _switchingCount - 1);
    }
    _syncPositionTimer();
    _sendBuffering(false);
  }

  Future<void> _seek(int ms) async {
    final held = _waitingForOutput;
    if (held != null) {
      _waitingForOutput = (
        uri: held.uri,
        videoId: held.videoId,
        userAgent: held.userAgent,
        positionMs: ms,
        play: held.play,
      );
      _lastPositionMs = ms;
      _note('seek ${ms}ms saved while waiting for audio output');
      return;
    }
    if (_awaitingItem) {
      _heldStartMs = ms;
      _note('seek ${ms}ms held until the song is ready');
      return;
    }
    final player = _player;
    if (player == null) return;
    if (_itemEnded && _itemUri.isNotEmpty) {
      // After EOF mpv has already closed the media; reopen paused at `ms` so
      // a following `resume()` (Repeat One) or paused scrub lands at `ms`.
      _heldStartMs = ms;
      await _start(_itemUri, _itemVideoId,
          autoPlay: false, userAgent: _itemUserAgent);
      return;
    }
    if (!_itemReady) {
      if (player.state.duration > Duration.zero) {
        _onDuration(player.state.duration);
      } else {
        // A seek before the file has opened would be dropped by mpv.
        _pendingSeekMs = ms;
        return;
      }
    }
    _lastSeekAt = DateTime.now();
    await player.seek(Duration(milliseconds: ms));
    _emitPosition();
  }

  /// Tells the app the actual playing state, even when nothing changed: the
  /// app's play and pause are guarded on its own idea of the state, so once
  /// the two disagree nothing else would correct it.
  void _reassertState() {
    final playing = _player?.state.playing ?? false;
    _lastPlaying = playing;
    HostedChannels.send(channel, 'onIsPlayingChanged',
        {'isPlaying': playing, 'playWhenReady': _playWhenReady});
  }

  // ── Events ───────────────────────────────────────────────────────────

  /// Set while Auvy itself pauses the previous song for a song change (see
  /// [_silencePreviousSong]): that pause isn't the listener's.
  bool _quietPause = false;

  /// The previous song stops the moment another is chosen, rather than playing
  /// on under the new song's title until that one's file is in. Only when it is
  /// playing; nothing tells the app the music stopped, and the new song starts
  /// with the play intent as it is then.
  Future<void> _silencePreviousSong() async {
    final player = _player;
    if (player == null || !player.state.playing) return;
    _quietPause = true;
    await player.pause();
    _note('previous song stopped for the song change');
  }

  void _onPlaying(bool playing) {
    if (!playing && _quietPause) {
      // The previous song, stopped for the song change: not a pause.
      _quietPause = false;
      _lastPlaying = false;
      _syncPositionTimer();
      return;
    }
    if (playing != _lastPlaying) {
      _lastPlaying = playing;
      HostedChannels.send(channel, 'onIsPlayingChanged',
          {'isPlaying': playing, 'playWhenReady': _playWhenReady});
    }
    _syncPositionTimer();
  }

  void _onBuffering(bool buffering) {
    if (buffering == _lastBuffering) return;
    _lastBuffering = buffering;
    // Only a stall in the middle of a song counts for the bitrate ladder: a
    // start, a seek and a resume pass through the same state.
    final state = _player?.state;
    if (buffering && state != null && _playWhenReady) {
      final pos = state.position;
      final dur = state.duration;
      final atEnd = dur > Duration.zero && pos >= dur - const Duration(seconds: 1);
      final now = DateTime.now();
      if (pos > const Duration(seconds: 3) &&
          !atEnd &&
          now.difference(_lastSeekAt) > const Duration(seconds: 2) &&
          now.difference(_lastPlayAt) > const Duration(seconds: 2)) {
        _stallCount++;
      }
    }
    _sendBuffering(buffering);
  }

  void _sendBuffering(bool buffering) =>
      HostedChannels.send(channel, 'onBuffering', {'buffering': buffering});

  void _onDuration(Duration duration) {
    if (_switching || duration <= Duration.zero || _itemReady) return;
    _itemReady = true;
    final pending = _pendingSeekMs;
    _pendingSeekMs = null;
    if (pending != null) {
      _lastSeekAt = DateTime.now();
      _player?.seek(Duration(milliseconds: pending));
    }
    _emitPosition();
  }

  void _onCompleted(bool completed) {
    if (!completed || _switching || _itemUri.isEmpty || _awaitingItem) return;
    _itemEnded = true;
    _note('item ended -> onTrackEnded');
    _syncPositionTimer();
    HostedChannels.send(channel, 'onTrackEnded');
  }

  String _lastMpvLog = '';
  int _mpvLogsThisItem = 0;

  /// Into the activity log (which redacts), a line once even if mpv repeats
  /// it, and at most 40 per item, so a failing stream can't flood the log.
  void _onMpvLog(PlayerLog log) {
    final line = '${log.prefix}: ${log.text.trim()}';
    // mpv accepts any `af` string and only fails when a file opens: the file
    // then refuses to play, and so would every one after it. The effects are
    // switched off for this run and the app's retry plays the song without
    // them.
    if (_effectsShape.isNotEmpty &&
        !_effectsFailed &&
        log.level.toLowerCase() == 'error' &&
        RegExp(r'^(lavfi|user_filter_wrapper):|Audio filter initiali[sz](?:ed|ation) failed').hasMatch(line)) {
      _effectsFailed = true;
      _note('audio effects failed to build — off until the app restarts ($line)');
      unawaited(_applyEffects());
    }
    if (line == _lastMpvLog || _mpvLogsThisItem >= 40) return;
    _lastMpvLog = line;
    _mpvLogsThisItem++;
    _note('mpv ${log.level} $line');
  }

  void _onError(String error) {
    if (_switching) return;
    _note('item failed: $error');
    // No audio output at all ("There are no playback devices available",
    // "Could not open/initialize audio device"): a monitor's speakers vanish
    // when it sleeps, headphones disconnect. Not a stream fault: reported as
    // one, the app's heal would lower the quality tier, end songs and hold one
    // "waiting for connectivity". Pause here and reopen the song where it was
    // once an output appears.
    if (RegExp('audio device|playback devices', caseSensitive: false).hasMatch(error) &&
        _itemUri.isNotEmpty) {
      final held = _waitingForOutput;
      final savedUri = _itemUri;
      final savedVideoId = _itemVideoId;
      final savedUserAgent = _itemUserAgent;
      final savedPos = held != null && held.uri == _itemUri ? held.positionMs : _lastPositionMs;
      final savedPlay = held != null && held.uri == _itemUri ? held.play : _playWhenReady;
      // If a pinned device vanished, release the pin back to system default so
      // reopening doesn't loop forever against the dead device name.
      if (_preferredDevice != 'auto' && !_devices.any((d) => d.name == _preferredDevice)) {
        _preferredDevice = 'auto';
        unawaited(_player?.setAudioDevice(AudioDevice.auto()));
      }
      _waitingForOutput = (
        uri: savedUri,
        videoId: savedVideoId,
        userAgent: savedUserAgent,
        positionMs: savedPos,
        play: savedPlay,
      );
      _playWhenReady = false;
      _lastPlaying = false;
      _positionTimer?.cancel();
      _positionTimer = null;
      // Pause libmpv explicitly so it never continues advancing silently to EOF
      // and flipping Dart back to playing on the next position tick.
      unawaited(_player?.pause());
      HostedChannels.send(channel, 'onIsPlayingChanged',
          {'isPlaying': false, 'playWhenReady': false});
      _note('no audio output — holding "$_itemVideoId" at '
          '${_waitingForOutput!.positionMs}ms until one appears (not a stream fault)');
      // On sleep/wake, the OS often emits the new device list BEFORE libmpv
      // surfaces the stale-handle error. Retry once after a short settle if an
      // output is already present.
      if (_devices.any((d) => d.name != 'auto') && _outputReopenAttempts < 2) {
        _outputReopenAttempts++;
        final gen = _generation;
        Future<void>.delayed(const Duration(milliseconds: 600), () {
          if (_generation != gen || _waitingForOutput == null) return;
          _outputsChanged(_devices);
        });
      }
      return;
    }
    // A fetched file mpv can't read is deleted, so the app's heal fetches it
    // again instead of failing the same way. Only a fault in the file itself:
    // any other failure would fail the same way on a fresh copy, and fetching
    // it again costs the whole song each time.
    final fetcher = _fetcher;
    final fileFault =
        RegExp('format|demux|corrupt|truncat|read', caseSensitive: false).hasMatch(error);
    if (fileFault && fetcher != null && fetcher.discard(_itemUri)) {
      _note('discarded the unreadable fetched file');
    }
    if (_itemUri.startsWith('http')) {
      invalidateResolvedStreamUrl(_itemUri);
      // If mpv could not connect to our local loopback FetchServer (e.g.
      // socket dropped across sleep/wake), close and clear it so the next start
      // binds a fresh loopback listener. Avoid tearing it down on ordinary
      // HTTP 404s ("Failed to open"), where the server itself is healthy.
      if (_itemUri.startsWith('http://127.0.0.1:') &&
          RegExp('connection refused|could not connect|timed out|reset by peer',
                  caseSensitive: false)
              .hasMatch(error)) {
        final dead = _fetchServer;
        _fetchServer = null;
        if (dead != null) unawaited(dead.close());
      }
    }
    // Long tracks (>20 min) stop local fetching and hand over to direct
    // streaming inside `fetched.then(...)`. Suppress the transient loopback
    // error emitted when FetchServer closes the stream so Dart does not race
    // that handover with heal/skip.
    if (_itemUri.startsWith('http://127.0.0.1:') &&
        (_fetcher?.isLong(_itemVideoId) ?? false)) {
      _note('suppressing loopback error during long-track streaming handover');
      return;
    }
    if (_errorSentGeneration == _generation) return;
    _errorSentGeneration = _generation;
    HostedChannels.send(channel, 'onPlayerError', {'playWhenReady': _playWhenReady});
  }

  /// The position feed runs at 2 Hz while playing and stops at rest, with one
  /// last tick so the app sees where it stopped.
  void _syncPositionTimer() {
    final playing = _player?.state.playing ?? false;
    if (playing) {
      _positionTimer ??=
          Timer.periodic(const Duration(milliseconds: 500), (_) => _emitPosition());
    } else {
      _positionTimer?.cancel();
      _positionTimer = null;
      _emitPosition();
    }
  }

  /// Outputs came or went. A song held for a missing output reopens where it
  /// was as soon as there is one (`auto` is always listed; any other entry is
  /// a real device), and plays only if it was playing.
  void _outputsChanged(List<AudioDevice> devices) {
    _devices = devices;
    // Release a detached pin back to system default (matching Android's
    // releasePinOnDetach) so playback never wedges on a vanished device name.
    if (_preferredDevice != 'auto' && !devices.any((d) => d.name == _preferredDevice)) {
      _preferredDevice = 'auto';
      unawaited(_player?.setAudioDevice(AudioDevice.auto()));
    }
    if (_watchingOutputs) {
      HostedChannels.send('com.auvy.app/output', 'outputsChanged', null);
    }
    final held = _waitingForOutput;
    if (held == null || !devices.any((d) => d.name != 'auto')) return;
    _waitingForOutput = null;
    if (held.uri != _itemUri) return;
    _note('an audio output is back — reopening "${held.videoId}" at ${held.positionMs}ms');
    _heldStartMs = held.positionMs;
    unawaited(_start(held.uri, held.videoId,
        autoPlay: held.play, userAgent: held.userAgent));
  }

  void _emitPosition() {
    final state = _player?.state;
    if (state == null || _itemUri.isEmpty) return;
    if (state.position > Duration.zero) {
      _lastPositionMs = state.position.inMilliseconds;
      _outputReopenAttempts = 0;
    }
    _prefetchIfDue(state.position, state.duration, state.playing);
    HostedChannels.send(channel, 'onPosition', {
      'positionMs': state.position.inMilliseconds,
      'durationMs': state.duration.inMilliseconds,
      'isPlaying': state.playing,
      'playWhenReady': _playWhenReady,
      'videoId': _itemVideoId,
    });
  }

  // ── The next song ────────────────────────────────────────────────────

  void _setUpcoming(Map args) {
    final videoId = '${args['videoId'] ?? ''}';
    if (videoId.isEmpty) return;
    _nextVideoId = videoId;
    final local = '${args['localPath'] ?? ''}';
    final url = '${args['url'] ?? ''}';
    if (local.isNotEmpty || url.isEmpty || videoId.startsWith('http')) {
      // A downloaded song is already a file; without a URL there is nothing
      // to fetch ahead.
      _upcomingSource = null;
      return;
    }
    final rawLen = (args['contentLength'] as num?)?.toInt() ?? 0;
    final len = rawLen > 0
        ? rawLen
        : int.tryParse(RegExp(r'[?&]clen=(\d+)').firstMatch(url)?.group(1) ?? '') ?? 0;
    _upcomingSource = StreamSource(url,
        userAgent: '${args['userAgent'] ?? ''}',
        contentLength: len);
    // Lazily ensure the fetcher is initialized even if the current track played
    // from a local file, so _prefetchIfDue has a fetcher ready near track end.
    if (_fetcher == null) unawaited(_fetcherReady());
  }

  /// Fetches the next song once the current one is in its last seconds, so a
  /// song the listener skips costs no data.
  void _prefetchIfDue(Duration position, Duration duration, bool playing) {
    final source = _upcomingSource;
    final fetcher = _fetcher;
    if (source == null || fetcher == null || !playing) return;
    final lead = Duration(
        milliseconds: (_prefetchLead.inMilliseconds * math.max(1.0, _speed)).round());
    if (duration <= Duration.zero || duration - position > lead) return;
    final videoId = _nextVideoId;
    _upcomingSource = null;
    if (fetcher.fileFor(videoId) != null || fetcher.isFetching(videoId)) return;
    fetcher
        .fetch(videoId, seed: source, wanted: () => _nextVideoId == videoId ||
            _currentVideoId == videoId)
        .then((file) {
      _note(file != null
          ? 'prefetch: $videoId on disk before its turn'
          : 'prefetch: $videoId not fetched; it is fetched when it plays');
      if (file != null && _nextVideoId == videoId) {
        HostedChannels.send(channel, 'onFetched', {'videoId': videoId});
      }
    });
  }

  // ── Keeping a song ───────────────────────────────────────────────────

  /// Copies a fetched song to [targetPath] (no network), as the phones do.
  Future<Map<String, Object?>> _promote(Map args) async {
    final videoId = '${args['videoId'] ?? ''}';
    final target = '${args['targetPath'] ?? ''}';
    final wanted = (args['contentLength'] as num?)?.toInt() ?? 0;
    if (videoId.isEmpty || target.isEmpty || videoId.startsWith('http')) {
      return {'promoted': false, 'reason': 'invalid'};
    }
    final file = (await _fetcherReady()).fileFor(videoId);
    if (file == null) return {'promoted': false, 'reason': 'not fetched'};
    final length = await file.length();
    if (wanted > 0 && wanted != length) {
      return {'promoted': false, 'reason': 'another format on disk'};
    }
    try {
      final out = File(target);
      await out.parent.create(recursive: true);
      await file.copy(target);
      _note('promote: $videoId copied from the fetched file (${length}B) — no download');
      return {'promoted': true, 'bytes': length};
    } catch (e) {
      try {
        await File(target).delete();
      } catch (_) {}
      return {'promoted': false, 'reason': 'copy failed: $e'};
    }
  }

  // ── Volume ───────────────────────────────────────────────────────────

  /// The app's volume (a linear amplitude, 0..1, as on the phones) times the
  /// loudness trim, as mpv's volume.
  ///
  /// The trim stays in the volume, outside the filter chain, so it keeps
  /// working if the effects are ever switched off (see [_onMpvLog]). mpv's
  /// volume is cubic (amplitude = (volume / 100)³), so the
  /// amplitude is converted back. A boost is capped at +6 dB: there is no
  /// limiter after it, and more would clip a loud passage.
  Future<void> _applyVolume() async {
    final player = _player;
    if (player == null) return;
    var amplitude = _volume;
    var db = 0.0;
    if (_normEnabled && _normGainMb != 0) {
      db += (_normGainMb / 100).clamp(-20.0, 6.0);
    }
    // Apply EQ headroom attenuation when positive EQ bands are active so loud
    // passages don't hard-clip in libmpv's filter graph (matches iOS AuvyAudioTap).
    if (_eqEnabled && !_effectsFailed) {
      final maxBoost = _eqBandsDb.fold<double>(0.0, (m, b) => b > m ? b : m);
      if (maxBoost > 0.0) db -= maxBoost * 0.5;
    }
    if (db != 0.0) {
      amplitude *= math.pow(10, db / 20).toDouble();
    }
    await player.setVolume(100 * math.pow(amplitude.clamp(0.0, 2.0), 1 / 3).toDouble());
  }

  // ── Audio effects ────────────────────────────────────────────────────

  bool _eqEnabled = false;
  final List<double> _eqBandsDb = List.filled(5, 0.0);
  double _pitch = 1.0;

  /// The glow asks for levels (the player page is open).
  bool _metering = false;
  bool _meterInChain = false;

  /// Which effects the bundled FFmpeg can build. Windows' libmpv carries the
  /// full set; the Mac's (libmpv-darwin-build, "audio-default") has the
  /// equalizer but not astats (the meter) or asetrate and atempo (key shift),
  /// and one missing filter fails the whole chain.
  static bool get hasMeterFilter => !Platform.isMacOS;
  static bool get hasPitchFilters => !Platform.isMacOS;

  static const String _macRoots = '/etc/ssl/cert.pem';

  /// Whether a gain change can go to one band (`af-command` with a target).
  static bool get bandCommands => !Platform.isMacOS;

  static bool _listEquals(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// The chain mpv holds, with the band gains left out: when only a gain
  /// changes, that band is told so, rather than the chain rebuilt.
  String _effectsShape = '';
  List<double> _appliedBandsDb = List.filled(5, 0.0);

  /// A chain this libmpv couldn't build (see [_onMpvLog]).
  bool _effectsFailed = false;

  /// The phones' equaliser bands: peaking filters at the Android system
  /// equaliser's centres and width, so saved bands sound as they were tuned
  /// (see EqualizerAudioProcessor.kt).
  static const List<int> eqCentresHz = [60, 230, 910, 3600, 14000];
  static const double eqQ = 0.96;

  /// The `af` value for the effects that are on; empty when none are.
  @visibleForTesting
  static String effectsChain({
    required bool eq,
    required List<double> bandsDb,
    required double pitch,
    required bool meter,
  }) {
    final parts = <String>[];
    if (eq) {
      final bands = [
        for (var i = 0; i < eqCentresHz.length; i++)
          'equalizer@b$i=f=${eqCentresHz[i]}:t=q:w=$eqQ:g=${_gain(bandsDb[i])}',
      ];
      parts.add('@eq:lavfi=[${bands.join(',')}]');
    }
    if ((pitch - 1.0).abs() > 0.0005) parts.add('@pitch:lavfi=[${pitchGraph(pitch)}]');
    if (meter) {
      parts.add('@meter:lavfi=[astats=metadata=1:reset=1:'
          'measure_perchannel=none:measure_overall=RMS_level]');
    }
    return parts.join(',');
  }

  /// Key shift without a change of speed: the samples are relabelled at a
  /// higher or lower rate (the pitch and the speed move together), resampled
  /// back, and the tempo undone. One atempo covers 0.5 to 2, so a larger step
  /// is chained.
  @visibleForTesting
  static String pitchGraph(double pitch) {
    const rate = 48000;
    final shifted = (rate * pitch).round();
    var tempo = rate / shifted;
    final steps = <String>[];
    while (tempo < 0.5) {
      steps.add('atempo=0.5');
      tempo /= 0.5;
    }
    while (tempo > 2.0) {
      steps.add('atempo=2');
      tempo /= 2.0;
    }
    steps.add('atempo=${tempo.toStringAsFixed(6)}');
    return 'aresample=$rate,asetrate=$shifted,aresample=$rate,${steps.join(',')}';
  }

  static String _gain(double db) => db.clamp(-15.0, 15.0).toStringAsFixed(2);

  /// Gives mpv the chain for the effects that are on. A change of gain alone
  /// goes to that band; anything else rebuilds the chain, which mpv does
  /// without moving the position.
  Future<void> _applyEffects() async {
    final native = _player?.platform;
    if (native is! NativePlayer) return;
    final on = !_effectsFailed;
    final eq = on && _eqEnabled;
    final pitch = on && hasPitchFilters ? _pitch : 1.0;
    final meter = on && _meterInChain && hasMeterFilter;
    final shape = effectsChain(eq: eq, bandsDb: const [0, 0, 0, 0, 0], pitch: pitch, meter: meter);
    try {
      // The Mac's older mpv takes no target in af-command ("has only 3
      // arguments") and reports the refusal only in its log, so a gain change
      // there rebuilds the chain, which also keeps the position.
      if (shape == _effectsShape && !bandCommands) {
        if (!eq || _listEquals(_eqBandsDb, _appliedBandsDb)) return;
      } else if (shape == _effectsShape) {
        if (!eq) return;
        for (var i = 0; i < 5; i++) {
          if (_eqBandsDb[i] == _appliedBandsDb[i]) continue;
          await native.command(['af-command', 'eq', 'g', _gain(_eqBandsDb[i]), 'equalizer@b$i']);
          _appliedBandsDb[i] = _eqBandsDb[i];
        }
        return;
      }
      await native.setProperty(
          'af', effectsChain(eq: eq, bandsDb: _eqBandsDb, pitch: pitch, meter: meter));
      _effectsShape = shape;
      _appliedBandsDb = List.of(_eqBandsDb);
    } catch (e) {
      _note('audio effects not applied: $e');
    }
  }

  /// The loudness of what is playing, as the phones report it: the RMS
  /// amplitude, 0 to 1.
  Future<double> _readLevel() async {
    final native = _player?.platform;
    if (!_metering || !_meterInChain || _effectsFailed || native is! NativePlayer) return 0.0;
    if (!(_player?.state.playing ?? false)) return 0.0;
    try {
      return levelFromMetadata(await native.getProperty('af-metadata/meter'));
    } catch (_) {
      return 0.0;
    }
  }

  static final RegExp _rmsLevelRe = RegExp(r'RMS_level"\s*:\s*"(-?[0-9.]+|-inf)"');

  /// The RMS amplitude in mpv's meter metadata
  /// (`{"lavfi.astats.Overall.RMS_level":"-21.07"}`, in dBFS).
  @visibleForTesting
  static double levelFromMetadata(String metadata) {
    final m = _rmsLevelRe.firstMatch(metadata);
    final db = double.tryParse(m?.group(1) ?? '');
    if (db == null) return 0.0;
    return math.pow(10, db / 20).toDouble().clamp(0.0, 1.0);
  }

  // ── Outputs ──────────────────────────────────────────────────────────

  // Stable IDs per device name so a hot-plug between listOutputs and setOutput
  // cannot select the wrong audio device.
  final Map<String, int> _deviceIdsByName = {};
  int _nextDeviceId = 1;

  int _idForDevice(String name) =>
      _deviceIdsByName.putIfAbsent(name, () => _nextDeviceId++);

  String? _currentRouteKind() {
    final active = _player?.state.audioDevice;
    if (active != null && active.name != 'auto' && active.description.isNotEmpty) {
      return _kindFor(active.description);
    }
    if (_preferredDevice != 'auto') {
      for (final d in _devices) {
        if (d.name == _preferredDevice) return _kindFor(d.description);
      }
    }
    for (final d in _devices) {
      if (d.name != 'auto') return _kindFor(d.description);
    }
    return null;
  }

  Future<List<Map<String, Object?>>> _listOutputs() async {
    if (_devices.isEmpty) {
      final player = await _ensurePlayer();
      if (_devices.isEmpty && player.state.audioDevices.isNotEmpty) {
        _devices = player.state.audioDevices;
      }
    }
    final activeName = _player?.state.audioDevice.name ?? 'auto';
    final out = <Map<String, Object?>>[];
    var markedDefault = false;
    for (final d in _devices) {
      if (d.name == 'auto') continue;
      final isDefault = activeName != 'auto'
          ? d.name == activeName
          : !markedDefault;
      if (isDefault) markedDefault = true;
      out.add({
        'id': _idForDevice(d.name),
        'name': d.description,
        'kind': _kindFor(d.description),
        'isPreferred': d.name == _preferredDevice,
        'isDefault': isDefault,
        'isCar': false,
      });
    }
    return out;
  }

  Future<bool> _setOutput(int id) async {
    final player = await _ensurePlayer();
    if (id < 0) {
      _preferredDevice = 'auto';
      await player.setAudioDevice(AudioDevice.auto());
      return true;
    }
    AudioDevice? device;
    for (final d in _devices) {
      if (_deviceIdsByName[d.name] == id) {
        device = d;
        break;
      }
    }
    if (device == null) return false;
    _preferredDevice = device.name;
    await player.setAudioDevice(device);
    return true;
  }

  /// Releases libmpv, the loopback FetchServer, HTTP pool and timers on app exit.
  Future<void> dispose() async {
    _disposed = true;
    if (identical(_activeInstance, this)) _activeInstance = null;
    _positionTimer?.cancel();
    _positionTimer = null;
    for (final s in _subs.toList()) {
      await s.cancel();
    }
    _subs.clear();
    await _fetchServer?.close();
    _fetchServer = null;
    _fetcher?.sweepPartials();
    _fetcher?.close();
    _fetcher = null;
    _playerInit = null;
    await _player?.dispose();
    _player = null;
  }

  /// The output's kind from the name Windows gives it.
  static String _kindFor(String description) {
    final d = description.toLowerCase();
    if (d.contains('bluetooth') || d.contains('hands-free') || d.contains('airpods') ||
        d.contains('buds')) {
      return 'bluetooth';
    }
    if (d.contains('headphone') || d.contains('headset')) return 'headphones';
    if (d.contains('usb')) return 'usb';
    if (d.contains('hdmi') || d.contains('display') || d.contains('nvidia') ||
        d.contains('amd high definition')) {
      return 'hdmi';
    }
    if (d.contains('speaker')) return 'speaker';
    return 'other';
  }

  void _note(String message) => HostedChannels.send(
      channel, 'onNativeNote', {
        'msg': message.replaceAllMapped(_loopbackSecret, (m) => '127.0.0.1:${m[1]}/…/'),
      });

  /// The fetch server's secret path in a URL that mpv quotes in its errors
  /// (FetchServer). Notes reach the activity log, which the user can share,
  /// so the path is never written out.
  static final RegExp _loopbackSecret = RegExp(r'127\.0\.0\.1:(\d+)/[^/\s]+/');
}

import AVFoundation
import Flutter
import Foundation
import MediaPlayer

/// The iOS side of `com.auvy.app/native_player`.
///
/// Playback lives natively on both platforms (not in a Flutter plugin) so it
/// survives the OS trying to sleep the process. This is the counterpart of
/// `NativePlayerManager.kt` and answers the same method names with the same
/// argument shapes, so `native_audio_engine.dart` works unchanged.
///
/// Where AVPlayer can't do what ExoPlayer does (`setPitch`, `setSkipSilence`),
/// the method says so to Dart rather than pretending. The equaliser and the
/// loudness trim run in an audio tap (AuvyAudioTap).
final class AuvyPlayer: NSObject {

    static let channelName = "com.auvy.app/native_player"

    /// The live instance, so the static logger can reach the Dart channel.
    /// Weak: the logger must never be the reason this object stays alive.
    private static weak var shared: AuvyPlayer?

    private let channel: FlutterMethodChannel
    private var player = AVQueuePlayer()
    private var notificationObserversRegistered = false
    private lazy var loader = AuvyStreamLoader(resolver: self)

    /// Synchronises fields read from background fetch cancellation closures
    /// (`playGeneration`, `currentVideoId`, `nextVideoId`).
    private let stateLock = NSLock()

    /// The videoId of the item now playing, so callbacks can name it.
    private var _currentVideoId: String = ""
    private var currentVideoId: String {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _currentVideoId }
        set { stateLock.lock(); _currentVideoId = newValue; stateLock.unlock() }
    }
    /// The videoId of the item actually in the player. `currentVideoId` changes
    /// when a load starts, but the previous song stays in the player (and keeps
    /// ticking) until the new file is ready; position ticks name this one, so
    /// Dart can tell the previous song's ticks apart.
    private var itemVideoId: String = ""

    /// The next track, fetched to disk shortly before the current one ends so the
    /// change starts from a local file. Otherwise each change resolves and downloads
    /// the next track in the gap, about a second of silence (up to three). Only in
    /// the last [prefetchLeadSeconds], so a track the listener skips costs no
    /// data.
    private var upcomingSource: (videoId: String, source: AuvyStreamSource)?
    private static let prefetchLeadSeconds = 25.0
    /// The track being fetched ahead, and the plays waiting for it: a change that
    /// arrives mid-fetch waits for that fetch rather than downloading the same file
    /// again (two writers on one path corrupt it).
    private var prefetchingVideoId = ""
    private var prefetchWaiters: [(URL?) -> Void] = []
    /// Tracks fetched ahead, by video id, with FIFO insertion order for bounded eviction.
    private var prefetchedFiles: [String: URL] = [:]
    private var prefetchedOrder: [String] = []
    /// The track Dart named as next (setUpcoming). A fetch ahead that finishes
    /// after Dart named another is kept, but not announced (onFetched).
    private var _nextVideoId = ""
    private var nextVideoId: String {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _nextVideoId }
        set { stateLock.lock(); _nextVideoId = newValue; stateLock.unlock() }
    }


    private var metadataOutput: (AVPlayerItem, AVPlayerItemMetadataOutput)?
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var bufferObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var durationObservation: NSKeyValueObservation?
    private var volumeObservation: NSKeyValueObservation?

    /// Last reported values, so Dart hears only what actually changed.
    private var lastIsPlaying = false
    /// Set while Auvy itself pauses the previous song for a song change (see
    /// silencePreviousSong): that pause isn't the listener's, so Dart isn't told.
    private var quietPause = false
    private var lastBuffering = false
    /// The user's play/pause INTENT, which survives an error — unlike `isPlaying`,
    /// which has already gone false by the time a buffer underrun surfaces.
    private var playWhenReady = false

    /// A track is being fetched and its item isn't in the player yet: the player
    /// still holds the PREVIOUS song. A seek or play asked for now is meant for
    /// the new track, so the seek is held here and applied once the new item is
    /// ready, and a play only records the intent. Otherwise a song handed over at
    /// 25 s started at 0:00, because the seek went to the old song, and Dart's
    /// play restarted the old song for a second meanwhile.
    private var awaitingItem = false
    private var heldStartMs: Int64 = 0
    private var startSeekObservation: NSKeyValueObservation?
    /// Stalls since Dart last asked, read-and-cleared: the question is "has
    /// anything gone wrong since the last decision?", so a running total would keep
    /// re-triggering the same downgrade.
    private var stallCount = 0
    /// When the last seek was asked for, so its re-buffer is not a "stall".
    private var lastSeekUptime: TimeInterval = 0
    /// When playback was last started or resumed; see the stall count.
    private var lastPlayUptime: TimeInterval = 0

    // MARK: Setup

    init(messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: AuvyPlayer.channelName, binaryMessenger: messenger)
        super.init()
        channel.setMethodCallHandler { [weak self] call, result in
            self?.handle(call, result: result)
        }
        AuvyPlayer.shared = self
        configureAudioSession()
        observePlayer()
        registerRemoteCommands()
    }

    /// `.playback` is what keeps audio alive with the screen off. Without it — and
    /// without the `audio` background mode in Info.plist — iOS suspends the process
    /// at the first lock, which is the single most load-bearing behaviour the app has.
    private func configureAudioSession() {
        activatePlaybackSession()
        // No interruption observer here: Dart subscribes to audio_session's
        // interruption events (player_system.dart) and decides what to do on both
        // platforms; a second observer here would handle the same event twice.
        //
        // Activating the session is this class's job, though: Dart never takes audio
        // focus itself (on Android the native layer owns it too).
    }

    /// Claim the `.playback` category with `.longFormAudio` route-sharing policy,
    /// and re-claim it before every start. `.longFormAudio` tells iOS/AirPlay/Control
    /// Center/HomePod that Auvy is a music player rather than short-form audio, and
    /// re-claiming ensures song recognition's `.playAndRecord` never leaves audio on
    /// the earpiece.
    @discardableResult
    private func activatePlaybackSession() -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            if session.category != .playback || session.mode != .default || session.routeSharingPolicy != .longFormAudio {
                try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            }
            try session.setActive(true)
            return true
        } catch {
            note("audio session setup failed: \(error.localizedDescription)")
            return false
        }
    }

    private func observePlayer() {
        // Keep the finished item in `currentItem` instead of popping it to nil at
        // EOF, so Repeat One (`seek(0)` + `resume()`) and `itemDidEnd` always see
        // the finished track cleanly.
        player.actionAtItemEnd = .pause

        // ~2Hz, matching the Android feed the UI clock is built around.
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main) { [weak self] _ in self?.emitPosition() }

        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let status = p.timeControlStatus
            let position = p.currentTime().seconds
            let duration = p.currentItem?.duration.seconds ?? .nan
            let handleStatus: () -> Void = { [weak self] in
                guard let self = self else { return }
                let playing = status == .playing
                if playing != self.lastIsPlaying {
                    self.lastIsPlaying = playing
                    AuvyPlayer.log("timeControlStatus -> \(status.rawValue) isPlaying=\(playing)")
                    if !playing && self.quietPause {
                        // The previous song, stopped for the song change: not a pause.
                        self.quietPause = false
                    } else {
                        self.send("onIsPlayingChanged",
                                  ["isPlaying": playing, "playWhenReady": self.playWhenReady])
                    }
                }
                let buffering = status == .waitingToPlayAtSpecifiedRate
                if buffering != self.lastBuffering {
                    self.lastBuffering = buffering
                    let atEnd = duration.isFinite && position >= duration - 1
                    let afterSeek = ProcessInfo.processInfo.systemUptime - self.lastSeekUptime < 2
                    let afterPlay = ProcessInfo.processInfo.systemUptime - self.lastPlayUptime < 2
                    if buffering && self.playWhenReady && position.isFinite && position > 3
                        && !atEnd && !afterSeek && !afterPlay {
                        self.stallCount += 1
                    }
                    self.send("onBuffering", ["buffering": buffering])
                }
            }
            if Thread.isMainThread { handleStatus() } else { DispatchQueue.main.async(execute: handleStatus) }
        }

        if !notificationObserversRegistered {
            notificationObserversRegistered = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(itemDidEnd(_:)),
                name: .AVPlayerItemDidPlayToEndTime, object: nil)
            NotificationCenter.default.addObserver(
                self, selector: #selector(itemFailed(_:)),
                name: .AVPlayerItemFailedToPlayToEndTime, object: nil)
            NotificationCenter.default.addObserver(
                self, selector: #selector(mediaServicesWereReset(_:)),
                name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        }

        // Media volume reaching zero, for the "pause when muted" setting. Only the
        // transition from >0 to 0 is sent, not repeats while already muted.
        volumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.old, .new]) {
            [weak self] _, change in
            let prev = change.oldValue ?? 1.0
            let curr = change.newValue ?? 1.0
            if prev > 0.0001 && curr <= 0.0001 { self?.send("onVolumeMuted", nil) }
        }
    }

    /// iOS `mediaserverd` restarted (after prolonged backgrounding, Bluetooth/CarPlay
    /// glitches, or memory pressure). Existing `AVQueuePlayer` instances become
    /// permanently invalid, so rebuild the player, re-attach observers and audio
    /// session, and ask Dart to reload if playback was intended.
    @objc private func mediaServicesWereReset(_ notification: Notification) {
        let recover: () -> Void = { [weak self] in
            guard let self = self else { return }
            self.note("iOS media services were reset — rebuilding AVQueuePlayer")
            let wantedPlay = self.playWhenReady
            if let obs = self.timeObserver {
                self.player.removeTimeObserver(obs)
                self.timeObserver = nil
            }
            self.statusObservation = nil
            self.bufferObservation = nil
            self.itemStatusObservation = nil
            self.durationObservation = nil
            self.startSeekObservation = nil
            self.volumeObservation = nil
            self.metadataOutput = nil
            self.awaitingItem = false
            self.heldStartMs = 0
            self.quietPause = false
            self.lastIsPlaying = false
            self.lastBuffering = false
            self.playGeneration += 1
            self.currentVideoId = ""
            self.itemVideoId = ""
            self.player = AVQueuePlayer()
            self.configureAudioSession()
            self.observePlayer()
            self.send("onBuffering", ["buffering": false])
            if wantedPlay {
                self.send("onPlayerError", ["playWhenReady": true])
            } else {
                self.playWhenReady = false
                self.send("onIsPlayingChanged", ["isPlaying": false, "playWhenReady": false])
            }
        }
        if Thread.isMainThread { recover() } else { DispatchQueue.main.async(execute: recover) }
    }

    /// Deliberately empty: audio_service owns the remote commands on iOS
    /// (AudioServicePlugin registers them on MPRemoteCommandCenter and routes them
    /// to Dart). A second set here would make one lock-screen or headset press
    /// act twice, and since Dart's togglePlay is relative the two would fight.
    private func registerRemoteCommands() {}

    // MARK: Channel

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {
        case "playVideo":
            playVideo(args)
            result(nil)

        case "pause":
            pause(); result(nil)

        case "setMetering":
            // The player cover's glow follows the music only while it's on screen.
            AuvyAudioTap.shared.setMetering((args["on"] as? Bool) ?? false, item: player.currentItem)
            result(nil)

        case "getLevel":
            result(Double(player.timeControlStatus == .playing ? AuvyAudioTap.shared.level : 0))

        case "waveform":
            // A song's real waveform (AuvyWaveform), named by its video id so Dart can
            // drop an answer that arrives after the song changed: the playing file's,
            // or, for another song, the file fetched ahead for it (Dart asks when it
            // hears onFetched).
            let buckets = (args["buckets"] as? Int) ?? 400
            let wanted = args["videoId"] as? String ?? ""
            let videoId: String
            let url: URL
            if wanted.isEmpty || wanted == itemVideoId,
               let playing = (player.currentItem?.asset as? AVURLAsset)?.url {
                videoId = itemVideoId
                url = playing
            } else if !wanted.isEmpty, let file = prefetchedFiles[wanted],
                      FileManager.default.fileExists(atPath: file.path) {
                videoId = wanted
                url = file
            } else {
                // Asked for a song whose file isn't in yet (the previous song stays in
                // the player until it is): answer at once rather than decode a file
                // nobody wants.
                result(nil); return
            }
            // Skipping through songs starts requests; only the newest is decoded.
            AuvyWaveform.requests.increment()
            let request = AuvyWaveform.requests.value
            DispatchQueue.global(qos: .utility).async {
                let peaks = AuvyWaveform.decode(url: url, buckets: buckets) {
                    AuvyWaveform.requests.value != request
                }
                DispatchQueue.main.async {
                    result(peaks.map { ["videoId": videoId, "peaks": $0] as [String: Any] })
                }
            }

        case "resume":
            resume(); result(nil)

        case "stop":
            playWhenReady = false
            AuvyAudioTap.shared.resetLevel()
            awaitingItem = false
            heldStartMs = 0
            startSeekObservation = nil
            // Invalidate any in-flight fetch: otherwise a fetch that finishes after
            // Dart said stop would still pass the generation check and start playing.
            playGeneration += 1
            player.pause()
            player.removeAllItems()
            currentVideoId = ""
            itemVideoId = ""
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            send("onBuffering", ["buffering": false])
            result(nil)

        case "seek":
            let ms = (args["positionMs"] as? NSNumber)?.int64Value ?? 0
            if awaitingItem {
                // For the track still being fetched (see awaitingItem).
                heldStartMs = ms
                AuvyPlayer.log("seek \(ms)ms held until the track is ready")
                result(nil)
                return
            }
            // Remote HTTP streams (podcasts/audiobooks) start with status == .unknown;
            // AVFoundation silently drops seeks issued before .readyToPlay, so hold
            // and apply as soon as the item becomes ready.
            if let item = player.currentItem, item.status == .unknown {
                AuvyPlayer.log("seek \(ms)ms deferred until HTTP item is readyToPlay")
                startSeekObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] i, _ in
                    guard i.status == .readyToPlay else { return }
                    DispatchQueue.main.async {
                        guard let self = self, self.player.currentItem === i,
                              self.startSeekObservation != nil else { return }
                        self.startSeekObservation = nil
                        self.lastSeekUptime = ProcessInfo.processInfo.systemUptime
                        i.seek(to: CMTime(value: ms, timescale: 1000),
                               toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                            DispatchQueue.main.async { self?.emitPosition() }
                        }
                    }
                }
                result(nil)
                return
            }
            lastSeekUptime = ProcessInfo.processInfo.systemUptime
            player.seek(to: CMTime(value: ms, timescale: 1000),
                        toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                DispatchQueue.main.async { self?.emitPosition() }
            }
            result(nil)

        case "setSpeed":
            if let raw = (args["speed"] as? NSNumber)?.floatValue, raw.isFinite {
                let speed = min(4.0, max(0.25, raw))
                // Pitch stays constant through a rate change because every item is
                // created with `.spectral` (see start). Not reassigned here: the
                // algorithm is fixed per item, and switching it mid-play can click.
                // An unchanged speed is not re-applied: every rate assignment
                // reconfigures the time-stretch, which is audible.
                //
                // Applied whenever the player means to play (rate is non-zero, including
                // while it waits on data), not only while it is audibly playing: otherwise
                // a change sent during a brief wait is only stored for the next play, and
                // Dart, believing it applied, never sends it again. A paused player
                // (rate 0) picks up currentSpeed when it resumes.
                if player.rate != 0 && abs(player.rate - speed) > 0.0001 {
                    player.rate = speed
                    if abs(player.rate - speed) > 0.001 {
                        note("rate \(speed) not taken (player at \(player.rate))")
                    }
                }
                currentSpeed = speed
            }
            result(nil)

        case "setVolume":
            if let raw = (args["volume"] as? NSNumber)?.floatValue, raw.isFinite {
                player.volume = min(1.0, max(0.0, raw))
            }
            result(nil)

        case "setUpcoming":
            setUpcoming(args); result(nil)

        case "advanceToUpcoming":
            result(advanceToUpcoming(args["videoId"] as? String ?? ""))

        case "clearUpcoming":
            clearUpcoming(); result(nil)

        case "prewarmNext":
            // Dart names the next track this way when the gapless setting is off.
            // iOS never queues the item anyway, so both paths do the same thing:
            // fetch the next file ahead (see setUpcoming).
            setUpcoming(args)
            result(nil)

        // The pull half of AuvyNetworkTally — see its note in
        // AuvyStreamLoader. Android has the identical method name on the
        // same channel, so the Dart side needs no platform branch.
        case "drainAudioBytes":
            result(NSNumber(value: AuvyNetworkTally.drain()))
            return

        case "clearUrlCache":
            loader.clearAll()
            upcomingSource = nil
            result(nil)

        case "repairAudioFile":
            // Run file I/O off the Main Thread so large download repairs never hitch UI.
            if let path = args["path"] as? String, !path.isEmpty {
                let url = URL(fileURLWithPath: path)
                DispatchQueue.global(qos: .utility).async {
                    let repaired = AuvyMP4Repair.repairIfFragmented(at: url)
                    DispatchQueue.main.async { result(repaired) }
                }
            } else {
                result(false)
            }

        case "promoteFromPlayCache":
            // "Save from stream", as on Android: copy a track already fetched instead
            // of downloading it again. Every played track sits complete (and repaired) in
            // tmp/auvy-tracks.
            let args = call.arguments as? [String: Any] ?? [:]
            let videoId = args["videoId"] as? String ?? ""
            let targetPath = args["targetPath"] as? String ?? ""
            let wanted = (args["contentLength"] as? NSNumber)?.int64Value ?? 0
            guard !videoId.isEmpty, !targetPath.isEmpty, !videoId.hasPrefix("http") else {
                result(["promoted": false, "reason": "invalid"]); return
            }
            DispatchQueue.global(qos: .utility).async {
                let answer = AuvyPlayer.promoteFetchedTrack(
                    videoId: videoId, to: URL(fileURLWithPath: targetPath), wanted: wanted)
                DispatchQueue.main.async { result(answer) }
            }

        case "isMusicActive":
            result(AVAudioSession.sharedInstance().isOtherAudioPlaying)

        case "getNetworkStats":
            result(networkStats())

        case "setEqualizer":
            // Applied through an audio tap on each item (see AuvyAudioTap), so the
            // track already playing picks it up too.
            AuvyAudioTap.shared.setEqualizer(
                enabled: args["enabled"] as? Bool ?? false,
                bands: (args["bands"] as? [NSNumber])?.map { $0.doubleValue } ?? [])
            AuvyAudioTap.shared.attachIfNeeded(to: player.currentItem)
            result(nil)

        case "setNormalizationGain":
            AuvyAudioTap.shared.setNormalization(
                enabled: args["enabled"] as? Bool ?? false,
                gainMb: (args["gainMb"] as? NSNumber)?.intValue ?? 0)
            AuvyAudioTap.shared.attachIfNeeded(to: player.currentItem)
            result(nil)

        case "setPitch", "setSkipSilence":
            result(unsupportedDSP(call.method))

        // Output routing. iOS does not let an app choose its output device — the
        // system route picker owns that — so these answer honestly rather than
        // pretending a selection was made.
        case "route":
            result(currentRouteName())
        case "carMode":
            result(isCarRoute())
        case "listOutputs":
            // iOS cannot enumerate AVAILABLE outputs — only the route in use, and
            // an app may not switch to a named device; the system route picker owns
            // that. Returning nothing made the sheet say it could not read the
            // device's outputs, which is wrong: it is known exactly what audio is
            // coming out of. So report the ACTIVE route, marked as the current
            // selection, and let the sheet's system-picker link do the choosing.
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
            result(outputs.enumerated().map { index, port in
                [
                    "id": index,
                    "name": port.portName,
                    "kind": AuvyPlayer.kind(for: port.portType),
                    // The active route IS the selection on iOS; nothing else can be.
                    "isPreferred": true,
                    "isDefault": port.portType == .builtInSpeaker,
                    "isCar": port.portType == .carAudio,
                ]
            })

        case "watchOutputs", "setOutput":
            result(nil)

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private var currentSpeed: Float = 1.0

    // MARK: Playback

    private func source(from args: [String: Any]) -> AuvyStreamSource? {
        guard let urlString = args["url"] as? String, let url = URL(string: urlString) else { return nil }
        var len = AuvyPlayer.int64(args["contentLength"])
        if len <= 0,
           let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let clenStr = comps.queryItems?.first(where: { $0.name == "clen" })?.value,
           let parsed = Int64(clenStr), parsed > 0 {
            len = parsed
        }
        return AuvyStreamSource(
            url: url,
            userAgent: args["userAgent"] as? String,
            contentLength: len)
    }

    /// contentLength arrives as an int from `playVideo` but as a String ("0" by
    /// default) from the resolver's reply, so accept both. Reading only NSNumber
    /// would yield 0 for the string form, and a length of 0 means an open-ended
    /// request, which googlevideo refuses.
    private static func int64(_ value: Any?) -> Int64 {
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text) ?? 0 }
        return 0
    }

    // Tracks are fetched to a complete file and repaired (see AuvyStreamLoader)
    // rather than played through AVAssetResourceLoader, which mis-parsed
    // YouTube's fragmented MP4s and reported double the real duration.

    /// Bumped on every start, so a fetch that finishes after the user has moved
    /// on is discarded instead of hijacking the player.
    private var _playGeneration: Int = 0
    private var playGeneration: Int {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _playGeneration }
        set { stateLock.lock(); _playGeneration = newValue; stateLock.unlock() }
    }

    private func playVideo(_ args: [String: Any]) {
        let videoId = args["videoId"] as? String ?? ""
        let autoPlay = args["autoPlay"] as? Bool ?? true
        playGeneration += 1
        let generation = playGeneration
        currentVideoId = videoId
        clearUpcoming()
        awaitingItem = false
        heldStartMs = 0
        startSeekObservation = nil

        // A downloaded file, or a podcast/radio stream with no length to fetch by.
        //
        // Downloads and the auto-cache are the same DASH-fragmented MP4s as streamed
        // tracks, so they need the same duration repair before playing (see
        // AuvyMP4Repair). The repair is a no-op for anything that isn't a fragmented
        // MP4 or is already repaired, and it reads only box headers, so it's cheap
        // enough to run inline.
        if let localPath = args["localPath"] as? String, !localPath.isEmpty {
            let fileURL = URL(fileURLWithPath: localPath)
            // Hold any immediate seek() (cold restore, podcast resume, handoff)
            // and honour any intervening pause() while box-header repair runs.
            playWhenReady = autoPlay
            awaitingItem = true
            silencePreviousSong()
            // Offload box-header repair off Main Thread so local playback never janks UI.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                _ = AuvyMP4Repair.repairIfFragmented(at: fileURL)
                DispatchQueue.main.async {
                    guard let self = self, self.playGeneration == generation else { return }
                    self.send("onBuffering", ["buffering": false])
                    self.start(AVPlayerItem(url: fileURL), autoPlay: self.playWhenReady)
                    self.send("onFetched", ["videoId": videoId])
                }
            }
            return
        }
        guard let src = source(from: args) else {
            // No URL yet: resolve, then fetch, on the loader's queue.
            fetchThenPlay(videoId: videoId, source: nil, generation: generation, autoPlay: autoPlay)
            return
        }
        if videoId.hasPrefix("http") {
            // Live radio or direct podcast URL: stream directly, once its
            // redirects are walked and checked (AVPlayer follows them
            // unchecked), as Android's radio client does. Hold any immediate
            // seek() (podcast resume) and honour intervening pause() while the
            // redirect check runs.
            AuvyPlayer.log("playVideo \(videoId): direct stream")
            playWhenReady = autoPlay
            awaitingItem = true
            silencePreviousSong()
            send("onBuffering", ["buffering": true])
            let startURL = src.url
            let userAgent = src.userAgent
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let checked = AuvyPublicStream.resolve(startURL, userAgent: userAgent)
                DispatchQueue.main.async {
                    guard let self = self, self.playGeneration == generation else { return }
                    self.send("onBuffering", ["buffering": false])
                    guard let url = checked else {
                        self.awaitingItem = false
                        AuvyPlayer.log("playVideo \(videoId): refused, a hop is not public")
                        self.send("onPlayerError", ["playWhenReady": self.playWhenReady])
                        return
                    }
                    let item = AuvyPlayer.makePlayerItem(url: url, userAgent: userAgent)
                    self.start(item, autoPlay: self.playWhenReady)
                }
            }
            return
        }
        fetchThenPlay(videoId: videoId, source: src, generation: generation, autoPlay: autoPlay)
    }

    /// Fetch the whole track to disk, then play the file.
    ///
    /// Slower to start than streaming, and worth it: fed through the resource
    /// loader, AVFoundation parsed a byte-perfect 230s stream as 460s and played
    /// the music followed by an equal stretch of silence. Podcasts never showed it
    /// because they have no content length and so never used that path at all.
    private func fetchThenPlay(videoId: String, source: AuvyStreamSource?,
                               generation: Int, autoPlay: Bool) {
        playWhenReady = autoPlay
        // Fetched ahead (see prefetch): start from that file, or wait for the fetch
        // that is still writing it.
        if let file = prefetchedFiles.removeValue(forKey: videoId),
           FileManager.default.fileExists(atPath: file.path) {
            AuvyPlayer.log("playVideo \(videoId): fetched ahead, starting from disk")
            send("onBuffering", ["buffering": false])
            start(AVPlayerItem(url: file), autoPlay: autoPlay)
            send("onFetched", ["videoId": videoId])
            return
        }
        // From here the item arrives later: until then the player still holds the
        // previous song (see awaitingItem), stopped, and the play intent may
        // change, so the item starts with playWhenReady as it is by then.
        awaitingItem = true
        silencePreviousSong()
        if videoId == prefetchingVideoId {
            send("onBuffering", ["buffering": true])
            prefetchWaiters.append { [weak self] url in
                guard let self = self, self.playGeneration == generation else { return }
                if let url = url {
                    self.send("onBuffering", ["buffering": false])
                    self.start(AVPlayerItem(url: url), autoPlay: self.playWhenReady)
                    self.send("onFetched", ["videoId": videoId])
                } else {
                    self.fetchThenPlay(videoId: videoId, source: source,
                                       generation: generation, autoPlay: self.playWhenReady)
                }
            }
            return
        }
        send("onBuffering", ["buffering": true])
        let token = loader.newToken(videoId: videoId, source: source)

        let resolve: () -> AuvyStreamSource? = { [weak self] in
            guard let self = self else { return nil }
            if let source = source { return source }
            return self.loader.resolveSynchronously(token: token, videoId: videoId)
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self, let src = resolve() else {
                DispatchQueue.main.async {
                    // Same check as the download below: if another track started
                    // meanwhile, this failure is the old track's. Reported, it would
                    // make Dart heal the new track (restarting it and distrusting its
                    // good local copy).
                    guard let self = self, self.playGeneration == generation else { return }
                    self.awaitingItem = false
                    self.send("onBuffering", ["buffering": false])
                    self.send("onPlayerError", ["playWhenReady": self.playWhenReady])
                }
                return
            }
            if self.loader.isLong(videoId) {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.playGeneration == generation else { return }
                    self.send("onBuffering", ["buffering": false])
                    self.start(AuvyPlayer.makePlayerItem(url: src.url, userAgent: src.userAgent),
                               autoPlay: self.playWhenReady)
                }
                return
            }
            self.loader.downloadToFile(
                token: token, videoId: videoId, source: src,
                cancelled: { [weak self] in self?.playGeneration != generation }
            ) { [weak self] fileURL in
                DispatchQueue.main.async {
                    guard let self = self, self.playGeneration == generation else { return }
                    self.send("onBuffering", ["buffering": false])
                    guard let fileURL = fileURL else {
                        if self.loader.isLong(videoId) {
                            self.start(AuvyPlayer.makePlayerItem(url: src.url, userAgent: src.userAgent),
                                       autoPlay: self.playWhenReady)
                            return
                        }
                        self.awaitingItem = false
                        self.send("onPlayerError", ["playWhenReady": self.playWhenReady])
                        return
                    }
                    self.start(AVPlayerItem(url: fileURL), autoPlay: self.playWhenReady)
                    self.send("onFetched", ["videoId": videoId])
                }
            }
        }
    }

    /// The previous song stops the moment another is chosen, rather than playing
    /// on under the new song's title until that one's file is in. Only when it is
    /// playing; marked as Auvy's own pause (quietPause), so nothing tells Dart the
    /// music stopped.
    /// Builds an AVPlayerItem carrying the stream's required User-Agent header
    /// when one was supplied (googlevideo 403s long mixes/streams without it).
    private static func makePlayerItem(url: URL, userAgent: String?) -> AVPlayerItem {
        if let ua = userAgent, !ua.isEmpty {
            let asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": ua]
            ])
            return AVPlayerItem(asset: asset)
        }
        return AVPlayerItem(url: url)
    }

    private func silencePreviousSong() {
        guard player.timeControlStatus == .playing else { return }
        quietPause = true
        player.pause()
        AuvyPlayer.log("previous song stopped for the song change")
    }

    private func start(_ item: AVPlayerItem, autoPlay: Bool) {
        // A quiet pause whose report never came must not swallow a real one later.
        quietPause = false
        // Log the duration read straight from the asset in DEBUG builds.
        #if DEBUG
        if let url = (item.asset as? AVURLAsset)?.url {
            let session = AVAudioSession.sharedInstance()
            AuvyPlayer.log(String(format: "session: rate=%.0fHz ioBuf=%.4fs out=%d route=%@",
                                  session.sampleRate, session.ioBufferDuration,
                                  session.outputNumberOfChannels,
                                  session.currentRoute.outputs.first?.portType.rawValue ?? "?"))
            Task {
                let asset = AVURLAsset(url: url)
                if let d = try? await asset.load(.duration) {
                    AuvyPlayer.log(String(format: "asset duration (direct): %.1fs", CMTimeGetSeconds(d)))
                }
            }
        }
        #endif
        // Use the spectral time-pitch algorithm, set before the item plays.
        item.audioTimePitchAlgorithm = .spectral
        player.removeAllItems()
        player.insert(item, after: nil)
        itemVideoId = currentVideoId
        observeItem(item)
        playWhenReady = autoPlay
        awaitingItem = false
        let startAt = heldStartMs
        heldStartMs = 0
        if startAt > 0 {
            AuvyAudioTap.shared.attachIfNeeded(to: item)
            // A position asked for while the file was fetched: applied once the item
            // is ready (a seek before that can be dropped), and only then does it
            // play, so the start of the song is never heard first.
            startSeekObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] i, _ in
                guard i.status == .readyToPlay else { return }
                DispatchQueue.main.async {
                    guard let self = self, self.player.currentItem === i,
                          self.startSeekObservation != nil else { return }
                    self.startSeekObservation = nil
                    self.lastSeekUptime = ProcessInfo.processInfo.systemUptime
                    i.seek(to: CMTime(value: startAt, timescale: 1000),
                           toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                        DispatchQueue.main.async {
                            guard let self = self, self.player.currentItem === i else { return }
                            AuvyPlayer.log("held seek \(startAt)ms applied (finished=\(finished))")
                            // Refused (a call is on): stay paused and say so, as
                            // play() does, rather than show playing in silence.
                            if self.playWhenReady && !self.activatePlaybackSession() {
                                self.playWhenReady = false
                            }
                            if self.playWhenReady {
                                self.lastPlayUptime = ProcessInfo.processInfo.systemUptime
                                self.player.playImmediately(atRate: self.currentSpeed)
                            }
                            self.reassertState()
                        }
                    }
                }
            }
            return
        }
        if autoPlay {
            // Attach the EQ/normalization/meter tap BEFORE playImmediately when needed
            // so the opening frames don't play unprocessed.
            AuvyAudioTap.shared.attachIfNeeded(to: item) { [weak self] in
                guard let self = self, self.player.currentItem === item, self.playWhenReady else { return }
                // Refused (a call is on): paused, as play() does.
                guard self.activatePlaybackSession() else {
                    self.playWhenReady = false
                    self.reassertState()
                    return
                }
                self.lastPlayUptime = ProcessInfo.processInfo.systemUptime
                self.player.playImmediately(atRate: self.currentSpeed)
            }
        } else {
            AuvyAudioTap.shared.attachIfNeeded(to: item)
        }
    }

    /// Live radio announces the current track in the stream itself (ICY).
    /// Attached only for remote streams, and only one output at a time, so
    /// outputs don't pile up over a long session.
    private func observeIcyMetadata(on item: AVPlayerItem) {
        detachMetadataOutput()
        guard (item.asset as? AVURLAsset)?.url.isFileURL == false else { return }
        let output = AVPlayerItemMetadataOutput(identifiers: nil)
        output.setDelegate(self, queue: .main)
        item.add(output)
        metadataOutput = (item, output)
    }

    private func detachMetadataOutput() {
        if let (item, output) = metadataOutput { item.remove(output) }
        metadataOutput = nil
    }

    private func observeItem(_ item: AVPlayerItem) {
        observeIcyMetadata(on: item)
        // KVO delivers the same resolved duration two or three times per item;
        // the track inspection below is async asset work, so it runs once.
        var reported = -1.0
        durationObservation = item.observe(\.duration, options: [.new]) { i, _ in
            let seconds = CMTimeGetSeconds(i.duration)
            guard seconds.isFinite, seconds > 0, seconds != reported else { return }
            reported = seconds
            AuvyPlayer.log(String(format: "item duration resolved: %.1fs", seconds))
            #if DEBUG
            Task {
                guard let track = try? await i.asset.loadTracks(withMediaType: .audio).first
                else { return }
                let rate = (try? await track.load(.estimatedDataRate)) ?? 0
                let scale = (try? await track.load(.naturalTimeScale)) ?? 0
                let range = (try? await track.load(.timeRange)) ?? .zero
                var sampleRate: Double = 0
                var formatID: FourCharCode = 0
                var framesPerPacket: UInt32 = 0
                if let descs = try? await track.load(.formatDescriptions) {
                    for d in descs {
                        if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(d) {
                            sampleRate = asbd.pointee.mSampleRate
                            formatID = asbd.pointee.mFormatID
                            framesPerPacket = asbd.pointee.mFramesPerPacket
                        }
                    }
                }
                let codec = String(format: "%c%c%c%c",
                                   (formatID >> 24) & 0xff, (formatID >> 16) & 0xff,
                                   (formatID >> 8) & 0xff, formatID & 0xff)
                AuvyPlayer.log(String(
                    format: "  track: codec=%@ framesPerPacket=%u sampleRate=%.0fHz timescale=%d dataRate=%.0fbps trackDur=%.1fs",
                    codec, framesPerPacket, sampleRate, scale, rate, CMTimeGetSeconds(range.duration)))
            }
            #endif
        }
        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] i, _ in
            guard i.status == .failed else { return }
            let reason = i.error?.localizedDescription ?? "unknown"
            let failedURL = (i.asset as? AVURLAsset)?.url
            DispatchQueue.main.async { [weak self] in
                guard let self = self, i === self.player.currentItem, i.status == .failed else { return }
                if let url = failedURL, url.scheme?.hasPrefix("http") == true {
                    AuvyPublicStream.invalidate(url)
                }
                AuvyPlayer.log("ITEM FAILED: \(reason)")
                self.note("item failed: \(reason)")
                self.send("onPlayerError", ["playWhenReady": self.playWhenReady])
            }
        }
    }

    private func pause() {
        playWhenReady = false
        player.pause()
        AuvyAudioTap.shared.resetLevel()
        reassertState()
    }

    /// Tell Dart the actual playing state, even when nothing changed.
    ///
    /// `onIsPlayingChanged` only fires on a KVO change, and Dart's play()/pause()
    /// are guarded on its own isPlaying (togglePlay is relative), so once the two
    /// sides disagree nothing corrects it. Restating after each explicit command
    /// keeps them in sync.
    private func reassertState() {
        let playing = player.timeControlStatus == .playing
        lastIsPlaying = playing
        AuvyPlayer.log("reassert isPlaying=\(playing) playWhenReady=\(playWhenReady)")
        send("onIsPlayingChanged", ["isPlaying": playing, "playWhenReady": playWhenReady])
    }

    private func resume() {
        playWhenReady = true
        if awaitingItem {
            // Played once the new track is in (see start); playing now would
            // restart the previous song.
            reassertState()
            return
        }
        guard let item = player.currentItem else {
            // Nothing loaded in AVQueuePlayer (e.g. after failed cold load or reset):
            // notify Dart so it reloads cleanly instead of staying silent.
            playWhenReady = false
            reassertState()
            send("onPlayerError", ["playWhenReady": true])
            return
        }
        guard activatePlaybackSession() else {
            playWhenReady = false
            reassertState()
            return
        }
        // If paused at EOF (e.g. queue ran dry with actionAtItemEnd = .pause),
        // rewind to 0:00 before resuming so Play actually replays the track.
        let dur = CMTimeGetSeconds(item.duration)
        let pos = CMTimeGetSeconds(player.currentTime())
        if dur.isFinite && dur > 0 && pos.isFinite && pos >= dur - 0.5 {
            lastSeekUptime = ProcessInfo.processInfo.systemUptime
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self = self, self.playWhenReady, self.player.currentItem === item else { return }
                    self.lastPlayUptime = ProcessInfo.processInfo.systemUptime
                    self.player.playImmediately(atRate: self.currentSpeed)
                    self.reassertState()
                }
            }
            return
        }
        lastPlayUptime = ProcessInfo.processInfo.systemUptime
        player.playImmediately(atRate: currentSpeed)
        reassertState()
    }

    // MARK: Gapless

    /// The upcoming track is NOT inserted into the AVQueuePlayer on iOS.
    ///
    /// A queued item would give a seamless join, but AVQueuePlayer's end-of-item
    /// signal doesn't reliably say whether currentItem has already swapped, so the
    /// track boundary would have to be guessed. Everything that happens at a
    /// boundary (crediting the play, caching, queue bookkeeping, the UI) depends
    /// on it, so the boundary stays with Dart: the item ends, Dart hears
    /// onTrackEnded and starts the next track. Its file is fetched ahead instead
    /// (see [upcomingSource]), so the start is still close to seamless.
    private func setUpcoming(_ args: [String: Any]) {
        let videoId = args["videoId"] as? String ?? ""
        guard !videoId.isEmpty else { return }
        // A downloaded track is already a file, and without a URL there is nothing to
        // fetch; either way the change goes the ordinary way.
        nextVideoId = videoId
        let local = args["localPath"] as? String ?? ""
        guard local.isEmpty, let src = source(from: args) else {
            upcomingSource = nil
            return
        }
        upcomingSource = (videoId, src)
        AuvyPlayer.log("setUpcoming \(videoId): fetched ahead near the end, NOT queued (see the note)")
    }

    /// Starts fetching the upcoming track once the current one is in its last
    /// seconds. Called with every position update.
    private func prefetchIfDue(position: Double, duration: Double) {
        guard let up = upcomingSource, prefetchingVideoId.isEmpty,
              position.isFinite, duration.isFinite, duration > 0,
              duration - position < AuvyPlayer.prefetchLeadSeconds * Double(max(1.0, currentSpeed)),
              player.timeControlStatus == .playing else { return }
        upcomingSource = nil
        if let file = prefetchedFiles[up.videoId], FileManager.default.fileExists(atPath: file.path) {
            return
        }
        let videoId = up.videoId
        prefetchingVideoId = videoId
        let token = loader.newToken(videoId: videoId, source: up.source)
        loader.downloadToFile(token: token, videoId: videoId, source: up.source,
                              cancelled: { [weak self] in
                                  self?.nextVideoId != videoId && self?.currentVideoId != videoId
                              }) { [weak self] url in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let url = url {
                    self.prefetchedOrder.removeAll { $0 == videoId }
                    self.prefetchedOrder.append(videoId)
                    self.prefetchedFiles[videoId] = url
                    while self.prefetchedOrder.count > 4 {
                        let oldest = self.prefetchedOrder.removeFirst()
                        self.prefetchedFiles.removeValue(forKey: oldest)
                    }
                }
                AuvyPlayer.log(url != nil
                    ? "prefetch: \(videoId) on disk before its turn"
                    : "prefetch: \(videoId) failed — it is fetched when it plays")
                if url != nil, self.nextVideoId == videoId {
                    self.send("onFetched", ["videoId": videoId])
                }
                if self.prefetchingVideoId == videoId { self.prefetchingVideoId = "" }
                let waiters = self.prefetchWaiters
                self.prefetchWaiters = []
                waiters.forEach { $0(url) }
            }
        }
    }

    /// Jump to an already-buffered upcoming item instead of preparing it again.
    ///
    /// Always false on iOS, since nothing is armed in the queue (see
    /// [setUpcoming]). Dart reads false as "prepare the track the ordinary way",
    /// which is what should happen.
    private func advanceToUpcoming(_ videoId: String) -> Bool {
        return false
    }

    /// Forget the next track on skip/prev/reorder/remove. Nothing is queued in the
    /// player (see setUpcoming), so only the pending fetch ahead is dropped.
    private func clearUpcoming() {
        nextVideoId = ""
        // A fetch already running finishes into the cache; only the pending one is
        // forgotten.
        upcomingSource = nil
    }

    // MARK: Events

    private func emitPosition() {
        guard let item = player.currentItem else { return }
        let position = CMTimeGetSeconds(player.currentTime())
        let duration = CMTimeGetSeconds(item.duration)
        prefetchIfDue(position: position, duration: duration)
        send("onPosition", [
            "positionMs": Int(max(0, position.isFinite ? position : 0) * 1000),
            "durationMs": Int(max(0, duration.isFinite ? duration : 0) * 1000),
            "isPlaying": player.timeControlStatus == .playing,
            "playWhenReady": playWhenReady,
            "videoId": itemVideoId,
        ])
    }

    @objc private func itemDidEnd(_ notification: Notification) {
        guard let ended = notification.object as? AVPlayerItem else { return }
        let handleEnd: () -> Void = { [weak self] in
            guard let self = self, !self.awaitingItem, ended === self.player.currentItem else { return }
            // Nothing is ever armed in the queue, so every end is a plain end and Dart
            // decides what happens next.
            AuvyPlayer.log("item ended -> onTrackEnded")
            self.send("onTrackEnded", nil)
        }
        if Thread.isMainThread { handleEnd() } else { DispatchQueue.main.async(execute: handleEnd) }
    }

    @objc private func itemFailed(_ notification: Notification) {
        let failed = notification.object as? AVPlayerItem
        let failedURL = (failed?.asset as? AVURLAsset)?.url
        let handleFail: () -> Void = { [weak self] in
            guard let self = self else { return }
            if let failed = failed, failed !== self.player.currentItem { return }
            if let url = failedURL, url.scheme?.hasPrefix("http") == true {
                AuvyPublicStream.invalidate(url)
            }
            self.send("onPlayerError", ["playWhenReady": self.playWhenReady])
        }
        if Thread.isMainThread { handleFail() } else { DispatchQueue.main.async(execute: handleFail) }
    }


    // MARK: Stats and routing

    /// What the network is actually doing, for the adaptive bitrate ladder.
    ///
    /// `-1` means "not measured yet" and is deliberately distinguishable from a bad
    /// reading — treating "don't know" as "bad" makes every cold start begin at the
    /// lowest quality. The stall count is read-and-cleared.
    private func networkStats() -> [String: Any] {
        // From the loader, the only place that touches the network. AVPlayer's
        // observedBitrate describes the player rather than the link, and a reading
        // under 40 kbps would drop Dart's quality ladder straight to its floor.
        let estimate = loader.bandwidthEstimateBps()
        let stalls = stallCount
        stallCount = 0
        AuvyPlayer.log("networkStats: estimate=\(estimate)bps stalls=\(stalls)")
        return ["bitrateEstimate": estimate, "stalls": stalls]
    }

    /// Map an iOS port type onto the `kind` strings audio_output_service expects.
    static func kind(for port: AVAudioSession.Port) -> String {
        switch port {
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP: return "bluetooth"
        case .headphones, .headsetMic: return "headphones"
        case .usbAudio: return "usb"
        case .HDMI, .airPlay: return "hdmi"
        case .builtInSpeaker, .builtInReceiver: return "speaker"
        default: return "other"
        }
    }

    private func currentRouteName() -> String {
        AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? ""
    }

    private func isCarRoute() -> Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
    }

    /// AVPlayer exposes no independent pitch shift and no silence trimmer.
    /// Honouring these would mean decoding through AVAudioEngine, which cannot
    /// stream from a URL the way this player must. Reported, not silently
    /// swallowed, so the setting can be hidden rather than appear to work.
    /// Methods already reported as unavailable, so each is noted once per launch
    /// (Dart sends the normalization gain with every track).
    private var reportedUnsupported = Set<String>()

    private func unsupportedDSP(_ method: String) -> Any? {
        if reportedUnsupported.insert(method).inserted {
            note("\(method) is not available on iOS (AVPlayer has no DSP chain)")
        }
        return nil
    }

    /// Copy a complete fetched track to `target`.
    ///
    /// AuvyStreamLoader names fetched files `<id>-<length>.m4a`, and a file is
    /// complete exactly when its size equals the length in its name, so a partial
    /// file can never be promoted. With several encodes on disk, the one Dart
    /// asked for wins, otherwise the largest (best bitrate). Copied, not moved,
    /// because it may be playing right now.
    static func promoteFetchedTrack(videoId: String, to target: URL, wanted: Int64) -> [String: Any] {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("auvy-tracks", isDirectory: true)
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else {
            return ["promoted": false, "reason": "not fetched"]
        }
        let prefix = "\(auvySafeFileStem(videoId))-"
        var best: (url: URL, length: Int64)?
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".m4a") {
            let lengthText = name.dropFirst(prefix.count).dropLast(".m4a".count)
            guard let declared = Int64(lengthText), declared > 0 else { continue }
            let url = dir.appendingPathComponent(name)
            let size = ((try? fm.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
            guard size == declared else { continue }
            if wanted > 0 && declared == wanted { best = (url, declared); break }
            if best == nil || declared > best!.length { best = (url, declared) }
        }
        guard let source = best else { return ["promoted": false, "reason": "not fetched"] }
        do {
            try fm.createDirectory(at: target.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.copyItem(at: source.url, to: target)
        } catch {
            try? fm.removeItem(at: target)
            return ["promoted": false, "reason": "copy failed: \(error.localizedDescription)"]
        }
        AuvyPlayer.log("promote: \(videoId) copied from the stream cache (\(source.length)B) — no download")
        return ["promoted": true, "bytes": source.length]
    }

    // MARK: Plumbing

    /// A native diagnostic, written where it can be exported. Three destinations,
    /// because each is unreliable in a different way:
    ///
    ///  • `onNativeNote` → Dart's `logEvent` → the app's own log, which is what
    ///    users export (as on Android). Prefixed `native:` by the Dart handler.
    ///  • the console (see [console]), for a `devicectl --console` session.
    ///  • a file in Application Support, which survives a dropped connection and
    ///    can be pulled with `devicectl device copy from`.
    static func log(_ message: String) {
        console(message)
        #if DEBUG
        logQueue.async { appendToLogFile(message) }
        shared?.note(message)
        #else
        logQueue.async { purgeLegacyReleaseLogOnce() }
        #endif
    }

    private static var purgedLegacyLog = false
    private static func purgeLegacyReleaseLogOnce() {
        guard !purgedLegacyLog else { return }
        purgedLegacyLog = true
        if let url = logFileURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// NSLog in DEBUG, stderr otherwise. NSLog writes to the persistent unified
    /// log (included in sysdiagnose), and these lines are timestamped video ids,
    /// i.e. listening history, so release builds keep them out of it. stderr still
    /// shows up under `devicectl device process launch --console`.
    private static func console(_ message: String) {
        #if DEBUG
        NSLog("[Auvy] %@", message)
        #else
        try? FileHandle.standardError.write(contentsOf: Data("[Auvy] \(message)\n".utf8))
        #endif
    }

    /// Also written to a file, since a `devicectl --console` session can drop
    /// and take the output with it.
    private static let logQueue = DispatchQueue(label: "app.auvy.nativelog")
    private static let maxLogBytes = 512 * 1024

    /// In APPLICATION SUPPORT, not Documents: Documents is published in the Files
    /// app, and this file is a timestamped list of every video id played. It is
    /// still pulled over USB with `--source "Library/Application Support/auvy-native.log"`.
    private static let logFileURL: URL? = {
        let fm = FileManager.default
        if let legacy = fm.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("auvy-native.log") {
            try? fm.removeItem(at: legacy)
        }
        guard let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("auvy-native.log")
    }()

    private static func appendToLogFile(_ message: String) {
        guard let url = logFileURL,
              let data = "\(Date().timeIntervalSince1970) \(message)\n".data(using: .utf8)
        else { return }
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            try? data.write(to: url)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableUrl = url
            try? mutableUrl.setResourceValues(values)
            return
        }
        // Bounded: start over rather than grow without limit on a long session.
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size]) as? Int ?? 0
        if size > maxLogBytes {
            try? data.write(to: url)
            return
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }

    private func send(_ method: String, _ arguments: Any?) {
        if Thread.isMainThread {
            channel.invokeMethod(method, arguments: arguments)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.channel.invokeMethod(method, arguments: arguments)
            }
        }
    }

    deinit {
        if let observer = timeObserver { player.removeTimeObserver(observer) }
        NotificationCenter.default.removeObserver(self)
    }
}

// MARK: - Resolving stream URLs from Dart

extension AuvyPlayer: AuvyStreamResolving {

    func resolveStream(videoId: String, expectContentLength: Int64,
                       completion: @escaping (AuvyStreamSource?) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { completion(nil); return }
            self.channel.invokeMethod("resolveStream", arguments: [
                "videoId": videoId,
                "expectContentLength": expectContentLength,
            ]) { reply in
                guard let map = reply as? [String: Any],
                      let urlString = map["url"] as? String,
                      let url = URL(string: urlString) else {
                    completion(nil); return
                }
                // Fall back to the length already playing: a same-format re-resolve is the
                // same file, so the previous length still describes it.
                let resolved = AuvyPlayer.int64(map["contentLength"])
                completion(AuvyStreamSource(
                    url: url,
                    userAgent: map["userAgent"] as? String,
                    contentLength: resolved > 0 ? resolved : expectContentLength))
            }
        }
    }

    /// A native diagnostic, forwarded so it appears in the app's exported log
    /// rather than only the Xcode console.
    func note(_ message: String) {
        send("onNativeNote", ["msg": message])
    }

    /// Snapshot of all file URLs currently held by AVPlayer (single main-thread hop).
    func inUseURLs() -> Set<URL> {
        let collect = { () -> Set<URL> in
            var result = Set<URL>()
            for item in self.player.items() {
                if let assetURL = (item.asset as? AVURLAsset)?.url {
                    result.insert(assetURL.standardizedFileURL)
                }
            }
            return result
        }
        if Thread.isMainThread {
            return collect()
        } else {
            return DispatchQueue.main.sync(execute: collect)
        }
    }

    /// Whether this file URL is currently loaded or queued in AVPlayer.
    func isURLInUse(_ url: URL) -> Bool {
        return inUseURLs().contains(url.standardizedFileURL)
    }
}


// MARK: - ICY stream metadata

extension AuvyPlayer: AVPlayerItemMetadataOutputPushDelegate {

    func metadataOutput(_ output: AVPlayerItemMetadataOutput,
                        didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
                        from track: AVPlayerItemTrack?) {
        var streamTitle: String?
        var stationName: String?
        for group in groups {
            for item in group.items {
                guard let value = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !value.isEmpty else { continue }
                switch item.identifier {
                case AVMetadataIdentifier.icyMetadataStreamTitle:
                    streamTitle = value
                case AVMetadataIdentifier.icyMetadataStreamURL:
                    stationName = value
                default:
                    // Some stations carry the title under the common key instead.
                    if item.commonKey == .commonKeyTitle, streamTitle == nil { streamTitle = value }
                }
            }
        }
        guard streamTitle != nil || stationName != nil else { return }
        send("onIcyMetadata", [
            "streamTitle": streamTitle as Any,
            "stationName": stationName as Any,
            "genre": NSNull(),
            "bitrate": NSNull(),
        ])
    }
}


/// Where a radio station or direct stream really plays from, or nil when it
/// must not be played. AVPlayer follows redirects itself, unchecked, so they
/// are followed here first: every hop must resolve to public addresses
/// (getaddrinfo, any port), and https may not hand off to plain http. Nothing
/// of the stream is read. Narrows DNS rebinding, can't close it: AVPlayer
/// resolves the final host again. HLS segment hosts aren't checked (that would
/// need an AVAssetResourceLoader). Blocks: call off the main thread.
enum AuvyPublicStream {
    private final class Probe: NSObject, URLSessionDataDelegate {
        var location: URL?
        var gotResponse = false
        var done = DispatchSemaphore(value: 0)
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            location = request.url
            completionHandler(nil) // checked by the caller before it is followed
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                        didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            gotResponse = true
            completionHandler(.cancel) // the stream itself: not read here
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            done.signal()
        }
    }

    /// Where a station's redirects led, for an hour: walking them waits for
    /// the server's first response (about a second for Icecast), so a station
    /// played again starts at once. The DNS check still runs every time.
    private static var walked: [URL: (URL, Date)] = [:]
    private static let walkedLock = NSLock()

    /// Evicts cached redirect entries pointing to or starting at [url] when
    /// playback fails (e.g. an expired signed CDN redirect for a podcast).
    static func invalidate(_ url: URL) {
        walkedLock.lock()
        walked = walked.filter { $0.key != url && $0.value.0 != url }
        walkedLock.unlock()
    }

    static func resolve(_ start: URL, userAgent: String? = nil) -> URL? {
        walkedLock.lock()
        let hit = walked[start]
        walkedLock.unlock()
        if let (end, at) = hit, Date().timeIntervalSince(at) < 3600 {
            return AuvySystemChannels.isPublicHttpURL(end, anyPort: true) ? end : nil
        }
        guard let end = walk(start, userAgent: userAgent) else { return nil }
        walkedLock.lock()
        if walked.count > 64 { walked.removeAll() }
        walked[start] = (end, Date())
        walkedLock.unlock()
        return end
    }

    private static func walk(_ start: URL, userAgent: String? = nil) -> URL? {
        var current = start
        var startedHttps = start.scheme?.lowercased() == "https"
        for _ in 0...10 {
            guard AuvySystemChannels.isPublicHttpURL(current, anyPort: true) else { return nil }
            let probe = Probe()
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 15
            let session = URLSession(configuration: cfg, delegate: probe, delegateQueue: nil)
            var req = URLRequest(url: current)
            if let ua = userAgent, !ua.isEmpty {
                req.setValue(ua, forHTTPHeaderField: "User-Agent")
            }
            session.dataTask(with: req).resume()
            let finished = probe.done.wait(timeout: .now() + 20) == .success
            session.invalidateAndCancel()
            // Unreachable, failed (TLS/DNS/connection error), or too slow: refused, as on Android.
            guard finished else { return nil }
            if let next = probe.location {
                if startedHttps && next.scheme?.lowercased() != "https" { return nil }
                if next.scheme?.lowercased() == "https" { startedHttps = true }
                current = next
                continue
            }
            guard probe.gotResponse else { return nil }
            return current
        }
        return nil // too many redirects
    }
}

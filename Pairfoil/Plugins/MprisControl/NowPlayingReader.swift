//
//  NowPlayingReader.swift
//  Pairfoil
//
//  What's playing on the Mac (a song in Music, a video in Safari), for the
//  phone's Multimedia control. Since macOS 15.4 only Apple-signed programs may
//  read Now Playing, so this runs MediaRemoteAdapter (Vendor/, BSD licence)
//  through /usr/bin/perl, which streams changes as JSON lines. If a future
//  macOS closes that door, the stream ends, the reader gives up after a few
//  tries, and the phone keeps the controls without a title.
//

import AppKit
import ImageIO
import UniformTypeIdentifiers

nonisolated struct MacNowPlaying: Sendable, Equatable {
    var title = ""
    var artist = ""
    var album = ""
    /// The app playing it, e.g. com.apple.Safari for a video in Safari.
    var app = ""
    var isPlaying = false
    /// Seconds.
    var duration: Double = 0
    /// Seconds into the track at `timestamp`.
    var elapsed: Double = 0
    var timestamp = Date()
    /// Names the track's artwork once it's been read, for the phone to ask for.
    var artworkURL: String?
    /// Playback speed, 1 for normal. MediaRemote reports 0 while paused,
    /// which isn't a speed (the phone would stop counting time with it).
    var rate: Double = 1
    /// MediaRemote's repeat mode (1 off, 2 one, 3 all), nil when the app
    /// doesn't report one.
    var repeatMode: Int?
    /// MediaRemote's shuffle mode (1 off, 2 albums, 3 tracks), nil when the
    /// app doesn't report one.
    var shuffleMode: Int?

    /// Changes when the track does.
    var trackKey: String { "\(app)|\(title)|\(artist)|\(album)" }

    /// Where playback is now, estimated from the last report at its speed.
    var position: Double {
        let now = elapsed + (isPlaying ? Date().timeIntervalSince(timestamp) * rate : 0)
        return duration > 0 ? min(now, duration) : now
    }

    /// MPRIS's loop status for a MediaRemote repeat mode, nil for one it
    /// doesn't know (0, unknown), which the phone then doesn't offer.
    static func loopStatus(repeatMode: Int?) -> String? {
        switch repeatMode {
        case 1: "None"
        case 2: "Track"
        case 3: "Playlist"
        default: nil
        }
    }

    static func repeatMode(loopStatus: String) -> Int? {
        switch loopStatus {
        case "None": 1
        case "Track": 2
        case "Playlist": 3
        default: nil
        }
    }

    /// MPRIS has shuffle on or off; MediaRemote's albums and tracks are both on.
    static func shuffle(shuffleMode: Int?) -> Bool? {
        switch shuffleMode {
        case 1: false
        case 2, 3: true
        default: nil
        }
    }

    /// Shuffling tracks, the one every player that shuffles has.
    static func shuffleMode(shuffle: Bool) -> Int { shuffle ? 3 : 1 }
}

/// Whether the Mac is playing something, as far as the reader knows.
nonisolated enum NowPlayingStatus: Sendable, Equatable {
    /// `app` is playing.
    case playing(app: String)
    /// Nothing is playing. `app` is the Now Playing app, paused, or nil
    /// when there is none (or it's Pairfoil showing the phone's track).
    case notPlaying(app: String?)
    /// The reader isn't running, hasn't reported yet, or gave up. Callers
    /// must not guess: a guess pressed ⏯ and started music.
    case unknown
}

nonisolated final class NowPlayingReader: @unchecked Sendable {
    static let shared = NowPlayingReader()

    /// Called on the reader's queue whenever what's playing changes.
    var onChange: ((MacNowPlaying?) -> Void)?

    private let queue = DispatchQueue(label: "com.harshmandan.pairfoil.nowplaying")
    private var process: Process?
    /// The reader's standard input. Nothing is written to it; it reaches end
    /// of file when Pairfoil exits, however it exits, which stops the reader.
    /// Without it a reader outlived a force-quit or crash, one per launch.
    private let lifeline = Lifeline()
    private var buffer = Data()
    private var wanted = false
    private var failures = 0
    private(set) var current: MacNowPlaying?
    /// Set once the running stream has reported, so a nil `current` means
    /// "nothing playing" rather than "don't know yet".
    private var hasReport = false
    /// The current track's artwork, read once per track.
    private var artwork: (url: String, data: Data)?

    private init() {
        // The reader is a separate process; it would outlive Pairfoil otherwise.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.sync {
                self?.wanted = false
                self?.process?.terminate()
            }
        }
    }

    private var script: URL? { Bundle.main.url(forResource: "mediaremote-adapter", withExtension: "pl") }
    private var framework: URL? { Bundle.main.privateFrameworksURL?.appendingPathComponent("MediaRemoteAdapter.framework") }

    func start() {
        queue.async {
            self.wanted = true
            self.failures = 0
            self.launch()
        }
    }

    func stop() {
        queue.async {
            self.wanted = false
            self.process?.terminate()
            self.process = nil
            self.hasReport = false
        }
    }

    func state() -> MacNowPlaying? {
        queue.sync { current }
    }

    func status() -> NowPlayingStatus {
        queue.sync {
            guard hasReport else { return .unknown }
            guard let current else { return .notPlaying(app: nil) }
            return current.isPlaying ? .playing(app: current.app) : .notPlaying(app: current.app)
        }
    }

    /// Sends an explicit command through the adapter, which macOS lets reach
    /// the Now Playing app where Pairfoil's own MediaRemote calls may not.
    /// False when the adapter isn't in the bundle.
    @discardableResult
    func send(_ command: MediaRemote.Command) -> Bool {
        guard let script, let framework else { return false }
        let process = Self.perl([script.path, framework.path, "send", String(command.rawValue)])
        DispatchQueue.global(qos: .userInitiated).async { try? process.run() }
        return true
    }

    /// The artwork named `url`, if it's still the current track's.
    func artwork(named url: String) -> Data? {
        queue.sync {
            guard let artwork, artwork.url == url else { return nil }
            return artwork.data
        }
    }

    /// Moves playback to `seconds` into the track.
    func seek(to seconds: Double) {
        guard let script, let framework else { return }
        try? Self.perl([script.path, framework.path, "seek", String(Int64(max(seconds, 0) * 1_000_000))]).run()
    }

    /// Sets the Now Playing app's repeat mode (1 off, 2 one, 3 all).
    func setRepeat(mode: Int) {
        guard let script, let framework else { return }
        try? Self.perl([script.path, framework.path, "repeat", String(mode)]).run()
    }

    /// Sets the Now Playing app's shuffle mode (1 off, 2 albums, 3 tracks).
    func setShuffle(mode: Int) {
        guard let script, let framework else { return }
        try? Self.perl([script.path, framework.path, "shuffle", String(mode)]).run()
    }

    private static func perl(_ arguments: [String], output: Any = FileHandle.nullDevice) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        return process
    }

    // MARK: - Stream

    private func launch() {
        guard wanted, process == nil, let script, let framework else { return }
        let pipe = Pipe()
        let process = Self.perl(["-e", Self.lifelineWrapper,
                                 script.path, framework.path, "stream", "--no-diff", "--no-artwork", "--debounce=200"],
                                output: pipe)
        process.standardInput = lifeline.input
        let started = Date()

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.queue.async { [weak self] in self?.consume(data) }
        }
        process.terminationHandler = { [weak self] _ in
            pipe.fileHandleForReading.readabilityHandler = nil
            self?.queue.async { [weak self] in
                guard let self else { return }
                self.process = nil
                self.hasReport = false
                guard self.wanted else { return }
                // A stream that dies right away won't work on this macOS.
                self.failures = Date().timeIntervalSince(started) < 10 ? self.failures + 1 : 0
                guard self.failures < 3 else {
                    PairfoilLog("[NowPlaying] The Now Playing reader keeps stopping; the phone will show controls only")
                    self.publish(nil)
                    return
                }
                self.queue.asyncAfter(deadline: .now() + 5) { self.launch() }
            }
        }

        do {
            try process.run()
            self.process = process
        } catch {
            PairfoilLog("[NowPlaying] Couldn't start the Now Playing reader: \(error.localizedDescription)")
        }
    }

    /// Runs the adapter as a child and waits on standard input. The adapter
    /// blocks in MediaRemote and never notices Pairfoil has gone, so this stops
    /// it on end of file, on terminate(), and exits when it does.
    private static let lifelineWrapper = #"""
    my $pid = fork() // exit 1;
    if ($pid == 0) { exec('/usr/bin/perl', @ARGV) or exit 1; }
    $SIG{TERM} = sub { kill 'TERM', $pid; exit 0 };
    $SIG{CHLD} = sub { exit 0 };
    1 while sysread(STDIN, my $byte, 1);
    kill 'TERM', $pid;
    exit 0;
    """#

    private func consume(_ data: Data) {
        guard !data.isEmpty else { return }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = object["payload"] as? [String: Any] else { continue }
            hasReport = true
            publish(Self.parse(payload))
        }
    }

    // Safe to share: it is never changed after it is made, and Foundation's
    // date formatters are thread-safe for reading.
    nonisolated(unsafe) private static let isoFormatter = ISO8601DateFormatter()

    static func parse(_ payload: [String: Any]) -> MacNowPlaying? {
        guard let title = payload["title"] as? String, !title.isEmpty else { return nil }
        let app = payload["parentApplicationBundleIdentifier"] as? String ?? payload["bundleIdentifier"] as? String ?? ""
        // Pairfoil itself shows the phone's track in Now Playing; that isn't
        // something this Mac is playing, and sending it back would loop.
        guard app != Bundle.main.bundleIdentifier else { return nil }
        var state = MacNowPlaying()
        state.title = title
        state.artist = payload["artist"] as? String ?? ""
        state.album = payload["album"] as? String ?? ""
        state.app = app
        state.isPlaying = payload["playing"] as? Bool ?? false
        state.duration = payload["duration"] as? Double ?? 0
        state.elapsed = payload["elapsedTime"] as? Double ?? 0
        if let rate = (payload["playbackRate"] as? NSNumber)?.doubleValue, rate > 0 { state.rate = rate }
        // Only apps that support them report these, in the numbering the
        // adapter's repeat and shuffle commands take.
        state.repeatMode = (payload["repeatMode"] as? NSNumber)?.intValue
        state.shuffleMode = (payload["shuffleMode"] as? NSNumber)?.intValue
        if let stamp = payload["timestamp"] as? String, let date = Self.isoFormatter.date(from: stamp) {
            state.timestamp = date
        }
        return state
    }

    private func publish(_ state: MacNowPlaying?) {
        var state = state
        let newTrack = state?.trackKey != current?.trackKey
        if !newTrack { state?.artworkURL = current?.artworkURL }
        // Paused reads as speed 0, which parse leaves at 1; the speed it was
        // playing at still holds for when it resumes.
        if !newTrack, state?.isPlaying == false, let rate = current?.rate { state?.rate = rate }
        guard Self.differs(state, from: current) else { return }
        current = state
        onChange?(state)
        if newTrack {
            artwork = nil
            if let state { fetchArtwork(for: state.trackKey) }
        }
    }

    /// Whether a report says something new. macOS repeats a playing track
    /// with only a new timestamp and the position that time implies; each
    /// such repeat used to go to the phone as a packet. A seek, or drift of
    /// more than 2 s, still counts.
    nonisolated static func differs(_ new: MacNowPlaying?, from old: MacNowPlaying?) -> Bool {
        guard let new, let old else { return new != old }
        var aligned = old
        aligned.timestamp = new.timestamp
        aligned.elapsed = new.elapsed
        guard aligned == new else { return true }
        let expected = old.elapsed + (old.isPlaying ? new.timestamp.timeIntervalSince(old.timestamp) * old.rate : 0)
        return abs(expected - new.elapsed) > 2
    }

    /// Artwork as a JPEG or PNG no bigger than 1024 px. Safari hands over TIFF
    /// (while calling it JPEG), which Android can't decode, so the phone
    /// showed no art for videos.
    nonisolated static func phoneReadable(_ data: Data) -> (Data, String)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String? else { return nil }
        let size = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]).map {
            max($0[kCGImagePropertyPixelWidth] as? Int ?? 0, $0[kCGImagePropertyPixelHeight] as? Int ?? 0)
        } ?? 0
        if size <= 1024 {
            if type == UTType.jpeg.identifier { return (data, "image/jpeg") }
            if type == UTType.png.identifier { return (data, "image/png") }
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1024,
            kCGImageSourceCreateThumbnailWithTransform: true
        ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return (output as Data, "image/jpeg")
    }

    /// Reads the artwork with a one-off `get`: the stream leaves it out, since
    /// it would repeat hundreds of kilobytes in every update.
    private func fetchArtwork(for trackKey: String) {
        guard let script, let framework else { return }
        DispatchQueue.global(qos: .utility).async {
            let pipe = Pipe()
            let process = Self.perl([script.path, framework.path, "get"], output: pipe)
            guard (try? process.run()) != nil else { return }
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard let payload = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
                  let base64 = payload["artworkData"] as? String,
                  let raw = Data(base64Encoded: base64), !raw.isEmpty,
                  let (data, _) = Self.phoneReadable(raw) else { return }
            self.queue.async {
                guard var state = self.current, state.trackKey == trackKey else { return }
                // A name that changes with the image, so the phone never shows
                // the previous track's art from its cache. KDE Connect on
                // Android only asks the computer for file: and kdeconnect: URLs.
                let url = "kdeconnect://artwork/\(data.hashValue.magnitude)"
                self.artwork = (url, data)
                state.artworkURL = url
                self.current = state
                self.onChange?(state)
            }
        }
    }
}

import SwiftUI

/// What's playing on the selected Fire TV, its controls, and real app icons.
/// All of it comes from the resident helper on the TV (FireTVHelper), on its own "data" lane
/// so it never slows down remote key presses.
extension HomeStore {
    enum MediaAction: String {
        case play, pause, next, previous, ff, rw, stop

        /// The key that does the same thing, for apps without a media session.
        var keyCode: Int {
            switch self {
            case .play: 126
            case .pause: 127
            case .next: 87
            case .previous: 88
            case .ff: 90
            case .rw: 89
            case .stop: 86
            }
        }
    }

    // MARK: Polling

    /// Runs for the life of the app: asks the TV what's playing every couple of seconds
    /// while Hearth is open and the TV is connected.
    func pollNowPlaying() async {
        guard !mediaPolling else { return }
        mediaPolling = true
        defer { mediaPolling = false }
        while !Task.isCancelled {
            var wait = 3.0
            if isActive, let tv = selectedTV, let ip = tvIP(tv), tvConnection(tv).isConnected {
                await fetchNowPlaying(ip)
                wait = showPlayer ? 1.5 : 2.5
            } else if nowPlaying != nil, selectedTV.map({ !tvConnection($0).isConnected }) ?? true {
                withAnimation(.snappy) { nowPlaying = nil }
            }
            try? await Task.sleep(for: .seconds(wait))
        }
    }

    func fetchNowPlaying(_ ip: String) async {
        guard Date() >= mediaHoldUntil else { return }
        guard let reply = await FireTVHelper.shared.request(ip, "media", marker: "HEARTH-MEDIA", lane: .data, timeout: 6) else { return }
        // A button press while this was in flight wins over the older answer.
        guard Date() >= mediaHoldUntil else { return }
        var np = NowPlaying.parse(reply)
        // 0 none, 1 stopped, 7 error: nothing worth showing.
        if let s = np?.state, s == 0 || s == 1 || s == 7 { np = nil }
        if (np == nil) != (nowPlaying == nil) || np?.title != nowPlaying?.title {
            withAnimation(.snappy) { nowPlaying = np }
        } else {
            nowPlaying = np
        }
        guard let np else { return }
        if np.artKey != nowPlayingArtKey {
            nowPlayingArtKey = np.artKey
            withAnimation(.easeInOut) { nowPlayingArt = nil }
            if appIcons[np.package] == nil, let tv = selectedTV {
                Task { await loadIcons(tv, [np.package]) }
            }
            if np.hasArt { await fetchArt(ip, key: np.artKey) }
        }
    }

    private func fetchArt(_ ip: String, key: String) async {
        guard let reply = await FireTVHelper.shared.request(ip, "art 600", marker: "HEARTH-ART", lane: .data, timeout: 12),
              let line = reply.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("HEARTH-ART ") }) else { return }
        let b64 = line.dropFirst("HEARTH-ART ".count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard b64 != "none", let data = Data(base64Encoded: b64), let image = UIImage(data: data),
              key == nowPlayingArtKey else { return }
        withAnimation(.easeInOut) { nowPlayingArt = image }
    }

    // MARK: Controls

    func togglePlayback() {
        media(nowPlaying?.isPlaying == true ? .pause : .play)
    }

    func media(_ action: MediaAction) {
        guard let tv = selectedTV, let ip = tvIP(tv) else { return }
        Haptics.tap()
        if let np = nowPlaying {
            switch action {
            case .play: nowPlaying = np.with(state: 3)
            case .pause: nowPlaying = np.with(state: 2)
            default: break
            }
        }
        mediaHoldUntil = Date().addingTimeInterval(2)
        Task {
            let reply = await FireTVHelper.shared.request(ip, "ctl \(action.rawValue)", marker: "HEARTH-CTL", lane: .data, timeout: 4)
            if reply?.contains("HEARTH-CTL ok") != true {
                enqueue(tv, "input keyevent \(action.keyCode)")
            }
            await refreshSoon(ip)
        }
    }

    func seek(to seconds: Double) {
        guard let ip = selectedTV.flatMap(tvIP), let np = nowPlaying, np.canSeek else { return }
        let target = min(max(0, seconds), np.duration)
        nowPlaying = np.with(position: target)
        mediaHoldUntil = Date().addingTimeInterval(2)
        Task {
            _ = await FireTVHelper.shared.request(ip, "ctl seek \(Int64(target * 1000))", marker: "HEARTH-CTL", lane: .data, timeout: 4)
            await refreshSoon(ip)
        }
    }

    /// Jumps by `delta` seconds when the app allows seeking, otherwise fast-forwards / rewinds.
    func skip(by delta: Double) {
        Haptics.tap()
        if let np = nowPlaying, np.canSeek {
            seek(to: np.position() + delta)
        } else {
            media(delta > 0 ? .ff : .rw)
        }
    }

    private func refreshSoon(_ ip: String) async {
        try? await Task.sleep(for: .milliseconds(900))
        mediaHoldUntil = .distantPast
        await fetchNowPlaying(ip)
    }

    // MARK: App icons

    private var iconFolder: URL {
        let dir = URL.applicationSupportDirectory.appending(path: "Hearth/AppIcons", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func appIcon(_ package: String) -> UIImage? { appIcons[package] }

    /// Shows saved icons at once, then asks the TV for the rest (a few at a time).
    /// `refresh` asks the TV again for every one of them.
    func loadIcons(_ tv: Device, _ packages: [String], refresh: Bool = false) async {
        guard let ip = tvIP(tv) else { return }
        let dir = iconFolder
        var missing: [String] = []
        for p in packages where refresh || appIcons[p] == nil {
            if !refresh, let image = UIImage(contentsOfFile: dir.appending(path: p + ".png").path(percentEncoded: false)) {
                appIcons[p] = image
            } else if !iconMisses.contains(p) || refresh {
                missing.append(p)
            }
        }
        var start = 0
        while start < missing.count {
            let chunk = missing[start..<min(start + 8, missing.count)]
            start += 8
            guard let reply = await FireTVHelper.shared.request(ip, "icons 144 " + chunk.joined(separator: " "),
                                                               marker: "HEARTH-ICONS-DONE", lane: .data, timeout: 30) else { return }
            for line in reply.split(whereSeparator: \.isNewline) where line.hasPrefix("HEARTH-ICON ") {
                let parts = line.split(separator: " ", maxSplits: 2)
                guard parts.count == 3 else { continue }
                let pkg = String(parts[1])
                let b64 = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
                guard b64 != "none", let data = Data(base64Encoded: b64), let image = UIImage(data: data) else {
                    iconMisses.insert(pkg)
                    continue
                }
                appIcons[pkg] = image
                try? data.write(to: dir.appending(path: pkg + ".png"))
            }
        }
    }
}

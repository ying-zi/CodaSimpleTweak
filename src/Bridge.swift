// Bridge — reads host (Coda) model state via Swift Mirror and
// calls host native functions. Source evidence (ying-zi/Coda main):
//   PlayerService.lyrics: ParsedLyrics?   (Core/Player/PlayerService.swift:254)
//   ParsedLyrics.lines: [LyricLine]       (Core/Models/LyricsParser.swift:39)
//   LyricLine { id, time, text, ... }     (LyricsParser.swift:11)
//   PlayerService.queue/shuffledQueue/playNextList/currentIndex/
//     currentTrack/shuffleEnabled         (PlayerService.swift:122-291)
//   Track { id, name, artists, ... }      (Core/Models/Track.swift:40)
// @Published wrappers are unwrapped by recursive Mirror search, so
// no field offsets are hardcoded.

import Foundation

// MARK: - Mirror helpers

private func childValue(_ value: Any, _ label: String) -> Any? {
    for child in Mirror(reflecting: value).children {
        if child.label == label || child.label == "_" + label {
            return child.value
        }
    }
    return nil
}

/// Depth-first search for a value whose Mirror satisfies `match`.
private func deepFind(_ value: Any, depth: Int = 0,
                      match: (Mirror) -> Bool) -> Any? {
    if depth > 6 { return nil }
    let mirror = Mirror(reflecting: value)
    if match(mirror) { return value }
    for child in mirror.children {
        if let found = deepFind(child.value, depth: depth + 1, match: match) {
            return found
        }
    }
    return nil
}

private func mirrorChildren(_ value: Any) -> [String: Any] {
    var out: [String: Any] = [:]
    for child in Mirror(reflecting: value).children {
        if let label = child.label { out[label] = child.value }
    }
    return out
}

/// Unwrap Optional / Published layers down to a struct with `label`.
private func structWithChild(_ value: Any, _ label: String) -> Any? {
    deepFind(value) { mirror in
        mirror.children.contains { $0.label == label }
    }
}

private func trackRow(_ track: Any) -> [String: Any]? {
    let fields = mirrorChildren(track)
    guard let id = fields["id"] as? Int,
          let name = fields["name"] as? String else { return nil }
    var artist = ""
    if let artists = fields["artists"] {
        let names = Mirror(reflecting: artists).children.compactMap {
            mirrorChildren($0.value)["name"] as? String
        }
        artist = names.joined(separator: " / ")
    }
    var pic = ""
    if let album = fields["album"],
       let url = mirrorChildren(album)["picUrl"] as? String {
        pic = url
    }
    return ["id": id, "name": name, "artist": artist, "pic": pic]
}

private func trackArray(_ value: Any?) -> [[String: Any]] {
    guard let value else { return [] }
    // The stored property may sit inside Published storage.
    let array = deepFind(value) { mirror in
        mirror.displayStyle == .collection &&
        mirror.children.contains {
            mirrorChildren($0.value)["id"] is Int &&
            mirrorChildren($0.value)["name"] is String
        }
    }
    guard let array else { return [] }
    return Mirror(reflecting: array).children.compactMap {
        trackRow($0.value)
    }
}

private func intValue(_ value: Any?) -> Int? {
    guard let value else { return nil }
    if let int = value as? Int { return int }
    let found = deepFind(value) { $0.subjectType == Int.self }
    return found as? Int
}

private func boolValue(_ value: Any?) -> Bool {
    guard let value else { return false }
    if let bool = value as? Bool { return bool }
    let found = deepFind(value) { $0.subjectType == Bool.self }
    return (found as? Bool) ?? false
}

// Explicit ObjC name: without it Swift exports
// _OBJC_CLASS_$__TtC6Bridge8YZBridge while ObjC references
// _OBJC_CLASS_$_YZBridge, an undefined flat-namespace symbol that
// made dlopen fail on v1.1.
@objc(YZBridge) final class YZBridge: NSObject {

    /// [[t: seconds, s: text, w: [[start, duration, text], ...]], ...]
    /// from PlayerService.lyrics. `w` carries LyricLine.words
    /// (per-word karaoke timings, LyricsParser.swift:23) when present.
    @objc static func lyricLines(_ service: AnyObject) -> [[String: Any]] {
        guard let stored = childValue(service, "lyrics"),
              let parsed = structWithChild(stored, "lines"),
              let lines = mirrorChildren(parsed)["lines"] else { return [] }
        var out: [[String: Any]] = []
        for element in Mirror(reflecting: lines).children {
            let fields = mirrorChildren(element.value)
            guard let time = fields["time"] as? Double,
                  let text = fields["text"] as? String,
                  !text.isEmpty else { continue }
            var words: [[Any]] = []
            if let rawWords = fields["words"] {
                let array = deepFind(rawWords) { $0.displayStyle == .collection }
                if let array {
                    for word in Mirror(reflecting: array).children {
                        let wf = mirrorChildren(word.value)
                        if let wt = wf["text"] as? String,
                           let start = wf["start"] as? Double,
                           let duration = wf["duration"] as? Double {
                            words.append([start, duration, wt])
                        }
                    }
                }
            }
            out.append(["t": time, "s": text, "w": words])
        }
        return out.sorted { ($0["t"] as? Double ?? 0) < ($1["t"] as? Double ?? 0) }
    }

    /// Live playback position from PlayerService.clock.progress
    /// (PlaybackClock, PlayerService.swift:83/220). The Now Playing
    /// elapsed value is a snapshot that does not advance on its own;
    /// using it froze lyric lookup near the song start (the
    /// 「暂无歌词」+ copyright-line preview). Includes the host
    /// lyrics timing offset (lyricsTimingSteps / 10).
    @objc static func playbackTime(_ service: AnyObject) -> Double {
        var progress: Double?
        if let clock = childValue(service, "clock") {
            progress = deepFind(clock) { $0.subjectType == Double.self } as? Double
        }
        if progress == nil, let stored = childValue(service, "progress") {
            progress = deepFind(stored) { $0.subjectType == Double.self } as? Double
        }
        let steps = intValue(childValue(service, "lyricsTimingSteps")) ?? 0
        return (progress ?? -1) + Double(steps) / 10.0
    }

    /// Host lyrics load state (PlayerService.swift:265/271):
    /// lyricsLoadFailed is set when a finished load found no
    /// lyrics; lyricsSourceLoading while a fetch is in flight.
    /// Lets the UI stay blank while loading and only show
    /// 「暂无歌词」once the host confirms there are none.
    @objc static func lyricsLoadState(_ service: AnyObject) -> [String: Any] {
        ["loading": boolValue(childValue(service, "lyricsSourceLoading")),
         "failed": boolValue(childValue(service, "lyricsLoadFailed"))]
    }

    /// Host native player page visibility
    /// (PlayerService.showNowPlaying, PlayerService.swift:281):
    /// the SwiftUI fullScreenCover behind the landscape chrome
    /// bar. Read so portrait restore can close it and hand over
    /// to the custom player instead of stacking under our bar.
    @objc static func nativePlayerShown(_ service: AnyObject) -> Bool {
        boolValue(childValue(service, "showNowPlaying"))
    }

    /// The host's own lyric clock object
    /// (PlayerService.lyricsCursor, LyricsCursor.swift): anchor +
    /// rate projection with slew-limited drift correction — the
    /// exact time the native karaoke view draws from. Reading
    /// the coarse published clock.progress instead quantized our
    /// wipe to the host's 200ms sampling steps.
    @objc static func lyricsCursor(_ service: AnyObject) -> AnyObject? {
        guard let stored = childValue(service, "lyricsCursor") else {
            return nil
        }
        let found = deepFind(stored) {
            String(describing: $0.subjectType).contains("LyricsCursor")
        }
        return found as AnyObject?
    }

    /// Rhythm band levels from the host AudioSpectrum
    /// (Core/Player/AudioSpectrum.swift): shared.store is a
    /// SpectrumStore whose `levels` pointer holds 10 band
    /// levels (4 track-list + 6 background), `liveFlag`
    /// marks samples arriving. Returns [live, bg0...bg5],
    /// [] when the shape is not recognised. The onset
    /// mailbox is deliberately not taken: takeOnsets() is
    /// destructive and belongs to the host fluid background.
    @objc static func rhythmLevels(_ spectrum: AnyObject) -> [Double] {
        guard let store = childValue(spectrum, "store"),
              let levelsAny = childValue(store, "levels"),
              let levels = levelsAny as? UnsafeMutablePointer<Float>
        else { return [] }
        var out: [Double] = [0]
        if let liveAny = childValue(store, "liveFlag"),
           let live = liveAny as? UnsafeMutablePointer<Int32> {
            out[0] = live.pointee != 0 ? 1 : 0
        }
        for i in 4..<10 {
            let v = Double(levels[i])
            out.append(v.isFinite ? min(max(v, 0), 1) : 0)
        }
        return out
    }

    @objc static func isPlaying(_ service: AnyObject) -> Bool {
        boolValue(childValue(service, "isPlaying"))
    }

    @objc static func currentTrackID(_ service: AnyObject) -> Int {
        guard let stored = childValue(service, "currentTrack"),
              let track = structWithChild(stored, "id"),
              let id = mirrorChildren(track)["id"] as? Int else { return 0 }
        return id
    }

    /// Upcoming rows: playNextList + active queue after currentIndex,
    /// matching PlayerService.upcomingTracks / jumpToUpcoming(at:).
    @objc static func upcomingRows(_ service: AnyObject) -> [[String: Any]] {
        let shuffle = boolValue(childValue(service, "shuffleEnabled"))
        let queue = trackArray(childValue(service,
            shuffle ? "shuffledQueue" : "queue"))
        let inserted = trackArray(childValue(service, "playNextList"))
        let index = intValue(childValue(service, "currentIndex")) ?? -1
        var rows = inserted
        if index + 1 < queue.count {
            // Native upcomingTracks caps the queue tail at 200.
            rows += Array(queue[(index + 1)...].prefix(200))
        }
        return rows
    }

    /// [previous, next] rows for swipe preview (empty dict when
    /// none).
    ///
    /// Next-track rule (user-observed): read the playlist once
    /// after each track starts/loads. If the queue still has a
    /// next track (playNextList head first, then queue after
    /// currentIndex), that is the next track to preload. Only
    /// when the queue has no next do we fall back to the host
    /// FM / daily-recommend upcoming logic (fmUpcoming, which
    /// PlayerService advanceFM pops) to learn what plays next.
    /// `nextSource` tags which branch supplied the row, for logs.
    @objc static func neighborRows(_ service: AnyObject) -> [[String: Any]] {
        let shuffle = boolValue(childValue(service, "shuffleEnabled"))
        let queue = trackArray(childValue(service,
            shuffle ? "shuffledQueue" : "queue"))
        let inserted = trackArray(childValue(service, "playNextList"))
        let index = intValue(childValue(service, "currentIndex")) ?? -1
        let prev: [String: Any] = index > 0 && index - 1 < queue.count
            ? queue[index - 1] : [:]
        var next: [String: Any] = [:]
        var source = "none"
        if let head = inserted.first {
            next = head; source = "playNext"
        } else if index + 1 < queue.count {
            next = queue[index + 1]; source = "queue"
        } else if let fm = trackArray(childValue(service,
                                                 "fmUpcoming")).first {
            next = fm; source = "fmUpcoming"
        }
        if !next.isEmpty { next["nextSource"] = source }
        return [prev, next]
    }

    /// Case name of an enum stored inside Published/Optional
    /// layers (Mirror labels enum children with the case name).
    private static func enumCase(_ value: Any?) -> String? {
        guard let value else { return nil }
        let found = deepFind(value) { mirror in
            mirror.displayStyle == .enum &&
            mirror.children.first?.label != nil
        }
        guard let found else { return nil }
        return Mirror(reflecting: found).children.first?.label
    }

    private static func trackCount(_ value: Any?) -> Int {
        guard let value else { return 0 }
        let array = deepFind(value) { mirror in
            mirror.displayStyle == .collection &&
            mirror.children.contains {
                mirrorChildren($0.value)["id"] is Int &&
                mirrorChildren($0.value)["name"] is String
            }
        }
        guard let array else { return 0 }
        return Mirror(reflecting: array).children.count
    }

    /// Host advance inputs (PlaybackAdvancePlan.next /
    /// previousIndex, Core/Player/PlaybackQueuePlan.swift):
    /// next exists via play-next list, queue, fmUpcoming, FM
    /// mode, a Qishui feed with more to load, or repeat-all
    /// wrapping to the first track. Only when none of those
    /// hold is the current track really the last one -- a
    /// daily-recommend/FM source with an empty queue next row
    /// still advances, so it must never read as "no next".
    @objc static func hasNoNextTrack(_ service: AnyObject) -> Bool {
        // Confirm-before-blocking: any unreadable state means
        // "unknown", and unknown always lets the swipe through.
        guard let index = intValue(childValue(service,
            "currentIndex")), index >= 0 else { return false }
        guard let repeatCase = enumCase(childValue(service,
            "repeatMode")) else { return false }
        let shuffle = boolValue(childValue(service, "shuffleEnabled"))
        let queueCount = trackCount(childValue(service,
            shuffle ? "shuffledQueue" : "queue"))
        if trackCount(childValue(service, "playNextList")) > 0 {
            return false
        }
        if index + 1 < queueCount { return false }
        if trackCount(childValue(service, "fmUpcoming")) > 0 {
            return false
        }
        if boolValue(childValue(service, "isFMMode")) { return false }
        if let source = childValue(service, "source") {
            let hasMore = deepFind(source) { mirror in
                mirror.children.contains { $0.label == "hasMore" }
            }.flatMap { found in
                Mirror(reflecting: found).children.first {
                    $0.label == "hasMore"
                }?.value as? Bool
            }
            if hasMore == true { return false }
            // Qishui feed whose hasMore could not be read:
            // unknown, let it through.
            if hasMore == nil,
               enumCase(source) == "qishuiFeed" {
                return false
            }
        }
        if repeatCase == "all", queueCount > 1 {
            return false
        }
        return queueCount > 0
    }

    /// Previous mirrors previousIndex: FM never goes back;
    /// at the queue start only repeat-all wraps (queue > 1).
    @objc static func hasNoPreviousTrack(_ service: AnyObject) -> Bool {
        if boolValue(childValue(service, "isFMMode")) { return true }
        guard let index = intValue(childValue(service,
            "currentIndex")), index >= 0 else { return false }
        guard let repeatCase = enumCase(childValue(service,
            "repeatMode")) else { return false }
        let shuffle = boolValue(childValue(service, "shuffleEnabled"))
        let queueCount = trackCount(childValue(service,
            shuffle ? "shuffledQueue" : "queue"))
        if index > 0 { return false }
        if repeatCase == "all", queueCount > 1 {
            return false
        }
        return queueCount > 0
    }
}

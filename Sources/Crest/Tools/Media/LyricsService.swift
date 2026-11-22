import Foundation
import SwiftUI

struct LyricLine: Identifiable, Equatable {
    let id: Int
    let time: Double
    let text: String
}

enum LyricsState: Equatable {
    case idle
    case loading
    case synced([LyricLine])
    case plain(String)
    case instrumental
    case notFound
    case failed
}

/// Fetches lyrics from LRCLIB (https://lrclib.net), caching per track.
final class LyricsService: ObservableObject {
    static let shared = LyricsService()

    @Published private(set) var state: LyricsState = .idle
    @Published private(set) var trackKey: String?

    private var cache: [String: LyricsState] = [:]
    private var task: URLSessionDataTask?

    private struct Item: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?
    }

    private static func key(_ t: NowPlayingTrack) -> String { "\(t.artist)|\(t.title)" }

    /// Loads lyrics for the track unless they are already loaded or loading.
    func load(for t: NowPlayingTrack, force: Bool = false) {
        let key = Self.key(t)
        if !force, key == trackKey, state != .idle, state != .failed { return }
        trackKey = key
        task?.cancel()
        if !force, let hit = cache[key] { state = hit; return }
        state = .loading

        var c = URLComponents(string: "https://lrclib.net/api/get")!
        c.queryItems = [
            .init(name: "artist_name", value: t.artist),
            .init(name: "track_name", value: t.title),
            .init(name: "album_name", value: t.album),
        ]
        if t.duration > 0 { c.queryItems?.append(.init(name: "duration", value: String(Int(t.duration.rounded())))) }
        request(c.url!) { [weak self] item, status in
            guard let self else { return }
            if let item, let result = Self.state(from: item) {
                self.finish(result, key: key)
            } else if status == nil {
                self.finish(.failed, key: key, cacheIt: false)
            } else {
                DispatchQueue.main.async { self.search(t, key: key) }
            }
        }
    }

    /// Fuzzy fallback when the exact lookup misses (album or duration mismatch).
    private func search(_ t: NowPlayingTrack, key: String) {
        var c = URLComponents(string: "https://lrclib.net/api/search")!
        c.queryItems = [
            .init(name: "track_name", value: Self.cleanTitle(t.title)),
            .init(name: "artist_name", value: t.artist),
        ]
        guard let url = c.url else { finish(.notFound, key: key); return }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.setValue("Crest (macOS notch app)", forHTTPHeaderField: "User-Agent")
        task = URLSession.shared.dataTask(with: req) { [weak self] data, _, error in
            guard let self else { return }
            if (error as? URLError)?.code == .cancelled { return }
            guard let data, let items = try? JSONDecoder().decode([Item].self, from: data) else {
                self.finish(error == nil ? .notFound : .failed, key: key, cacheIt: error == nil)
                return
            }
            let ranked = items.sorted { a, b in
                let da = abs((a.duration ?? 0) - t.duration), db = abs((b.duration ?? 0) - t.duration)
                let sa = a.syncedLyrics?.isEmpty == false, sb = b.syncedLyrics?.isEmpty == false
                if sa != sb { return sa && da < 8 }
                return da < db
            }
            let match = ranked.first { t.duration <= 0 || abs(($0.duration ?? t.duration) - t.duration) < 15 }
            self.finish(match.flatMap(Self.state(from:)) ?? .notFound, key: key)
        }
        task?.resume()
    }

    private func request(_ url: URL, done: @escaping (Item?, Int?) -> Void) {
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.setValue("Crest (macOS notch app)", forHTTPHeaderField: "User-Agent")
        task = URLSession.shared.dataTask(with: req) { data, resp, error in
            if (error as? URLError)?.code == .cancelled { return }
            let status = (resp as? HTTPURLResponse)?.statusCode
            let item = data.flatMap { try? JSONDecoder().decode(Item.self, from: $0) }
            done(status == 200 ? item : nil, status)
        }
        task?.resume()
    }

    private func finish(_ s: LyricsState, key: String, cacheIt: Bool = true) {
        DispatchQueue.main.async {
            if cacheIt { self.cache[key] = s }
            guard self.trackKey == key else { return }
            withAnimation(.easeOut(duration: 0.2)) { self.state = s }
        }
    }

    private static func state(from item: Item) -> LyricsState? {
        if item.instrumental == true { return .instrumental }
        if let synced = item.syncedLyrics, !synced.isEmpty {
            let lines = parseLRC(synced)
            if !lines.isEmpty { return .synced(lines) }
        }
        if let plain = item.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
            return .plain(plain)
        }
        return nil
    }

    /// Parses "[mm:ss.xx] text" lines (multiple timestamps per line supported).
    static func parseLRC(_ lrc: String) -> [LyricLine] {
        var out: [(Double, String)] = []
        let regex = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#)
        for raw in lrc.components(separatedBy: .newlines) {
            let ns = raw as NSString
            let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let text = ns.substring(from: last.range.location + last.range.length).trimmingCharacters(in: .whitespaces)
            for m in matches {
                let min = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let sec = Double(ns.substring(with: m.range(at: 2)).replacingOccurrences(of: ":", with: ".")) ?? 0
                out.append((min * 60 + sec, text))
            }
        }
        return out.sorted { $0.0 < $1.0 }.enumerated().map { LyricLine(id: $0.offset, time: $0.element.0, text: $0.element.1) }
    }

    /// Drops " - Remastered 2011", "(feat. X)" etc. for the fuzzy search.
    private static func cleanTitle(_ s: String) -> String {
        var t = s
        if let r = t.range(of: " - ") { t = String(t[..<r.lowerBound]) }
        if let r = t.range(of: #"\s*[\(\[](feat|with|ft)\.?.*[\)\]]"#, options: [.regularExpression, .caseInsensitive]) {
            t.removeSubrange(r)
        }
        return t.trimmingCharacters(in: .whitespaces)
    }
}

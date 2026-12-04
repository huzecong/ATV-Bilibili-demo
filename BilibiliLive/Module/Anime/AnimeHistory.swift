//
//  AnimeHistory.swift
//  BilibiliLive
//

import AVKit
import Foundation

/// What has been watched and what is hidden, by show key. Episodes are only tracked for shows that have been watched.
enum AnimeHistory {
    struct Record: Codable {
        var watched = Set<Int>()
        var latest = 0

        var lastWatched: Int { watched.max() ?? 0 }
        var unwatchedCount: Int { max(latest - lastWatched, 0) }
    }

    static let didChange = Notification.Name("AnimeHistory.didChange")

    @UserDefaultCodable("Anime.history", defaultValue: [:])
    private static var records: [String: Record]

    /// Titles of hidden shows, by key.
    @UserDefaultCodable("Anime.hidden", defaultValue: [:])
    private(set) static var hidden: [String: String]

    static func hide(_ show: AnimeShow) {
        hidden[show.key] = show.title
    }

    static func unhide(key: String) {
        hidden[key] = nil
    }

    static func record(key: String) -> Record? {
        return records[key]
    }

    static func markWatched(key: String, episode: Int, latest: Int) {
        var record = records[key] ?? Record()
        record.watched.insert(episode)
        record.latest = max(latest, episode)
        save(record, key: key)
    }

    static func updateLatest(key: String, latest: Int) {
        guard var record = records[key], record.latest != latest else { return }
        record.latest = latest
        save(record, key: key)
    }

    private static func save(_ record: Record, key: String) {
        records[key] = record
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// Calls `onWatched` once playback gets close enough to the end to count as watched.
class AnimeWatchPlugin: NSObject, CommonPlayerPlugin {
    private static let watchedFraction = 0.8

    private let onWatched: () -> Void
    private var observation: (player: AVPlayer, token: Any)?
    private var reported = false

    init(onWatched: @escaping () -> Void) {
        self.onWatched = onWatched
    }

    func playerDidChange(player: AVPlayer) {
        stopObserving()
        let token = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 1), queue: .main) { [weak self, weak player] time in
            guard let self, !reported,
                  let duration = player?.currentItem?.duration.seconds, duration.isFinite, duration > 0,
                  time.seconds >= duration * Self.watchedFraction
            else { return }
            reported = true
            onWatched()
        }
        observation = (player, token)
    }

    func playerDidCleanUp(player: AVPlayer) {
        stopObserving()
    }

    private func stopObserving() {
        guard let observation else { return }
        observation.player.removeTimeObserver(observation.token)
        self.observation = nil
    }
}

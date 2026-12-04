//
//  AnimeAdStripper.swift
//  BilibiliLive
//

import Foundation

/// Removes ads spliced into an HLS media playlist. They sit between discontinuity tags
/// and their segments live in a different directory from the episode's own.
enum AnimeAdStripper {
    private static let maxAdDuration = 60.0

    private struct Block {
        var lines = [String]()
        var directories = Set<URL>()
        var duration = 0.0
    }

    /// Returns the playlist without its ads and with absolute URLs, or nil if it should be played as is.
    static func strip(playlist: String, url: URL) -> String? {
        var header = [String]()
        var blocks = [Block()]
        var durations = [URL: Double]()
        var segmentDuration = 0.0
        var inHeader = true
        var ended = false

        for line in playlist.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.isEmpty { continue }
            if line.hasPrefix("#EXT-X-KEY"), !line.contains("METHOD=NONE"), !line.contains("IV=") {
                // The IV is then the segment's sequence number, which removing segments would shift.
                return nil
            }
            if line == "#EXT-X-DISCONTINUITY" {
                inHeader = false
                blocks.append(Block())
            } else if line == "#EXT-X-ENDLIST" {
                ended = true
            } else if line.hasPrefix("#EXTINF:") {
                inHeader = false
                segmentDuration = Double(line.dropFirst("#EXTINF:".count).prefix { $0 != "," }) ?? 0
                blocks[blocks.count - 1].lines.append(line)
            } else if line.hasPrefix("#") {
                let tag = absolutingURIAttribute(of: line, relativeTo: url)
                if inHeader {
                    header.append(tag)
                } else {
                    blocks[blocks.count - 1].lines.append(tag)
                }
            } else {
                guard let segment = URL(string: line, relativeTo: url)?.absoluteURL else { return nil }
                let directory = segment.deletingLastPathComponent()
                blocks[blocks.count - 1].lines.append(segment.absoluteString)
                blocks[blocks.count - 1].directories.insert(directory)
                blocks[blocks.count - 1].duration += segmentDuration
                durations[directory, default: 0] += segmentDuration
            }
        }

        // Live and master playlists are left alone.
        guard ended, let main = durations.max(by: { $0.value < $1.value })?.key else { return nil }
        let segmented = blocks.filter { !$0.directories.isEmpty }
        let kept = segmented.filter { $0.directories.contains(main) || $0.duration > maxAdDuration }
        guard kept.count < segmented.count else { return nil }

        let body = kept.map { $0.lines.joined(separator: "\n") }.joined(separator: "\n#EXT-X-DISCONTINUITY\n")
        return (header + [body, "#EXT-X-ENDLIST", ""]).joined(separator: "\n")
    }

    private static func absolutingURIAttribute(of tag: String, relativeTo url: URL) -> String {
        guard let start = tag.range(of: "URI=\""),
              let end = tag.range(of: "\"", range: start.upperBound..<tag.endIndex),
              let absolute = URL(string: String(tag[start.upperBound..<end.lowerBound]), relativeTo: url)
        else { return tag }
        return tag.replacingCharacters(in: start.upperBound..<end.lowerBound, with: absolute.absoluteString)
    }
}

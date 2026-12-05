//
//  AnimeCatalog.swift
//  BilibiliLive
//

import Foundation

/// One entry on the site's list pages.
struct AnimeEntry: Codable {
    let id: Int
    let title: String
    let pic: URL?
}

/// A show as the app presents it. The site often has several entries for one show, each with different 线路.
struct AnimeShow: DisplayData {
    let key: String
    let title: String
    let pic: URL?
    /// The ids of all its entries.
    var ids: [Int]
    /// The earliest year any of them is listed under.
    var firstYear: Int
    /// The month its season began in that year, where it can be told.
    var startMonth: Int?

    /// The line under the title shows watch progress.
    var ownerName: String {
        // A blank rather than empty line keeps all cards the same height.
        guard let record = AnimeHistory.record(key: key) else { return " " }
        let progress = "看到第\(record.lastWatched)集"
        return record.unwatchedCount > 0 ? "\(progress) · 更新到第\(record.latest)集" : "\(progress) · 已看到最新"
    }

    /// When the show started goes on the poster, with a badge for unwatched episodes.
    var overlay: DisplayOverlay? {
        let start = startMonth.map { "\(firstYear)年\($0)月" } ?? "\(firstYear)年"
        let unwatched = AnimeHistory.record(key: key)?.unwatchedCount ?? 0
        return DisplayOverlay(leftItems: [.init(icon: nil, text: start)],
                              badge: unwatched > 0 ? .init(text: "\(unwatched)集未看") : nil)
    }

    // The card stays the same item when another entry for the show turns up.
    static func == (lhs: AnimeShow, rhs: AnimeShow) -> Bool {
        return lhs.key == rhs.key
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(key)
    }
}

/// A year's entries, cached on disk so that most visits only need its first list page.
struct AnimeCatalog: Codable {
    private static let fullScanInterval: TimeInterval = 7 * 24 * 60 * 60

    let year: Int
    /// Most recently updated first, as the site lists them.
    let entries: [AnimeEntry]
    /// When every page was last read; nil if that has never finished.
    let scannedAt: Date?

    /// Groups entries into shows, in the order of `catalogs`, which should be newest year first.
    static func shows(in catalogs: [AnimeCatalog]) -> [AnimeShow] {
        var shows = [AnimeShow]()
        var latestWithTitle = [String: Int]()
        for catalog in catalogs {
            for entry in catalog.entries {
                let title = key(title: entry.title)
                let month = startMonth(poster: entry.pic, year: catalog.year)
                // The same title years apart is more likely a remake than another copy.
                if let index = latestWithTitle[title], shows[index].firstYear - catalog.year <= 1 {
                    shows[index].ids.append(entry.id)
                    if catalog.year < shows[index].firstYear {
                        shows[index].firstYear = catalog.year
                        shows[index].startMonth = month
                    } else if let month {
                        shows[index].startMonth = min(month, shows[index].startMonth ?? month)
                    }
                } else {
                    let key = latestWithTitle[title] == nil ? title : "\(title)@\(catalog.year)"
                    latestWithTitle[title] = shows.count
                    shows.append(AnimeShow(key: key, title: entry.title, pic: entry.pic, ids: [entry.id], firstYear: catalog.year, startMonth: month))
                }
            }
        }
        return shows
    }

    /// The site gives only a year, but posters sit in folders named by upload date, like "20261006-1",
    /// and most are uploaded as their season (January, April, July or October) begins.
    /// Posters of 2022 and before were bulk-imported later, so this says nothing about those years.
    static func startMonth(poster: URL?, year: Int) -> Int? {
        guard year >= 2023,
              let folder = poster?.deletingLastPathComponent().lastPathComponent,
              let date = Int(folder.prefix { $0 != "-" }), date > 20_000_000
        else { return nil }
        // The second month of a quarter counts toward it, and the third toward the next.
        var uploadYear = date / 10000
        var season = date / 100 % 100 / 3 * 3 + 1
        if season > 12 {
            uploadYear += 1
            season = 1
        }
        // A poster from another year was added too early or late to tell anything.
        return uploadYear == year ? season : nil
    }

    /// Entries for the same show differ in punctuation and spacing, so titles are compared without those.
    static func key(title: String) -> String {
        let scalars = title.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
        return scalars.isEmpty ? title : String(scalars)
    }

    private static func file(year: Int) -> URL {
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("anime-catalog-\(year).json")
    }

    static func cached(year: Int) -> AnimeCatalog? {
        guard let data = try? Data(contentsOf: file(year: year)) else { return nil }
        return try? JSONDecoder().decode(AnimeCatalog.self, from: data)
    }

    func save() {
        try? JSONEncoder().encode(self).write(to: Self.file(year: year), options: .atomic)
    }

    /// Reads list pages until reaching one with nothing new, or all of them on the first scan and then weekly.
    /// `onPartial` reports each page of a first scan, which takes a while.
    @MainActor
    static func updated(from old: AnimeCatalog?, year: Int, onPartial: (AnimeCatalog) -> Void) async throws -> AnimeCatalog {
        let isFullScan = (old?.scannedAt).map { -$0.timeIntervalSinceNow > fullScanInterval } ?? true
        let known = Set(old?.entries.map(\.id) ?? [])
        var fetched = [AnimeEntry]()
        var seen = Set<Int>()
        var unfetched: [AnimeEntry] {
            return old?.entries.filter { !seen.contains($0.id) } ?? []
        }

        // The page limit only guards against a site that never returns an empty one.
        for page in 1...100 {
            let entries = try await AnimeSite.entries(year: year, page: page)
            let new = entries.filter { seen.insert($0.id).inserted }
            if new.isEmpty { break }
            fetched += new
            if !isFullScan, entries.allSatisfy({ known.contains($0.id) }) { break }
            if old?.scannedAt == nil {
                onPartial(AnimeCatalog(year: year, entries: fetched + unfetched, scannedAt: nil))
            }
        }

        // A full scan drops whatever the site no longer lists.
        if isFullScan {
            return AnimeCatalog(year: year, entries: fetched, scannedAt: Date())
        }
        return AnimeCatalog(year: year, entries: fetched + unfetched, scannedAt: old?.scannedAt)
    }
}

//
//  AnimeSite.swift
//  BilibiliLive
//

import Alamofire
import Foundation
import Fuzi
import SwiftyJSON

struct AnimeEpisode: Hashable {
    let title: String
    let path: String
    let number: Int
}

struct AnimeSource {
    let title: String
    let episodes: [AnimeEpisode]

    var latestEpisode: Int {
        return episodes.map(\.number).max() ?? 0
    }
}

extension [AnimeSource] {
    /// The 线路 to open: of those that played reliably when tried, the one furthest along.
    /// Failing those, 5线 (which has a banner in the picture), then whatever is first.
    var preferredIndex: Int {
        let reliable = ["线路1", "线路8", "线路12", "线路6"].compactMap { title in firstIndex { $0.title == title } }
        guard var best = reliable.first else { return firstIndex { $0.title == "5线" } ?? 0 }
        for index in reliable where self[index].latestEpisode > self[best].latestEpisode {
            best = index
        }
        return best
    }

    /// Counted on the preferred 线路. Others can list episodes that don't play.
    var latestEpisode: Int {
        return isEmpty ? 0 : self[preferredIndex].latestEpisode
    }
}

enum AnimeSiteError: LocalizedError {
    case noContent
    case noVideo

    var errorDescription: String? {
        switch self {
        case .noContent: return "页面上没有找到内容，网站结构可能已经改变"
        case .noVideo: return "没有找到可播放的视频地址，请换一条线路试试"
        }
    }
}

/// Scrapes a MacCMS site, whose JSON list API is disabled.
enum AnimeSite {
    private static let baseURL = URL(string: "https://www.yinghuazz.com")!

    static func entries(year: Int, page: Int) async throws -> [AnimeEntry] {
        let doc = try await document(path: "/index.php/vod/show/id/20/page/\(page)/year/\(year).html")
        return doc.xpath("//div[contains(@class,'stui-vodlist__box')]").compactMap { box in
            guard let link = box.firstChild(xpath: "./a[contains(@class,'stui-vodlist__thumb')]"),
                  let href = link["href"], href.contains("/vod/detail/id/"),
                  let id = Int(URL(fileURLWithPath: href).deletingPathExtension().lastPathComponent),
                  let title = link["title"]
            else { return nil }
            // Apostrophes are escaped twice.
            return AnimeEntry(id: id,
                              title: title.replacingOccurrences(of: "&#039;", with: "'"),
                              pic: link["data-original"].flatMap { URL(string: $0, relativeTo: baseURL)?.absoluteURL })
        }
    }

    /// The 线路 of all of a show's entries combined.
    static func sources(showIDs: [Int]) async throws -> [AnimeSource] {
        let results = await withTaskGroup(of: (Int, Result<[AnimeSource], Error>).self) { group in
            for (index, id) in showIDs.enumerated() {
                group.addTask {
                    do {
                        return try (index, .success(await sources(showID: id)))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            return await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.map(\.1)
        }
        // One entry failing to load is fine as long as another does.
        var byTitle = [String: AnimeSource]()
        for source in results.flatMap({ (try? $0.get()) ?? [] }) where source.latestEpisode > byTitle[source.title]?.latestEpisode ?? -1 {
            byTitle[source.title] = source
        }
        guard !byTitle.isEmpty else {
            _ = try results.first?.get()
            throw AnimeSiteError.noContent
        }
        // By the number in "线路8" or "5线".
        return byTitle.values.sorted {
            (Int($0.title.filter(\.isNumber)) ?? .max, $0.title) < (Int($1.title.filter(\.isNumber)) ?? .max, $1.title)
        }
    }

    private static func sources(showID: Int) async throws -> [AnimeSource] {
        let doc = try await document(path: "/index.php/vod/detail/id/\(showID).html")
        let sources: [AnimeSource] = doc.xpath("//ul[contains(@class,'stui-content__playlist')]").compactMap { list in
            let links = list.xpath(".//a").filter { $0["href"]?.contains("/vod/play/id/") == true }
            let episodes = links.enumerated().map { index, link in
                let title = link.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                return AnimeEpisode(title: title, path: link["href"] ?? "", number: episodeNumber(title: title, index: index))
            }
            guard !episodes.isEmpty else { return nil }
            let title = list.firstChild(xpath: "./ancestor::div[contains(@class,'stui-pannel-box')][1]//h3")?.stringValue
            return AnimeSource(title: title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "线路", episodes: episodes)
        }
        guard !sources.isEmpty else { throw AnimeSiteError.noContent }
        return sources
    }

    /// The number in titles like "第01集", so that sources which pad differently agree.
    private static func episodeNumber(title: String, index: Int) -> Int {
        // For a combined "第01-02集" this is the last one.
        guard let match = title.range(of: #"\d+(?=(\.\d+)?\s*[集话話])"#, options: .regularExpression),
              let number = Int(title[match])
        else { return Int(title) ?? index + 1 }
        return number
    }

    static func videoURL(episode: AnimeEpisode) async throws -> String {
        let html = try await html(path: episode.path)
        guard let start = html.range(of: "var player_aaaa="),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex)
        else { throw AnimeSiteError.noVideo }
        let player = JSON(parseJSON: String(html[start.upperBound..<end.lowerBound]))
        // A non-zero "encrypt" means the url is obfuscated, which we don't decode.
        guard player["encrypt"].intValue == 0,
              let url = URL(string: player["url"].stringValue),
              url.scheme == "http" || url.scheme == "https"
        else { throw AnimeSiteError.noVideo }
        return url.absoluteString
    }

    private static func html(path: String) async throws -> String {
        guard let url = URL(string: path, relativeTo: baseURL) else { throw AnimeSiteError.noContent }
        return try await AF.request(url, headers: [.userAgent(Keys.userAgent)])
            .validate()
            .serializingString()
            .value
    }

    private static func document(path: String) async throws -> HTMLDocument {
        return try await HTMLDocument(string: html(path: path))
    }
}

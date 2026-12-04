//
//  AnimeAdSkipper.swift
//  BilibiliLive
//

import Alamofire
import AVFoundation

/// Hands AVPlayer an ad-free copy of a playlist, through a custom URL scheme.
class AnimeAdSkipper: NSObject, AVAssetResourceLoaderDelegate {
    static let playlistURL = "anime-playlist://filtered.m3u8"

    private let playlist: Data

    private init(playlist: String) {
        self.playlist = Data(playlist.utf8)
    }

    /// Returns nil if there is nothing to skip, or the playlist can't be fetched here;
    /// the original URL should then be played directly.
    static func load(url: String) async -> AnimeAdSkipper? {
        guard var (text, base) = await fetch(url) else { return nil }
        // Follow a master playlist only when it has a single variant, so no quality choice is lost.
        if text.contains("#EXT-X-STREAM-INF") {
            let variants = text.components(separatedBy: .newlines).filter { !$0.isEmpty && !$0.hasPrefix("#") }
            guard variants.count == 1,
                  let variant = URL(string: variants[0], relativeTo: base),
                  let media = await fetch(variant.absoluteString)
            else { return nil }
            (text, base) = media
        }
        guard let stripped = AnimeAdStripper.strip(playlist: text, url: base) else { return nil }
        return AnimeAdSkipper(playlist: stripped)
    }

    private static func fetch(_ url: String) async -> (String, URL)? {
        let response = await AF.request(url, headers: [.userAgent(Keys.userAgent)], requestModifier: { $0.timeoutInterval = 10 })
            .validate()
            .serializingString()
            .response
        guard let text = response.value, text.hasPrefix("#EXTM3U"), let base = response.response?.url else { return nil }
        return (text, base)
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard loadingRequest.request.url?.absoluteString == Self.playlistURL else { return false }
        loadingRequest.contentInformationRequest?.contentType = "public.m3u-playlist"
        loadingRequest.contentInformationRequest?.contentLength = Int64(playlist.count)
        loadingRequest.contentInformationRequest?.isByteRangeAccessSupported = false
        loadingRequest.dataRequest?.respond(with: playlist)
        loadingRequest.finishLoading()
        return true
    }
}

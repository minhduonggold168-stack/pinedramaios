import Foundation

struct ResolvedYouTubeStream: Sendable {
    enum StreamKind: String, Sendable {
        case hls
        case progressiveMP4
    }

    let url: URL
    let kind: StreamKind
    let sourceLabel: String
    let durationHint: Double?
}

private actor YouTubeStreamCache {
    struct Entry {
        let stream: ResolvedYouTubeStream
        let expiresAt: Date
    }

    private var entries: [String: Entry] = [:]

    func get(videoID: String) -> ResolvedYouTubeStream? {
        guard let entry = entries[videoID] else { return nil }
        if Date() < entry.expiresAt {
            return entry.stream
        }
        entries.removeValue(forKey: videoID)
        return nil
    }

    func set(videoID: String, stream: ResolvedYouTubeStream, ttlSeconds: TimeInterval = 900) {
        if entries.count > 60 {
            let now = Date()
            entries = entries.filter { $0.value.expiresAt > now }
        }
        entries[videoID] = Entry(
            stream: stream,
            expiresAt: Date().addingTimeInterval(ttlSeconds)
        )
    }

    func remove(videoID: String) {
        entries.removeValue(forKey: videoID)
    }
}

enum YouTubeStreamExtractor {
    private static let cache = YouTubeStreamCache()

    private static let iosInnerTubeUserAgent =
        "com.google.ios.youtube/20.22.1 (iPhone16,2; U; CPU iOS 18_4 like Mac OS X;)"

    private static let androidVRUserAgent =
        "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"

    static func invalidateCache(for videoID: String) async {
        await cache.remove(videoID: videoID)
    }

    static func resolveStream(videoID: String, vaultOrigin: URL?) async -> ResolvedYouTubeStream? {
        guard YouTubeService.isValidVideoID(videoID) else { return nil }

        if let cached = await cache.get(videoID: videoID) {
            return cached
        }

        if let vaultOrigin,
           let vaultResolved = await fetchFromVaultResolver(videoID: videoID, origin: vaultOrigin) {
            await cache.set(videoID: videoID, stream: vaultResolved)
            return vaultResolved
        }

        if let innerTubeStream = await fetchFromInnerTubeIOS(videoID: videoID) {
            await cache.set(videoID: videoID, stream: innerTubeStream)
            return innerTubeStream
        }

        if let androidVRStream = await fetchFromInnerTubeAndroidVR(videoID: videoID) {
            await cache.set(videoID: videoID, stream: androidVRStream)
            return androidVRStream
        }

        if let pipedStream = await fetchFromPiped(videoID: videoID) {
            await cache.set(videoID: videoID, stream: pipedStream)
            return pipedStream
        }

        return nil
    }

    private static func fetchFromVaultResolver(videoID: String, origin: URL) async -> ResolvedYouTubeStream? {
        var components = URLComponents(
            url: origin.appendingPathComponent("api/youtube/resolve"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "v", value: videoID)]
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2.5)
        request.httpMethod = "GET"

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }

            let durationHint = (json["duration"] as? NSNumber)?.doubleValue
            if let hls = safeHTTPSURL(json["hlsUrl"] as? String ?? json["hlsManifestUrl"] as? String) {
                return ResolvedYouTubeStream(
                    url: hls,
                    kind: .hls,
                    sourceLabel: "PineVault Resolver",
                    durationHint: durationHint
                )
            }
            if let mp4 = safeHTTPSURL(json["streamUrl"] as? String ?? json["url"] as? String) {
                return ResolvedYouTubeStream(
                    url: mp4,
                    kind: .progressiveMP4,
                    sourceLabel: "PineVault Resolver",
                    durationHint: durationHint
                )
            }
        } catch {
            return nil
        }
        return nil
    }

    private static func fetchFromInnerTubeIOS(videoID: String) async -> ResolvedYouTubeStream? {
        guard let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            return nil
        }

        let payload: [String: Any] = [
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "context": [
                "client": [
                    "clientName": "IOS",
                    "clientVersion": "20.22.1",
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "osName": "iPhone",
                    "osVersion": "18.4.0.22E240",
                    "hl": "vi",
                    "gl": "VN"
                ]
            ]
        ]

        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else {
            return nil
        }

        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5.0)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(iosInnerTubeUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("5", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue("20.22.1", forHTTPHeaderField: "X-YouTube-Client-Version")

        return await parseInnerTubePlayerResponse(request: request)
    }

    private static func fetchFromInnerTubeAndroidVR(videoID: String) async -> ResolvedYouTubeStream? {
        guard let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            return nil
        }

        let payload: [String: Any] = [
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "context": [
                "client": [
                    "clientName": "ANDROID_VR",
                    "clientVersion": "1.60.19",
                    "deviceMake": "Oculus",
                    "deviceModel": "Quest 3",
                    "osName": "Android",
                    "osVersion": "12L",
                    "androidSdkVersion": 32,
                    "hl": "vi",
                    "gl": "VN"
                ]
            ]
        ]

        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else {
            return nil
        }

        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4.5)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(androidVRUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("28", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue("1.60.19", forHTTPHeaderField: "X-YouTube-Client-Version")

        return await parseInnerTubePlayerResponse(request: request)
    }

    private static func parseInnerTubePlayerResponse(request: URLRequest) async -> ResolvedYouTubeStream? {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }

            let playability = root["playabilityStatus"] as? [String: Any]
            let status = (playability?["status"] as? String)?.uppercased()
            guard status == "OK" else {
                return nil
            }

            var durationHint: Double?
            if let details = root["videoDetails"] as? [String: Any],
               let rawLen = details["lengthSeconds"] as? String,
               let parsedLen = Double(rawLen), parsedLen > 0 {
                durationHint = parsedLen
            }

            guard let streamingData = root["streamingData"] as? [String: Any] else {
                return nil
            }

            if let hlsURL = safeHTTPSURL(streamingData["hlsManifestUrl"] as? String) {
                return ResolvedYouTubeStream(
                    url: hlsURL,
                    kind: .hls,
                    sourceLabel: "AVPlayer HLS",
                    durationHint: durationHint
                )
            }

            if let formats = streamingData["formats"] as? [[String: Any]] {
                let candidates: [(height: Int, url: URL)] = formats.compactMap { fmt in
                    guard let mime = (fmt["mimeType"] as? String)?.lowercased(),
                          mime.contains("video/mp4"),
                          let url = safeHTTPSURL(fmt["url"] as? String) else {
                        return nil
                    }
                    let height = (fmt["height"] as? NSNumber)?.intValue ?? 0
                    return (height, url)
                }
                if let best = candidates.max(by: { $0.height < $1.height }) {
                    return ResolvedYouTubeStream(
                        url: best.url,
                        kind: .progressiveMP4,
                        sourceLabel: "AVPlayer MP4",
                        durationHint: durationHint
                    )
                }
            }
        } catch {
            return nil
        }

        return nil
    }

    private static func fetchFromPiped(videoID: String) async -> ResolvedYouTubeStream? {
        let bases = [
            "https://pipedapi.kavin.rocks",
            "https://pipedapi.adminforge.de",
        ]
        for base in bases {
            guard let url = URL(string: "\(base)/streams/\(videoID)") else { continue }

            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3.5)
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    continue
                }

                let durationHint = (json["duration"] as? NSNumber)?.doubleValue
                if let hls = safeHTTPSURL(json["hls"] as? String) {
                    return ResolvedYouTubeStream(
                        url: hls,
                        kind: .hls,
                        sourceLabel: "AVPlayer HLS",
                        durationHint: durationHint
                    )
                }

                if let streams = json["videoStreams"] as? [[String: Any]] {
                    let candidates: [(qualityScore: Int, url: URL)] = streams.compactMap { entry in
                        let videoOnly = (entry["videoOnly"] as? Bool) ?? true
                        guard !videoOnly,
                              let mime = (entry["mimeType"] as? String)?.lowercased(),
                              mime.contains("mp4"),
                              let streamURL = safeHTTPSURL(entry["url"] as? String) else {
                            return nil
                        }
                        let height = (entry["height"] as? NSNumber)?.intValue ?? 0
                        return (height, streamURL)
                    }
                    if let best = candidates.max(by: { $0.qualityScore < $1.qualityScore }) {
                        return ResolvedYouTubeStream(
                            url: best.url,
                            kind: .progressiveMP4,
                            sourceLabel: "AVPlayer MP4",
                            durationHint: durationHint
                        )
                    }
                }
            } catch {
                continue
            }
        }

        return nil
    }

    private static func safeHTTPSURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        return components.url
    }
}

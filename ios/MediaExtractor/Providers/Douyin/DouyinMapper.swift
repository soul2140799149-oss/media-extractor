import Foundation

struct DouyinMapper {
    private static let imageFields: [(String, Int, Bool, Bool)] = [
        ("watermark_free_download_url_list", 10, true, false),
        ("origin_image", 20, true, false),
        ("url_list", 35, false, false),
        ("urlList", 35, false, false),
        ("url", 35, false, false),
        ("download_url", 50, false, false),
        ("download_addr", 50, false, false),
        ("download_url_list", 50, false, false),
        ("display_image", 70, false, false),
        ("owner_watermark_image", 90, false, true),
    ]

    func map(
        page: DouyinParsedPage,
        sourceURL: URL,
        response: HTTPResponse
    ) throws -> MediaResult {
        var images: [ImageAsset] = []
        var videos: [VideoAsset] = []
        if let item = page.item {
            images = imageAssets(from: item, referer: response.finalURL)
            if images.isEmpty, let video = videoAsset(from: item, referer: response.finalURL) {
                videos = [video]
            }
        } else if !page.fallbackImages.isEmpty {
            images = page.fallbackImages.enumerated().map { index, url in
                ImageAsset(
                    id: "douyin-fallback-image-\(index)",
                    index: index,
                    candidates: [ImageCandidate(
                        id: "douyin-fallback-image-\(index)-0",
                        url: url,
                        priority: 100,
                        headers: HTTPClient.defaultHeaders(referer: response.finalURL, purpose: .image),
                        sourceField: "json_ld.image",
                        sourceTrust: .displayUnknown,
                        platform: .douyin,
                        parserSource: "json_ld"
                    )],
                    sourceArray: "json_ld.image"
                )
            }
        } else if let url = page.fallbackVideo {
            let classification = DouyinWatermarkClassifier.classify(
                field: "json_ld.video", url: url, local: nil, parent: [:]
            )
            let candidate = VideoVariant(
                id: "douyin-fallback-video-0",
                url: url,
                priority: 100,
                headers: HTTPClient.defaultHeaders(referer: response.finalURL, purpose: .video),
                sourceField: "json_ld.video",
                watermarkRisk: classification.risk,
                sourceTrust: .displayUnknown,
                platform: .douyin,
                parserSource: "json_ld",
                classifierReason: classification.evidence,
                status: classification.status,
                sourceStrategy: sourceStrategy(field: "json_ld.video", url: url)
            )
            videos = [VideoAsset(
                id: "douyin-fallback-video",
                variants: VideoCandidatePolicy.selectable([candidate], platform: .douyin),
                diagnosticVariants: [candidate]
            )]
        }
        if let video = videos.first, video.variants.isEmpty, !video.diagnosticVariants.isEmpty {
            throw MediaError.noCleanVideo
        }
        guard !images.isEmpty || !videos.isEmpty else { throw MediaError.missingMedia }
        let livePhotos = images.compactMap { asset -> LivePhotoAsset? in
            guard !asset.livePhotoVideoCandidates.isEmpty else { return nil }
            return LivePhotoAsset(
                id: "douyin-live-\(asset.index)",
                imageIndex: asset.index,
                platform: .douyin,
                resourceID: asset.resourceID,
                imageCandidates: asset.candidates,
                videoCandidates: asset.livePhotoVideoCandidates
            )
        }
        let videoDiagnostics = videos.first?.diagnosticVariants ?? []
        let selectedVideo = videos.first?.variants.first
        return MediaResult(
            platform: .douyin,
            sourceURL: sourceURL,
            resolvedURL: response.finalURL,
            contentType: videos.isEmpty ? .image : .video,
            title: page.title.isEmpty ? "未命名内容" : page.title,
            author: nil,
            text: page.title,
            images: videos.isEmpty ? images : [],
            videos: videos,
            livePhotos: videos.isEmpty ? livePhotos : [],
            metadata: [
                "contentID": page.workID ?? "",
                "douyinBitRateCount": String(videoDiagnostics.filter { $0.provenance == .douyinBitRatePlayAddr }.count),
                "douyinPlayAddrH264Count": String(videoDiagnostics.filter { $0.provenance == .douyinRootPlayAddrH264 }.count),
                "douyinRootPlayCount": String(videoDiagnostics.filter {
                    [.douyinRootPlayAddr, .douyinRootPlayAddrH264, .douyinRootPlayAddrH265, .douyinRootPlayAddr256]
                        .contains($0.provenance)
                }.count),
                "douyinDownloadAddrCount": String(videoDiagnostics.filter { $0.provenance == .douyinDownloadAddr }.count),
                "douyinDerivedPlayCount": String(videoDiagnostics.filter { $0.provenance == .douyinDerivedPlay }.count),
                "douyinCleanCandidates": String(videoDiagnostics.filter { $0.watermarkRisk == .cleanPreferred }.count),
                "douyinUnknownCandidates": String(videoDiagnostics.filter { $0.watermarkRisk == .unknown }.count),
                "douyinWatermarkedCandidates": String(videoDiagnostics.filter { $0.watermarkRisk == .watermarkedKnown }.count),
                "douyinSelectedProvenance": selectedVideo?.provenance.rawValue ?? "",
                "douyinSelectedSourceTrust": selectedVideo?.sourceTrust.rawValue ?? "",
                "douyinSelectedHost": selectedVideo.map { PlatformRouter.normalizedHost($0.url) } ?? "",
                "douyinSelectedMirrorIndex": selectedVideo.map { String($0.mirrorIndex) } ?? "",
                "douyinMetadataRevision": selectedVideo.map { String($0.metadataRevision) } ?? "0",
                "douyinWebKitUsed": "false",
                "douyinRejectReason": videos.first?.variants.isEmpty == true ? "no_previewable_candidate" : "",
            ],
            debug: MediaDebugInfo(
                provider: "DouyinProvider",
                parserPath: page.parserPath,
                redirectChain: response.redirectChain,
                candidateCount: images.reduce(0) { $0 + $1.candidates.count }
                    + videos.reduce(0) { $0 + $1.variants.count },
                httpStatus: response.statusCode
            )
        )
    }

    func imageAssets(from item: [String: Any], referer: URL) -> [ImageAsset] {
        var galleries: [(path: String, values: [Any])] = []
        for key in ["images", "image_list", "imageList"] {
            if let values = item[key] as? [Any], !values.isEmpty { galleries.append(("aweme_detail.\(key)", values)) }
        }
        let postInfo = item["image_post_info"] as? [String: Any] ?? item["imagePostInfo"] as? [String: Any]
        if let postInfo {
            for key in ["images", "image_list", "imageList"] {
                if let values = postInfo[key] as? [Any], !values.isEmpty {
                    galleries.append(("aweme_detail.image_post_info.\(key)", values))
                }
            }
        }
        let parsed = galleries.enumerated().map { order, gallery -> (score: [Int], assets: [ImageAsset]) in
            let assets = gallery.values.enumerated().compactMap {
                imageAsset(from: $0.element, index: $0.offset, path: gallery.path, referer: referer)
            }
            let resourceAndDimensions = assets.filter { $0.resourceID != nil }.count
                + assets.filter { $0.width != nil && $0.height != nil }.count
            return ([assets.count, resourceAndDimensions, assets.reduce(0) { $0 + $1.candidates.count }, -order], assets)
        }.sorted { lexicographicallyGreater($0.score, $1.score) }
        guard var chosen = parsed.first?.assets else { return [] }
        for other in parsed.dropFirst().map({ $0.assets }) where other.count == chosen.count {
            guard zip(chosen, other).allSatisfy({ pair in assetsAlign(pair.0, pair.1) }) else { continue }
            for index in chosen.indices {
                chosen[index].candidates = ProviderParsing.rankImageCandidates(chosen[index].candidates + other[index].candidates)
                chosen[index].livePhotoVideoCandidates = ProviderParsing.rankVideoVariants(
                    chosen[index].livePhotoVideoCandidates + other[index].livePhotoVideoCandidates
                )
            }
        }
        return chosen.enumerated().map { index, asset in
            var result = asset
            result.index = index
            result.candidates = ProviderParsing.rankImageCandidates(result.candidates)
            result.livePhotoVideoCandidates = ProviderParsing.rankVideoVariants(result.livePhotoVideoCandidates)
            return result
        }.filter { !$0.candidates.isEmpty }
    }

    private func imageAsset(from value: Any, index: Int, path: String, referer: URL) -> ImageAsset? {
        let imageHeaders = HTTPClient.defaultHeaders(referer: referer, purpose: .image)
        guard let image = value as? [String: Any] else {
            let candidates = ProviderParsing.mediaURLs(in: value).enumerated().map { order, url in
                ImageCandidate(id: "dyi-\(index)-\(order)", url: url, priority: 40, headers: imageHeaders, sourceField: "gallery_item")
            }
            return candidates.isEmpty ? nil : ImageAsset(index: index, candidates: candidates, sourceArray: path)
        }
        let resourceID = ProviderParsing.firstText(image, keys: "resource_id", "resourceId", "uri", "url_key", "urlKey")
        let width = ProviderParsing.firstInt(image, keys: "width", "origin_width", "originWidth")
        let height = ProviderParsing.firstInt(image, keys: "height", "origin_height", "originHeight")
        let dataSize = ProviderParsing.firstInt(image, keys: "data_size", "dataSize", "size")
        var candidates: [ImageCandidate] = []
        for (field, priority, original, watermarked) in Self.imageFields where image[field] != nil {
            let metadata = image[field] as? [String: Any] ?? image
            for (mirror, url) in ProviderParsing.mediaURLs(in: image[field]).enumerated() {
                candidates.append(ImageCandidate(
                    id: "dyi-\(index)-\(field)-\(mirror)",
                    url: url,
                    width: ProviderParsing.firstInt(metadata, keys: "width", "origin_width", "originWidth") ?? width,
                    height: ProviderParsing.firstInt(metadata, keys: "height", "origin_height", "originHeight") ?? height,
                    priority: priority,
                    headers: imageHeaders,
                    sourceField: field,
                    resourceID: resourceID,
                    dataSize: ProviderParsing.firstInt(metadata, keys: "data_size", "dataSize", "size") ?? dataSize,
                    isOriginal: original,
                    isKnownWatermarkedSource: watermarked,
                    sourceTrust: watermarked ? .watermarkedKnown : (original ? .originalStrong : (field == "display_image" ? .displayUnknown : .originalProbable)),
                    provenance: CandidateProvenance.infer(sourceField: field),
                    platform: .douyin,
                    mirrorIndex: mirror,
                    selectionVersion: 3
                ))
            }
        }
        let ranked = ProviderParsing.rankImageCandidates(candidates)
        guard !ranked.isEmpty else { return nil }
        return ImageAsset(
            id: "douyin-image-\(index)",
            index: index,
            width: width,
            height: height,
            resourceID: resourceID,
            candidates: ranked,
            livePhotoVideoCandidates: liveVideoCandidates(from: image, resourceID: resourceID, referer: referer),
            sourceArray: path
        )
    }

    private func liveVideoCandidates(from image: [String: Any], resourceID: String?, referer: URL) -> [VideoVariant] {
        let isLive = ProviderParsing.firstInt(image, keys: "live_photo_type", "livePhotoType") == 1
            || ProviderParsing.firstInt(image, keys: "clip_type", "clipType") == 5
            || image["video"] != nil
            || image["videoUrl"] != nil
            || image["video_url"] != nil
        guard isLive else { return [] }
        var variants: [VideoVariant] = []
        func classified(_ url: URL, field: String) -> VideoVariant {
            let classification = DouyinWatermarkClassifier.classify(field: field, url: url, local: image[field], parent: image)
            return VideoVariant(
                id: "dy-live-\(field)-\(variants.count)", url: url, priority: 40,
                headers: HTTPClient.defaultHeaders(referer: referer, purpose: .video), sourceField: field,
                resourceID: resourceID, watermarkRisk: classification.risk,
                sourceTrust: classification.risk == .watermarkedKnown ? .watermarkedKnown : .originalProbable,
                provenance: .douyinLiveMotion,
                platform: .douyin,
                classifierReason: classification.evidence, status: classification.status,
                sourceStrategy: sourceStrategy(field: field, url: url)
            )
        }
        if let video = image["video"] as? [String: Any], let asset = videoAsset(from: ["video": video], referer: referer) {
            variants.append(contentsOf: asset.variants)
            if let stream = video["stream"] as? [String: Any] {
                variants += ProviderParsing.mediaURLs(in: stream["h264"]).map { url in
                    classified(url, field: "video.stream.h264")
                }
            }
        }
        for field in ["video_play_addr", "video_download_addr"] where image[field] != nil {
            variants += ProviderParsing.mediaURLs(in: image[field]).map { url in
                classified(url, field: field)
            }
        }
        for field in ["videoUrl", "video_url"] where image[field] != nil {
            variants += ProviderParsing.mediaURLs(in: image[field]).map { url in
                classified(url, field: field)
            }
        }
        variants = variants.map { candidate in
            var result = candidate
            result.provenance = .douyinLiveMotion
            result.platform = .douyin
            if result.watermarkRisk == .watermarkedKnown {
                result.sourceTrust = .watermarkedKnown
            } else if result.sourceTrust == .displayUnknown {
                result.sourceTrust = .originalProbable
            }
            return result
        }
        return VideoCandidatePolicy.previewable(ProviderParsing.rankVideoVariants(variants), platform: .douyin)
    }

    func videoAsset(from item: [String: Any], referer: URL) -> VideoAsset? {
        guard let video = item["video"] as? [String: Any] else { return nil }
        let resourceID = ProviderParsing.firstText(video, keys: "vid", "video_id", "videoId", "uri")
        let headers = HTTPClient.defaultHeaders(referer: referer, purpose: .video)
        var all: [VideoVariant] = []

        func append(
            value: Any?, field: String, priority: Int, metadata: [String: Any], qualityGroup: String, codec: String?
        ) {
            for (mirror, url) in ProviderParsing.mediaURLs(in: value).enumerated() {
                let classification = DouyinWatermarkClassifier.classify(field: field, url: url, local: value, parent: video)
                var effectivePriority = priority
                if classification.status == "fallback_playback" { effectivePriority += 100 }
                if classification.status == "explicit_watermarked" { effectivePriority += 200 }
                let size = ProviderParsing.firstInt(value, keys: "data_size", "dataSize", "DataSize")
                    ?? ProviderParsing.firstInt(metadata, keys: "data_size", "dataSize", "DataSize")
                if let size, size < 256 * 1024 { effectivePriority += 50 }
                all.append(VideoVariant(
                    id: "dyv-\(qualityGroup)-\(field)-\(mirror)",
                    url: url,
                    quality: ProviderParsing.firstText(metadata, keys: "gear_name", "gearName", "quality_type", "qualityType"),
                    width: ProviderParsing.firstInt(metadata, keys: "width") ?? ProviderParsing.firstInt(video, keys: "width"),
                    height: ProviderParsing.firstInt(metadata, keys: "height") ?? ProviderParsing.firstInt(video, keys: "height"),
                    codec: codec,
                    bitrate: ProviderParsing.firstInt(metadata, keys: "bit_rate", "bitRate", "bitrate"),
                    fps: ProviderParsing.firstInt(metadata, keys: "FPS", "fps"),
                    dataSize: size,
                    priority: effectivePriority,
                    headers: headers,
                    sourceField: "video.\(field)",
                    resourceID: resourceID,
                    progressive: url.pathExtension.lowercased() != "m3u8",
                    watermarkRisk: classification.risk,
                    sourceTrust: sourceTrust(field: field, url: url, classification: classification),
                    provenance: provenance(field: field, url: url),
                    platform: .douyin,
                    classifierReason: classification.evidence,
                    status: classification.status,
                    sourceStrategy: sourceStrategy(field: field, url: url),
                    mirrorGroupID: "\(qualityGroup):\(field)",
                    qualityGroupID: qualityGroup,
                    mirrorIndex: mirror,
                    selectionVersion: 3
                ))
                if let derivedURL = derivedPlayURL(from: url) {
                    all.append(VideoVariant(
                        id: "dyv-\(qualityGroup)-\(field)-\(mirror)-derived-play",
                        url: derivedURL,
                        quality: ProviderParsing.firstText(metadata, keys: "gear_name", "gearName", "quality_type", "qualityType"),
                        width: ProviderParsing.firstInt(metadata, keys: "width") ?? ProviderParsing.firstInt(video, keys: "width"),
                        height: ProviderParsing.firstInt(metadata, keys: "height") ?? ProviderParsing.firstInt(video, keys: "height"),
                        codec: codec,
                        bitrate: ProviderParsing.firstInt(metadata, keys: "bit_rate", "bitRate", "bitrate"),
                        fps: ProviderParsing.firstInt(metadata, keys: "FPS", "fps"),
                        dataSize: size,
                        priority: priority + 80,
                        headers: headers,
                        sourceField: "video.\(field).derived_play",
                        resourceID: resourceID,
                        progressive: derivedURL.pathExtension.lowercased() != "m3u8",
                        watermarkRisk: .cleanPreferred,
                        sourceTrust: .originalProbable,
                        provenance: .douyinDerivedPlay,
                        platform: .douyin,
                        classifierReason: ["derived_exact_playwm_path_segment"],
                        status: "fallback_playback",
                        sourceStrategy: "derived_play_endpoint",
                        mirrorGroupID: "\(qualityGroup):\(field)",
                        qualityGroupID: qualityGroup,
                        mirrorIndex: mirror,
                        selectionVersion: 3
                    ))
                }
            }
        }

        let rateGroups = [
            ("bit_rate", video["bit_rate"] ?? video["bitRate"] ?? video["bitrate"]),
            ("bitrateInfo", video["bitrateInfo"] ?? video["bitrate_info"]),
        ]
        for (ratePath, rawEntries) in rateGroups {
            guard let entries = rawEntries as? [Any] else { continue }
            for (entryIndex, rawEntry) in entries.enumerated() {
                guard let entry = rawEntry as? [String: Any] else { continue }
                let playField = ["play_addr", "playAddr", "PlayAddr"].first { entry[$0] != nil }
                let play = playField.flatMap { entry[$0] }
                var codec = ProviderParsing.firstText(entry, keys: "codec_type", "codecType", "codec")
                if ProviderParsing.bool(entry, keys: "is_bytevc1", "isBytevc1") == true { codec = "bytevc1" }
                else if ProviderParsing.bool(entry, keys: "is_h265", "isH265") == true { codec = "h265" }
                let codecPriority = codec?.lowercased().contains("byte") == true ? 30 : codec?.contains("265") == true ? 20 : 10
                var metadata = entry
                metadata["width"] = ProviderParsing.firstInt(entry, keys: "width") ?? ProviderParsing.firstInt(play, keys: "width")
                metadata["height"] = ProviderParsing.firstInt(entry, keys: "height") ?? ProviderParsing.firstInt(play, keys: "height")
                metadata["bit_rate"] = ProviderParsing.firstInt(entry, keys: "bit_rate", "bitRate", "bitrate")
                metadata["data_size"] = ProviderParsing.firstInt(entry, keys: "data_size", "dataSize") ?? ProviderParsing.firstInt(play, keys: "data_size", "dataSize")
                if let playField, let play {
                    append(value: play, field: "\(ratePath)[\(entryIndex)].\(playField)", priority: codecPriority, metadata: metadata, qualityGroup: "\(ratePath)-\(entryIndex)", codec: codec)
                }
                for field in ["play_addr_h264", "playAddrH264", "PlayAddrH264"] where entry[field] != nil {
                    append(value: entry[field], field: "\(ratePath)[\(entryIndex)].\(field)", priority: max(5, codecPriority - 2), metadata: metadata, qualityGroup: "\(ratePath)-\(entryIndex)", codec: "h264")
                }
                for field in ["play_addr_h265", "playAddrH265", "PlayAddrH265", "play_addr_265", "playAddr265", "PlayAddr265"] where entry[field] != nil {
                    append(value: entry[field], field: "\(ratePath)[\(entryIndex)].\(field)", priority: max(8, codecPriority), metadata: metadata, qualityGroup: "\(ratePath)-\(entryIndex)", codec: "h265")
                }
                for field in ["play_addr_256", "playAddr256", "PlayAddr256"] where entry[field] != nil {
                    append(value: entry[field], field: "\(ratePath)[\(entryIndex)].\(field)", priority: max(9, codecPriority), metadata: metadata, qualityGroup: "\(ratePath)-\(entryIndex)", codec: "h265")
                }
                for field in ["download_addr", "downloadAddr", "DownloadAddr"] where entry[field] != nil {
                    append(value: entry[field], field: "\(ratePath)[\(entryIndex)].\(field)", priority: 70, metadata: metadata, qualityGroup: "\(ratePath)-\(entryIndex)", codec: codec)
                }
                for field in ["download_suffix_logo_addr", "downloadSuffixLogoAddr", "download_with_logo_addr"] where entry[field] != nil {
                    append(value: entry[field], field: "\(ratePath)[\(entryIndex)].\(field)", priority: 90, metadata: metadata, qualityGroup: "\(ratePath)-\(entryIndex)", codec: codec)
                }
            }
        }

        let rootSpecs: [(String, Int, String?)] = [
            ("play_addr_h264", 20, "h264"), ("playAddrH264", 20, "h264"),
            ("play_addr_h265", 22, "h265"), ("playAddrH265", 22, "h265"), ("PlayAddrH265", 22, "h265"),
            ("play_addr_265", 24, "h265"), ("playAddr265", 24, "h265"), ("PlayAddr265", 24, "h265"),
            ("play_addr_256", 26, "h265"), ("playAddr256", 26, "h265"), ("PlayAddr256", 26, "h265"),
            ("play_addr_bytevc1", 28, "bytevc1"), ("playAddrBytevc1", 28, "bytevc1"),
            ("play_addr", 30, nil), ("playAddr", 30, nil), ("PlayAddr", 30, nil),
            ("download_addr", 60, nil), ("downloadAddr", 60, nil), ("DownloadAddr", 60, nil),
            ("download_suffix_logo_addr", 90, nil), ("downloadSuffixLogoAddr", 90, nil),
            ("download_with_logo_addr", 90, nil),
            ("preview_addr", 75, nil),
        ]
        for (field, priority, codec) in rootSpecs where video[field] != nil {
            append(value: video[field], field: field, priority: priority, metadata: video[field] as? [String: Any] ?? video, qualityGroup: "root", codec: codec)
        }

        let diagnostics = ProviderParsing.rankVideoVariants(all, limit: 60)
        guard !diagnostics.isEmpty else { return nil }
        let eligible = VideoCandidatePolicy.selectable(
            diagnostics.filter { $0.status != "invalid" }, platform: .douyin
        )
        let preview = eligible.sorted(by: previewComesFirst)
        let download = eligible.sorted(by: downloadComesFirst)
        var posters: [ImageCandidate] = []
        for (field, priority) in [("origin_cover", 10), ("cover", 20), ("dynamic_cover", 30)] {
            posters += ProviderParsing.mediaURLs(in: video[field]).enumerated().map { index, url in
                ImageCandidate(id: "dy-poster-\(field)-\(index)", url: url, priority: priority, headers: HTTPClient.defaultHeaders(referer: referer, purpose: .image), sourceField: "video.\(field)")
            }
        }
        return VideoAsset(
            id: resourceID ?? "douyin-video",
            duration: ProviderParsing.firstInt(video, keys: "duration").map(Double.init),
            width: ProviderParsing.firstInt(video, keys: "width"),
            height: ProviderParsing.firstInt(video, keys: "height"),
            variants: Array(preview.prefix(60)),
            downloadVariants: Array(download.prefix(60)),
            posterCandidates: ProviderParsing.rankImageCandidates(posters),
            resourceID: resourceID,
            candidateVersion: "douyin-video-formats-v8",
            diagnosticVariants: diagnostics
        )
    }

    private func lexicographicallyGreater(_ left: [Int], _ right: [Int]) -> Bool {
        for (a, b) in zip(left, right) where a != b { return a > b }
        return false
    }

    private func assetsAlign(_ left: ImageAsset, _ right: ImageAsset) -> Bool {
        if let leftID = left.resourceID, let rightID = right.resourceID { return leftID == rightID }
        let leftURLs = Set(left.candidates.map { $0.url.absoluteString })
        return right.candidates.contains { leftURLs.contains($0.url.absoluteString) }
    }

    private func sourceStrategy(field: String, url: URL) -> String {
        let lower = field.lowercased()
        if lower.hasPrefix("bitrateinfo[") { return "structured_web_bitrate" }
        if lower.hasPrefix("bit_rate[") { return "structured_bit_rate" }
        if lower.contains("download") { return "structured_download" }
        if lower.contains("play_addr_h264") || lower.contains("playaddrh264") { return "structured_root_h264" }
        if lower.contains("265") || lower.contains("256") || lower.contains("bytevc") { return "structured_root_h265" }
        if url.path.lowercased().contains("/aweme/v1/play") { return "signed_play_endpoint" }
        let host = PlatformRouter.normalizedHost(url)
        if PlatformRouter.hostMatches(host, roots: ["douyinvod.com", "idouyinvod.com", "douyincdn.com", "zjcdn.com"]) {
            return "direct_cdn"
        }
        if lower.contains("play") || lower.contains("preview") { return "structured_root_play" }
        return "structured_unknown"
    }

    private func provenance(field: String, url: URL) -> CandidateProvenance {
        if url.path.lowercased().contains("/aweme/v1/play") { return .douyinPlaybackEndpoint }
        return CandidateProvenance.infer(sourceField: field)
    }

    private func sourceTrust(
        field: String,
        url: URL,
        classification: DouyinWatermarkClassification
    ) -> SourceTrust {
        if classification.risk == .watermarkedKnown { return .watermarkedKnown }
        let provenance = provenance(field: field, url: url)
        switch provenance {
        case .douyinBitRatePlayAddr, .douyinRootPlayAddrH264, .douyinRootPlayAddrH265, .douyinRootPlayAddr256:
            return .originalStrong
        case .douyinRootPlayAddr, .douyinPlaybackEndpoint, .douyinDerivedPlay:
            return .originalProbable
        default:
            return .displayUnknown
        }
    }

    private func derivedPlayURL(from url: URL) -> URL? {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let segments = components?.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false) ?? []
        guard segments.contains("playwm") else { return nil }
        components?.percentEncodedPath = segments.map { $0 == "playwm" ? "play" : String($0) }.joined(separator: "/")
        return components?.url
    }

    private func previewComesFirst(_ left: VideoVariant, _ right: VideoVariant) -> Bool {
        func key(_ item: VideoVariant) -> [Int] {
            let codec = item.codec?.lowercased() ?? "unknown"
            return [
                watermarkRank(item.watermarkRisk),
                strategyRank(item.sourceStrategy),
                item.progressive == true ? 0 : 1,
                ["h264", "avc", "avc1"].contains(codec) ? 0 : codec == "unknown" ? 1 : 2,
                item.status == "eligible_playback" ? 0 : item.status == "fallback_playback" ? 1 : 2,
                -((item.width ?? 0) * (item.height ?? 0)),
                -(item.bitrate ?? 0), item.priority,
            ]
        }
        return lexicographicallyLess(key(left), key(right))
    }

    private func downloadComesFirst(_ left: VideoVariant, _ right: VideoVariant) -> Bool {
        func key(_ item: VideoVariant) -> [Int] {
            [
                watermarkRank(item.watermarkRisk),
                strategyRank(item.sourceStrategy),
                -((item.width ?? 0) * (item.height ?? 0)), -(item.bitrate ?? 0),
                item.status == "eligible_playback" ? 0 : item.status == "fallback_playback" ? 1 : 2,
                item.priority,
            ]
        }
        return lexicographicallyLess(key(left), key(right))
    }

    private func strategyRank(_ strategy: String) -> Int {
        switch strategy {
        case "structured_web_bitrate", "structured_bit_rate": return 0
        case "direct_cdn", "structured_root_h264", "structured_root_h265", "structured_root_play": return 1
        case "signed_play_endpoint": return 2
        case "structured_download": return 3
        default: return 4
        }
    }

    private func watermarkRank(_ risk: WatermarkRisk) -> Int {
        switch risk {
        case .cleanPreferred: return 0
        case .unknown: return 1
        case .watermarkedKnown: return 2
        }
    }

    private func lexicographicallyLess(_ left: [Int], _ right: [Int]) -> Bool {
        for (a, b) in zip(left, right) where a != b { return a < b }
        return false
    }
}

struct DouyinWatermarkClassification {
    var risk: WatermarkRisk
    var status: String
    var evidence: [String]
}

enum DouyinWatermarkClassifier {
    static func classify(field: String, url: URL, local: Any?, parent: [String: Any]) -> DouyinWatermarkClassification {
        let lowerField = field.lowercased()
        let absolute = url.absoluteString.lowercased()
        let path = url.path.lowercased()
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let queryNames = Set(query.map { $0.name.lowercased() })
        var watermarked: [String] = []
        if lowerField.contains("suffix_logo") || lowerField.contains("with_logo") { watermarked.append("source_logo_download") }
        if lowerField.contains("watermark") && !lowerField.contains("watermark_free") { watermarked.append("source_watermark_field") }
        for marker in ["tplv-dy-water", "dy-water", "owner_watermark", "watermark_image"] where absolute.contains(marker) {
            watermarked.append("url_\(marker)")
        }
        if path.contains("/mps/logo/") { watermarked.append("url_mps_logo") }
        if path.split(separator: "/").contains("playwm") { watermarked.append("url_playwm") }
        if query.contains(where: { $0.name.lowercased() == "watermark" && $0.value == "1" }) { watermarked.append("query_watermark_1") }
        if queryNames.contains("logo_name") { watermarked.append("query_logo_name") }
        if ProviderParsing.bool(local, keys: "has_watermark", "hasWatermark", "is_watermark", "isWatermark") == true
            || ProviderParsing.bool(parent, keys: "has_watermark", "hasWatermark", "is_watermark", "isWatermark") == true {
            watermarked.append("metadata_has_watermark")
        }
        if !watermarked.isEmpty {
            return .init(risk: .watermarkedKnown, status: "explicit_watermarked", evidence: watermarked)
        }
        if lowerField.contains("download_addr") || lowerField.contains("downloadaddr") {
            return .init(risk: .unknown, status: "fallback_playback", evidence: ["download_addr_strictly_excluded"])
        }

        let host = PlatformRouter.normalizedHost(url)
        let isDirectCDN = PlatformRouter.hostMatches(host, roots: ["douyinvod.com", "idouyinvod.com", "douyincdn.com", "zjcdn.com"])
        let isPlayField = lowerField.contains("play_addr") || lowerField.contains("playaddr")
        if lowerField.hasPrefix("bit_rate[") && isPlayField {
            return .init(risk: .cleanPreferred, status: "eligible_playback", evidence: ["bit_rate_play_addr"])
        }
        if isPlayField {
            return .init(risk: .cleanPreferred, status: "eligible_playback", evidence: [isDirectCDN ? "direct_douyinvod" : "structured_play_addr"])
        }
        if path.contains("/aweme/v1/play"), query.contains(where: { $0.name.lowercased() == "watermark" && $0.value == "0" }) {
            return .init(risk: .cleanPreferred, status: "eligible_playback", evidence: ["playback_endpoint_watermark_0"])
        }
        if isDirectCDN {
            return .init(risk: .unknown, status: "fallback_playback", evidence: ["direct_cdn_without_structured_play_provenance"])
        }
        return .init(risk: .unknown, status: "fallback_playback", evidence: ["unclassified_playback"])
    }
}

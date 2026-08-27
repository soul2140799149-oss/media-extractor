import Foundation

struct XiaohongshuMapper {
    static let candidateSelectionVersion = 6
    private static let resourceRoots: Set<String> = [
        "notes_pre_post", "note_pre_post_uhdr", "notes_uhdr", "spectrum",
    ]

    func map(
        page: XiaohongshuParsedPage,
        sourceURL: URL,
        response: HTTPResponse
    ) throws -> MediaResult {
        if page.securityState != .none {
            throw MediaError.webFallbackRequired("小红书页面返回了安全验证状态，未将其误判为没有媒体。")
        }
        guard let note = page.note else {
            if page.stateCount == 0 { throw MediaError.parse("未找到小红书页面的结构化状态数据，请稍后重试。") }
            if page.targetNoteID != nil, page.sawNoteMap {
                throw MediaError.parse("页面结构化数据中的笔记 ID 与分享链接不一致，已停止解析以避免返回其他笔记。")
            }
            throw MediaError.parse("已找到页面状态，但没有取得目标笔记。")
        }
        let video = videoAsset(from: note, referer: response.finalURL)
        let images = video == nil
            ? imageAssets(from: note, suspectedDiscovery: page.suspectedDiscovery, referer: response.finalURL)
            : []
        guard !images.isEmpty || video != nil else {
            if page.targetNoteID != nil, page.sawNoteMap {
                throw MediaError.parse("已找到目标笔记，但没有取得可确认的图片或视频资产。")
            }
            throw MediaError.missingMedia
        }
        let livePhotos = images.compactMap { asset -> LivePhotoAsset? in
            guard !asset.livePhotoVideoCandidates.isEmpty else { return nil }
            return LivePhotoAsset(
                id: "xhs-live-\(asset.index)",
                imageIndex: asset.index,
                platform: .xiaohongshu,
                resourceID: asset.resourceID,
                imageCandidates: asset.candidates,
                videoCandidates: asset.livePhotoVideoCandidates
            )
        }
        let videoVariants = video?.variants ?? []
        let imageCandidates = images.flatMap(\.candidates)
        let firstImageCandidate = imageCandidates.first
        return MediaResult(
            platform: .xiaohongshu,
            sourceURL: sourceURL,
            resolvedURL: response.finalURL,
            contentType: video == nil ? .image : .video,
            title: page.title.isEmpty ? "未命名内容" : page.title,
            author: nil,
            text: page.title,
            images: images,
            videos: video.map { [$0] } ?? [],
            livePhotos: livePhotos,
            metadata: [
                "contentID": page.targetNoteID ?? "",
                "xhsSourceKind": page.context.sourceKind.rawValue,
                "xhsHasToken": String(page.context.xsecToken != nil),
                "xhsSource": page.context.xsecSource ?? "",
                "xhsFinalHost": PlatformRouter.normalizedHost(response.finalURL),
                "xhsFinalPath": response.finalURL.path,
                "xhsSecurityState": page.securityState.rawValue,
                "xhsStateSource": page.parserPath,
                "xhsStateCount": String(page.stateCount),
                "xhsTargetNoteMatched": String(page.note != nil),
                "xhsNoteType": video == nil ? "image" : "video",
                "xhsImageCount": String(images.count),
                "xhsImageStrongCount": String(imageCandidates.filter { $0.sourceTrust == .originalStrong }.count),
                "xhsImageProbableCount": String(imageCandidates.filter { $0.sourceTrust == .originalProbable }.count),
                "xhsImageDisplayCount": String(imageCandidates.filter { $0.sourceTrust == .displayUnknown }.count),
                "xhsImageSelectedProvenance": firstImageCandidate?.provenance.rawValue ?? "",
                "xhsImageSelectedHost": firstImageCandidate.map { PlatformRouter.normalizedHost($0.url) } ?? "",
                "xhsImageSelectionVersion": String(Self.candidateSelectionVersion),
                "xhsImageIdentityClasses": images.map { $0.resourceIdentityClass.rawValue }.joined(separator: ","),
                "xhsH264Count": String(videoVariants.filter { $0.codec?.lowercased() == "h264" }.count),
                "xhsH265Count": String(videoVariants.filter { $0.codec?.lowercased() == "h265" }.count),
                "xhsAV1Count": String(videoVariants.filter { $0.codec?.lowercased() == "av1" }.count),
                "xhsLegacyVideoKeyUsed": String(videoVariants.contains { $0.sourceField == "video.consumer.originVideoKey" }),
                "xhsWebKitUsed": "false",
            ],
            debug: MediaDebugInfo(
                provider: "XiaohongshuProvider",
                parserPath: page.parserPath,
                redirectChain: response.redirectChain,
                candidateCount: images.reduce(0) { $0 + $1.candidates.count }
                    + (video?.variants.count ?? 0),
                httpStatus: response.statusCode
            )
        )
    }

    func imageAssets(from note: [String: Any], suspectedDiscovery: Bool, referer: URL) -> [ImageAsset] {
        let container = note["imageList"] as? [Any]
            ?? note["image_list"] as? [Any]
            ?? note["images"] as? [Any]
            ?? []
        return container.enumerated().compactMap { index, image in
            imageAsset(from: image, index: index, suspectedDiscovery: suspectedDiscovery, referer: referer)
        }.enumerated().map { outputIndex, asset in
            var result = asset
            result.index = outputIndex
            return result
        }
    }

    func imageAsset(from value: Any, index: Int, suspectedDiscovery: Bool = false, referer: URL) -> ImageAsset? {
        let headers = HTTPClient.defaultHeaders(referer: referer, purpose: .image)
        guard let image = value as? [String: Any] else {
            let candidates = ProviderParsing.mediaURLs(in: value, forceHTTPS: true).enumerated().map { order, url in
                ImageCandidate(
                    id: "xhs-image-\(index)-\(order)", url: url, priority: 95,
                    headers: headers, sourceField: "imageList.item",
                    isKnownWatermarkedSource: hasExplicitWatermarkMarker(url),
                    watermarkRisk: hasExplicitWatermarkMarker(url) ? .watermarkedKnown : .unknown,
                    sourceTrust: hasExplicitWatermarkMarker(url) ? .watermarkedKnown : .displayUnknown,
                    provenance: isProcessedDisplayURL(url) ? .xhsWebpicDisplay : .xhsPreview,
                    platform: .xiaohongshu, mirrorIndex: order,
                    selectionVersion: Self.candidateSelectionVersion
                )
            }
            return ImageAsset(
                index: index,
                candidates: candidates,
                sourceArray: "note.imageList",
                candidateVersion: String(Self.candidateSelectionVersion)
            )
        }
        let explicitFileID = ProviderParsing.firstText(image, keys: "fileId", "file_id")
        var resourceID = explicitFileID
        let width = ProviderParsing.firstInt(image, keys: "width")
        let height = ProviderParsing.firstInt(image, keys: "height")
        var candidates: [ImageCandidate] = []
        if let infoList = image["infoList"] as? [Any] {
            for rawInfo in infoList {
                guard let info = rawInfo as? [String: Any] else { continue }
                let scene = ProviderParsing.firstText(info, keys: "imageScene") ?? "unknown"
                let upper = scene.uppercased()
                let isOriginalScene = upper.contains("ORI") || upper.contains("ORIGINAL") || upper.contains("RAW")
                let priority: Int
                if upper.contains("ORI") || upper.contains("ORIGINAL") { priority = 5 }
                else if upper.contains("RAW") { priority = 7 }
                else if upper.contains("DWN") { priority = 15 }
                else if upper.contains("DLD") { priority = 16 }
                else if upper.contains("DFT") || upper.contains("H5_DTL") { priority = 80 }
                else if upper.contains("PRV") { priority = 90 }
                else { priority = 70 }
                for (mirror, url) in ProviderParsing.mediaURLs(in: info["url"], forceHTTPS: true).enumerated() {
                    let identity = resourceIdentity(from: url, sourceField: "infoList.\(scene)")
                    let isVerifiedOriginalScene = isOriginalScene && identity?.identityClass.isHighConfidenceOriginal == true
                    candidates.append(ImageCandidate(
                        id: "xhs-image-\(index)-info-\(scene)-\(mirror)",
                        url: url,
                        width: ProviderParsing.firstInt(info, keys: "width") ?? width,
                        height: ProviderParsing.firstInt(info, keys: "height") ?? height,
                        scene: scene,
                        priority: priority,
                        headers: headers,
                        sourceField: "infoList.\(scene)",
                        resourceID: resourceID,
                        fileID: explicitFileID,
                        dataSize: ProviderParsing.firstInt(info, keys: "fileSize", "data_size") ?? ProviderParsing.firstInt(image, keys: "fileSize"),
                        isOriginal: isVerifiedOriginalScene,
                        isKnownWatermarkedSource: hasExplicitWatermarkMarker(url),
                        watermarkRisk: hasExplicitWatermarkMarker(url) ? .watermarkedKnown : (isVerifiedOriginalScene ? .cleanPreferred : .unknown),
                        sourceTrust: hasExplicitWatermarkMarker(url) ? .watermarkedKnown : (isVerifiedOriginalScene ? .originalStrong : .displayUnknown),
                        provenance: isVerifiedOriginalScene ? .xhsInfoOriginal : .xhsPreview,
                        platform: .xiaohongshu,
                        mirrorIndex: mirror,
                        selectionVersion: Self.candidateSelectionVersion
                    ))
                }
            }
        }
        for (field, priority) in [("urlDefault", 40), ("urlPre", 50), ("url", 60), ("urlList", 65)] where image[field] != nil {
            for (mirror, url) in ProviderParsing.mediaURLs(in: image[field], forceHTTPS: true).enumerated() {
                candidates.append(ImageCandidate(
                    id: "xhs-image-\(index)-\(field)-\(mirror)",
                    url: url,
                    width: width,
                    height: height,
                    priority: priority,
                    headers: headers,
                    sourceField: field,
                    resourceID: resourceID,
                    fileID: explicitFileID,
                    dataSize: ProviderParsing.firstInt(image, keys: "fileSize", "data_size"),
                    isKnownWatermarkedSource: hasExplicitWatermarkMarker(url),
                    watermarkRisk: hasExplicitWatermarkMarker(url) ? .watermarkedKnown : .unknown,
                    sourceTrust: hasExplicitWatermarkMarker(url) ? .watermarkedKnown : .displayUnknown,
                    provenance: field == "urlDefault" ? .xhsURLDefault : (field == "urlPre" ? .xhsURLPre : (isProcessedDisplayURL(url) ? .xhsWebpicDisplay : .xhsPreview)),
                    platform: .xiaohongshu,
                    mirrorIndex: mirror,
                    selectionVersion: Self.candidateSelectionVersion
                ))
            }
        }

        let rawURLs = rawImageURLCandidates(from: image)
        var existingURLs = Set(candidates.map { $0.url.absoluteString })
        for (order, raw) in rawURLs.enumerated() where existingURLs.insert(raw.url.absoluteString).inserted {
            candidates.append(ImageCandidate(
                id: "xhs-image-\(index)-nested-\(order)",
                url: raw.url,
                width: width,
                height: height,
                priority: 70 + order,
                headers: headers,
                sourceField: raw.sourceField,
                resourceID: resourceID,
                fileID: explicitFileID,
                isKnownWatermarkedSource: hasExplicitWatermarkMarker(raw.url),
                watermarkRisk: hasExplicitWatermarkMarker(raw.url) ? .watermarkedKnown : .unknown,
                sourceTrust: hasExplicitWatermarkMarker(raw.url) ? .watermarkedKnown : .displayUnknown,
                provenance: isProcessedDisplayURL(raw.url) ? .xhsWebpicDisplay : .xhsPreview,
                platform: .xiaohongshu,
                mirrorIndex: order,
                selectionVersion: Self.candidateSelectionVersion
            ))
        }

        var generated: [ImageCandidate] = []
        var identities = rawURLs.compactMap { raw -> XHSResourceIdentity? in
            guard var identity = resourceIdentity(from: raw.url, sourceField: raw.sourceField) else { return nil }
            identity.sourceOrder = raw.sourceOrder
            return identity
        }
        if let explicitFileID,
           let identity = resourceIdentity(fromRawPath: explicitFileID, sourceField: "fileId") {
            identities.append(identity)
        }
        var seenIdentities: Set<String> = []
        identities = identities.filter {
            seenIdentities.insert("\($0.identityClass.rawValue):\($0.resourcePath)").inserted
        }.sorted { left, right in
            let leftRank = identityRank(left.identityClass)
            let rightRank = identityRank(right.identityClass)
            return leftRank == rightRank ? left.sourceOrder < right.sourceOrder : leftRank < rightRank
        }
        let originalIdentities = Array(identities.filter { $0.identityClass.isHighConfidenceOriginal }.prefix(2))
        let selectedIdentity = originalIdentities.first ?? identities.first
        let resourcePath = selectedIdentity?.resourcePath
        for (identityIndex, identity) in originalIdentities.enumerated() {
            generated += tokenCandidates(identity.resourcePath).enumerated().map { offset, named in
                ImageCandidate(
                    id: "xhs-image-\(index)-generated-\(identityIndex)-\(offset)",
                    url: named.url,
                    width: width,
                    height: height,
                    priority: identityIndex * 10 + offset,
                    headers: headers,
                    sourceField: "identity.\(identity.identityClass.rawValue).\(named.name)",
                    resourceID: resourceID,
                    fileID: explicitFileID,
                    isOriginal: true,
                    isKnownWatermarkedSource: false,
                    watermarkRisk: .cleanPreferred,
                    sourceTrust: .originalStrong,
                    provenance: named.name.contains("ci-") ? .xhsGeneratedCI : .xhsGeneratedSNS,
                    platform: .xiaohongshu,
                    mirrorIndex: offset,
                    selectionVersion: Self.candidateSelectionVersion
                )
            }
        }
        resourceID = resourceID ?? ProviderParsing.firstText(image, keys: "traceId", "id", "imageId", "urlId")
        var combined = candidates + generated
        for candidateIndex in combined.indices { combined[candidateIndex].resourceID = resourceID }
        combined = ProviderParsing.rankImageCandidates(combined, limit: 32)
        var live: [VideoVariant] = []
        let typeHint = ProviderParsing.firstText(image, keys: "type", "imageType", "mediaType")?.lowercased() ?? ""
        let isLive = ProviderParsing.bool(image, keys: "livePhoto", "isLivePhoto", "dynamic", "isDynamic") == true
            || ProviderParsing.firstInt(image, keys: "livePhotoType", "live_photo_type", "clipType", "clip_type") == 1
            || typeHint.contains("live") || typeHint.contains("dynamic")
        if isLive, let stream = image["stream"] as? [String: Any], let h264 = stream["h264"] as? [Any] {
            for (entryIndex, rawEntry) in h264.enumerated() {
                guard let entry = rawEntry as? [String: Any] else { continue }
                let values: [(String, Any?)] = [
                    ("masterUrl", entry["masterUrl"] ?? entry["master_url"] ?? entry["url"]),
                    ("backupUrls", entry["backupUrls"] ?? entry["backup_urls"]),
                ]
                for (field, value) in values {
                    live += ProviderParsing.mediaURLs(in: value).enumerated().map { mirror, url in
                        let mirrorIndex = field == "masterUrl" ? 0 : mirror + 1
                        return VideoVariant(
                            id: "xhs-live-\(index)-\(entryIndex)-\(field)-\(mirror)", url: url,
                            codec: "h264", priority: 30,
                            headers: HTTPClient.defaultHeaders(referer: referer, purpose: .video),
                            sourceField: "stream.h264.\(field)", resourceID: resourceID,
                            watermarkRisk: xhsWatermarkRisk(url),
                            sourceTrust: hasExplicitWatermarkMarker(url) ? .watermarkedKnown : .originalProbable,
                            provenance: .xhsLiveMotion,
                            platform: .xiaohongshu,
                            mirrorGroupID: "xhs-live-\(index)-\(entryIndex)", mirrorIndex: mirrorIndex,
                            selectionVersion: Self.candidateSelectionVersion
                        )
                    }
                }
            }
        }
        return ImageAsset(
            id: "xhs-image-\(index)",
            index: index,
            width: width,
            height: height,
            resourceID: resourceID,
            candidates: combined,
            livePhotoVideoCandidates: ProviderParsing.rankVideoVariants(live),
            sourceArray: "note.imageList",
            resourcePath: resourcePath,
            resourceIdentityClass: selectedIdentity?.identityClass ?? .unknown,
            candidateVersion: String(Self.candidateSelectionVersion)
        )
    }

    func videoAsset(from note: [String: Any], referer: URL) -> VideoAsset? {
        guard let video = note["video"] as? [String: Any] else { return nil }
        let media = video["media"] as? [String: Any] ?? [:]
        let stream = media["stream"] as? [String: Any] ?? [:]
        let consumer = video["consumer"] as? [String: Any]
        let resourceID = ProviderParsing.firstText(video, keys: "videoId", "video_id", "id")
            ?? ProviderParsing.firstText(consumer, keys: "originVideoKey")
        let videoHeaders = HTTPClient.defaultHeaders(referer: referer, purpose: .video)
        var preview: [VideoVariant] = []
        var download: [VideoVariant] = []
        if let key = ProviderParsing.firstText(consumer, keys: "originVideoKey"),
           let originURL = legacyVideoURL(key) {
            let risk = xhsWatermarkRisk(originURL)
            let origin = VideoVariant(
                id: "xhs-video-origin-key",
                url: originURL,
                codec: "h264",
                priority: 0,
                headers: videoHeaders,
                sourceField: "video.consumer.originVideoKey",
                resourceID: resourceID,
                progressive: true,
                watermarkRisk: risk,
                sourceTrust: risk == .watermarkedKnown ? .watermarkedKnown : .originalStrong,
                provenance: .xhsOriginVideoKey,
                platform: .xiaohongshu,
                classifierReason: risk == .watermarkedKnown ? ["explicit_watermark_marker"] : ["origin_video_key"],
                status: risk == .watermarkedKnown ? "explicit_watermarked" : "eligible_playback",
                sourceStrategy: "xhs_origin_video_key",
                mirrorGroupID: "xhs-origin-video-key",
                mirrorIndex: 0,
                selectionVersion: Self.candidateSelectionVersion
            )
            preview.append(origin)
            download.append(origin)
        }
        let groups: [(String, Int, Int, String)] = [
            ("origin", 10, 10, "origin"), ("h264", 20, 20, "h264"),
            ("h265", 30, 30, "h265"), ("hevc", 32, 32, "h265"),
            ("av1", 40, 40, "av1"), ("mp4", 45, 45, "h264"), ("h266", 50, 50, "h266"),
        ]
        for (group, previewPriority, downloadPriority, defaultCodec) in groups {
            for (entryIndex, entry) in streamEntries(stream[group]).enumerated() {
                let width = ProviderParsing.firstInt(entry, keys: "width")
                let height = ProviderParsing.firstInt(entry, keys: "height")
                let bitrate = ProviderParsing.firstInt(entry, keys: "avgBitrate", "videoBitrate", "bitrate")
                let fps = ProviderParsing.firstInt(entry, keys: "fps", "FPS", "frameRate")
                let dataSize = ProviderParsing.firstInt(entry, keys: "size", "data_size")
                let quality = ProviderParsing.firstText(entry, keys: "qualityType", "streamDesc")
                let codec = ProviderParsing.firstText(entry, keys: "videoCodec", "codec") ?? defaultCodec
                let fields: [(String, Any?)] = [
                    ("masterUrl", entry["masterUrl"] ?? entry["master_url"] ?? entry["url"]),
                    ("backupUrls", entry["backupUrls"] ?? entry["backup_urls"]),
                ]
                for (field, value) in fields {
                    for (mirror, url) in ProviderParsing.mediaURLs(in: value).enumerated() {
                        let mirrorIndex = field == "masterUrl" ? 0 : mirror + 1
                        let commonID = "xhs-video-\(group)-\(entryIndex)-\(field)-\(mirror)"
                        let progressive = !isHLS(url)
                        let sourceField = "video.media.stream.\(group).\(field)"
                        let provenance: CandidateProvenance = group == "origin"
                            ? .xhsStreamOrigin
                            : (field == "backupUrls" ? .xhsStreamBackup : .xhsStreamMaster)
                        let risk = xhsWatermarkRisk(url)
                        let common = VideoVariant(
                            id: commonID, url: url, quality: quality, width: width, height: height,
                            codec: codec, bitrate: bitrate, fps: fps, dataSize: dataSize,
                            priority: previewPriority, headers: videoHeaders, sourceField: sourceField,
                            resourceID: resourceID, progressive: progressive, watermarkRisk: risk,
                            sourceTrust: risk == .watermarkedKnown ? .watermarkedKnown : .originalStrong,
                            provenance: provenance,
                            platform: .xiaohongshu,
                            classifierReason: risk == .watermarkedKnown ? ["explicit_watermark_marker"] : [group == "origin" ? "stream_origin" : "stream_transcode"],
                            status: risk == .watermarkedKnown ? "explicit_watermarked" : "eligible_playback",
                            sourceStrategy: group == "origin" ? "xhs_stream_origin" : "xhs_stream_transcode",
                            mirrorGroupID: "xhs-stream-\(group)-\(entryIndex)",
                            qualityGroupID: "xhs-stream-\(group)-\(entryIndex)",
                            mirrorIndex: mirrorIndex,
                            selectionVersion: Self.candidateSelectionVersion
                        )
                        preview.append(common)
                        var downloadCandidate = common
                        downloadCandidate.id += "-download"
                        downloadCandidate.priority = downloadPriority
                        download.append(downloadCandidate)
                    }
                }
            }
        }
        preview = ProviderParsing.rankVideoVariants(
            VideoCandidatePolicy.selectable(preview, platform: .xiaohongshu), limit: 24
        )
        download = ProviderParsing.rankVideoVariants(
            VideoCandidatePolicy.selectable(download, platform: .xiaohongshu), limit: 24
        )
        guard !preview.isEmpty else { return nil }
        let imageHeaders = HTTPClient.defaultHeaders(referer: referer, purpose: .image)
        var posters: [ImageCandidate] = []
        if let image = video["image"] as? [String: Any] {
            for (field, priority) in [("urlDefault", 10), ("url", 20)] {
                posters += ProviderParsing.mediaURLs(in: image[field], forceHTTPS: true).enumerated().map { index, url in
                    ImageCandidate(id: "xhs-video-poster-\(field)-\(index)", url: url, priority: priority, headers: imageHeaders, sourceField: "video.image.\(field)")
                }
            }
        }
        posters += ProviderParsing.mediaURLs(in: media["videoFirstFrame"], forceHTTPS: true).enumerated().map { index, url in
            ImageCandidate(id: "xhs-video-first-frame-\(index)", url: url, priority: 15, headers: imageHeaders, sourceField: "video.media.videoFirstFrame")
        }
        if let imageList = note["imageList"] as? [Any] ?? note["image_list"] as? [Any] {
            for (imageIndex, rawImage) in imageList.enumerated() {
                guard let image = rawImage as? [String: Any] else { continue }
                let before = posters.count
                for (field, priority) in [("urlDefault", 30), ("urlPre", 40), ("url", 50)] {
                    posters += ProviderParsing.mediaURLs(in: image[field], forceHTTPS: true).enumerated().map { index, url in
                        ImageCandidate(id: "xhs-gallery-poster-\(imageIndex)-\(field)-\(index)", url: url, priority: priority, headers: imageHeaders, sourceField: "imageList[\(imageIndex)].\(field)")
                    }
                }
                if posters.count > before { break }
            }
        }
        return VideoAsset(
            id: resourceID ?? "xiaohongshu-video",
            duration: ProviderParsing.firstInt(video, keys: "videoDuration", "duration").map(Double.init),
            width: preview.compactMap(\.width).max(),
            height: preview.compactMap(\.height).max(),
            variants: preview,
            downloadVariants: download,
            posterCandidates: ProviderParsing.rankImageCandidates(posters),
            resourceID: resourceID,
            candidateVersion: "xiaohongshu-video-v4",
            diagnosticVariants: ProviderParsing.rankVideoVariants(preview + download, limit: 48)
        )
    }

    private func isHLS(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "m3u8"
            || url.absoluteString.lowercased().contains(".m3u8?")
    }

    private func legacyVideoURL(_ key: String) -> URL? {
        let clean = key.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !clean.isEmpty,
              !clean.contains(".."),
              !clean.contains("\\"),
              !clean.contains(":")
        else { return nil }
        return URL(string: "https://sns-video-bd.xhscdn.com/\(clean)")
    }

    func resourceToken(from url: URL) -> String? {
        guard let identity = resourceIdentity(from: url, sourceField: "url"),
              identity.identityClass.isHighConfidenceOriginal
        else { return nil }
        return identity.resourcePath
    }

    private func tokenCandidates(_ token: String) -> [(name: String, url: URL)] {
        guard safeToken(token) else { return [] }
        return [
            ("sns-img-bd", URL(string: "https://sns-img-bd.xhscdn.com/\(token)")!),
            ("ci-2-w-png", URL(string: "https://ci.xiaohongshu.com/\(token)?imageView2/2/w/format/png")!),
            ("ci-png", URL(string: "https://ci.xiaohongshu.com/\(token)?imageView2/format/png")!),
            ("ci-jpeg", URL(string: "https://ci.xiaohongshu.com/\(token)?imageView2/format/jpeg")!),
            ("sns-img-hw", URL(string: "https://sns-img-hw.xhscdn.com/\(token)")!),
            ("sns-img-qc", URL(string: "https://sns-img-qc.xhscdn.com/\(token)")!),
            ("sns-img-al", URL(string: "https://sns-img-al.xhscdn.com/\(token)")!),
        ]
    }

    private func rawImageURLCandidates(from image: [String: Any]) -> [RawImageURLCandidate] {
        var result: [RawImageURLCandidate] = []
        var seen: Set<String> = []
        var order = 0
        var nodes = 0
        func walk(_ value: Any, path: String, depth: Int) {
            nodes += 1
            guard depth <= 5, nodes <= 300 else { return }
            if let text = value as? String,
               let url = ProviderParsing.normalizedMediaURL(text, forceHTTPS: true) {
                let host = PlatformRouter.normalizedHost(url)
                guard PlatformRouter.hostMatches(host, roots: ["xiaohongshu.com", "xhscdn.com"]),
                      host.contains("img") || host.contains("webpic") || host == "ci.xiaohongshu.com"
                else { return }
                if seen.insert(url.absoluteString).inserted {
                    result.append(RawImageURLCandidate(url: url, sourceField: path, sourceOrder: order))
                    order += 1
                }
            } else if let array = value as? [Any] {
                for (index, child) in array.enumerated() {
                    walk(child, path: "\(path)[\(index)]", depth: depth + 1)
                }
            } else if let dictionary = value as? [String: Any] {
                for key in dictionary.keys.sorted() {
                    if let child = dictionary[key] {
                        walk(child, path: path.isEmpty ? key : "\(path).\(key)", depth: depth + 1)
                    }
                }
            }
        }
        walk(image, path: "image", depth: 0)
        return result
    }

    private func resourceIdentity(from url: URL, sourceField: String) -> XHSResourceIdentity? {
        let host = PlatformRouter.normalizedHost(url)
        guard PlatformRouter.hostMatches(host, roots: ["xiaohongshu.com", "xhscdn.com"]),
              let encodedPath = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              let decoded = encodedPath.removingPercentEncoding
        else { return nil }
        return resourceIdentity(fromRawPath: decoded, sourceField: sourceField, host: host, url: url)
    }

    private func resourceIdentity(
        fromRawPath value: String,
        sourceField: String,
        host: String = "",
        url: URL? = nil
    ) -> XHSResourceIdentity? {
        let rawPath = value.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .split(separator: "!", maxSplits: 1).first.map(String.init) ?? ""
        guard safeToken(rawPath) else { return nil }
        let parts = rawPath.split(separator: "/").map(String.init)
        if let index = parts.firstIndex(where: { Self.resourceRoots.contains($0) }) {
            let root = parts[index]
            let identityClass: XHSResourceIdentityClass
            if root == "notes_pre_post" { identityClass = .notesPrePost }
            else if root == "spectrum" { identityClass = .spectrum }
            else { identityClass = .uhdr }
            return XHSResourceIdentity(
                resourcePath: parts[index...].joined(separator: "/"),
                identityClass: identityClass,
                sourceField: sourceField,
                host: host
            )
        }
        if let index = parts.firstIndex(where: { $0.lowercased().hasPrefix("1040") }) {
            return XHSResourceIdentity(resourcePath: parts[index...].joined(separator: "/"), identityClass: .direct1040, sourceField: sourceField, host: host)
        }
        if let index = parts.firstIndex(where: { $0.lowercased().hasPrefix("1000") }) {
            return XHSResourceIdentity(resourcePath: parts[index...].joined(separator: "/"), identityClass: .direct1000, sourceField: sourceField, host: host)
        }
        if parts.containsConsecutive(["110", "0"]) {
            return XHSResourceIdentity(resourcePath: rawPath, identityClass: .legacyDisplayPath, sourceField: sourceField, host: host)
        }
        if let last = parts.last,
           last.range(of: #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#, options: .regularExpression) != nil {
            return XHSResourceIdentity(resourcePath: last, identityClass: .uuidDisplayDerivative, sourceField: sourceField, host: host)
        }
        let lowerSource = sourceField.lowercased()
        if (lowerSource.contains("ori") || lowerSource.contains("raw") || lowerSource == "fileid"),
           let last = parts.last, safeToken(last), url?.query == nil {
            return XHSResourceIdentity(resourcePath: last, identityClass: .otherOriginalToken, sourceField: sourceField, host: host)
        }
        return XHSResourceIdentity(resourcePath: rawPath, identityClass: .unknown, sourceField: sourceField, host: host)
    }

    private func identityRank(_ identityClass: XHSResourceIdentityClass) -> Int {
        switch identityClass {
        case .notesPrePost: return 0
        case .spectrum: return 1
        case .uhdr: return 2
        case .direct1040: return 3
        case .direct1000: return 4
        case .otherOriginalToken: return 5
        case .unknown: return 6
        case .legacyDisplayPath: return 7
        case .uuidDisplayDerivative: return 8
        }
    }

    private func safeToken(_ token: String) -> Bool {
        guard !token.isEmpty, !token.hasPrefix("/"), !token.hasPrefix("\\"),
              !token.contains("\\"), !token.contains("://"),
              !token.contains("?"), !token.contains("#"),
              !token.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return false }
        return token.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private func isProcessedDisplayURL(_ url: URL) -> Bool {
        let host = PlatformRouter.normalizedHost(url)
        return host.contains("webpic") || url.absoluteString.contains("!")
    }

    private func xhsWatermarkRisk(_ url: URL) -> WatermarkRisk {
        hasExplicitWatermarkMarker(url) ? .watermarkedKnown : .cleanPreferred
    }

    private func hasExplicitWatermarkMarker(_ url: URL) -> Bool {
        let value = url.absoluteString.lowercased()
        let markers = ["watermark=1", "playwm", "/watermark/", "/mps/logo/", "owner_watermark"]
        return markers.contains(where: value.contains)
    }

    private func streamEntries(_ value: Any?, maximumDepth: Int = 5, maximumNodes: Int = 200) -> [[String: Any]] {
        var result: [[String: Any]] = []
        var nodes = 0
        func walk(_ current: Any?, depth: Int) {
            nodes += 1
            guard nodes <= maximumNodes, depth <= maximumDepth, let current else { return }
            if let array = current as? [Any] {
                for child in array { walk(child, depth: depth + 1) }
                return
            }
            guard let dictionary = current as? [String: Any] else { return }
            let mediaKeys: Set<String> = ["masterUrl", "master_url", "url", "backupUrls", "backup_urls"]
            if !Set(dictionary.keys).isDisjoint(with: mediaKeys) {
                result.append(dictionary)
                return
            }
            for child in dictionary.values where child is [Any] || child is [String: Any] {
                walk(child, depth: depth + 1)
            }
        }
        walk(value, depth: 0)
        return result
    }
}

private struct RawImageURLCandidate {
    let url: URL
    let sourceField: String
    let sourceOrder: Int
}

private struct XHSResourceIdentity {
    let resourcePath: String
    let identityClass: XHSResourceIdentityClass
    let sourceField: String
    let host: String
    var sourceOrder: Int = 0
}

private extension Array where Element == String {
    func firstConsecutiveIndex(of sequence: [String]) -> Int? {
        guard !sequence.isEmpty, count >= sequence.count else { return nil }
        for index in 0...(count - sequence.count) where Array(self[index..<(index + sequence.count)]) == sequence {
            return index
        }
        return nil
    }

    func containsConsecutive(_ sequence: [String]) -> Bool {
        firstConsecutiveIndex(of: sequence) != nil
    }
}

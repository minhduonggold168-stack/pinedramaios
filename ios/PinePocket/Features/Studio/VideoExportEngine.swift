import AVFoundation
import Foundation
import UIKit

enum VideoExportAspect: String, CaseIterable, Identifiable {
    case portrait = "9:16"
    case landscape = "16:9"
    case square = "1:1"

    var id: String { rawValue }

    func targetSize(resolution: String) -> CGSize {
        let shortEdge: CGFloat
        switch resolution.lowercased() {
        case "4k", "2160p": shortEdge = 2160
        case "720p": shortEdge = 720
        case "540p": shortEdge = 540
        default: shortEdge = 1080
        }
        switch self {
        case .portrait:
            return CGSize(width: shortEdge, height: (shortEdge * 16 / 9).rounded())
        case .landscape:
            return CGSize(width: (shortEdge * 16 / 9).rounded(), height: shortEdge)
        case .square:
            return CGSize(width: shortEdge, height: shortEdge)
        }
    }
}

struct VideoExportRequest {
    let sourceURL: URL
    let aspect: VideoExportAspect
    let trimStart: Double
    let trimEnd: Double
    let targetLUFS: Double
    let subtitleText: String
    let resolution: String
    let stripMetadata: Bool
}

struct VideoExportResult {
    let outputURL: URL
    let sha256: String
    let usedResolution: String
    let metadataStripped: Bool
    let selfHealAttempts: UInt32
    /// `false` on local iOS AVFoundation exports (uses linear gain approximation, not true EBU R128/LUFS).
    /// Route to PineDesk PC FFmpeg 2-pass `loudnorm` for true `-14 LUFS`.
    let loudnessNormalized: Bool
    let loudnessNote: String
}

/// AVFoundation video trim/reframe/audio-level/subtitle export engine with mandatory
/// QuickTime metadata scrubbing (default ON) and bounded Self-Healing (4K -> 1080p -> 720p, max 2/2).
enum VideoExportEngine {
    static func exportWithSelfHealing(
        request: VideoExportRequest,
        core: PinePocketCoreBridge = .shared,
        onStatus: ((String) -> Void)? = nil
    ) async throws -> VideoExportResult {
        var currentResolution = request.resolution
        var attempts: UInt32 = 0

        while true {
            do {
                return try await performExport(request: request, resolution: currentResolution, core: core)
            } catch {
                let paramsJSON = "{\"resolution\":\"\(currentResolution)\",\"aspect\":\"\(request.aspect.rawValue)\"}"
                let decision = try? core.computeSelfHeal(
                    errorKind: "oom_warning",
                    attemptUsed: attempts,
                    paramsJSON: paramsJSON
                )
                guard let decision, decision.action == "retry" else {
                    throw error
                }
                attempts = decision.attemptNext
                if let nextRes = decision.nextParams["resolution"]?.value as? String {
                    currentResolution = nextRes
                }
                onStatus?(decision.reason)
            }
        }
    }

    static func performExport(
        request: VideoExportRequest,
        resolution: String,
        core: PinePocketCoreBridge = .shared
    ) async throws -> VideoExportResult {
        let asset = AVURLAsset(url: request.sourceURL)
        let duration = try await asset.load(.duration)
        let totalSeconds = max(0.1, CMTimeGetSeconds(duration))
        let start = max(0.0, min(request.trimStart, totalSeconds - 0.1))
        let end = max(start + 0.1, min(request.trimEnd, totalSeconds))

        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw NSError(domain: "com.pinepocket.studio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Không tạo được track video."])
        }
        let timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            end: CMTime(seconds: end, preferredTimescale: 600)
        )

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let srcVideo = videoTracks.first else {
            throw NSError(domain: "com.pinepocket.studio", code: 2, userInfo: [NSLocalizedDescriptionKey: "Tệp nguồn không có luồng video."])
        }
        try compVideo.insertTimeRange(timeRange, of: srcVideo, at: .zero)

        let naturalSize = try await srcVideo.load(.naturalSize)
        let preferredTransform = try await srcVideo.load(.preferredTransform)
        let orientedRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let srcW = max(1, abs(orientedRect.width))
        let srcH = max(1, abs(orientedRect.height))
        let renderSize = request.aspect.targetSize(resolution: resolution)

        let videoComp = AVMutableVideoComposition()
        videoComp.renderSize = renderSize
        videoComp.frameDuration = CMTime(value: 1, timescale: 30)

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compVideo)

        let scale = max(renderSize.width / srcW, renderSize.height / srcH)
        let tx = (renderSize.width - srcW * scale) / 2.0
        let ty = (renderSize.height - srcH * scale) / 2.0
        let normalizedTransform = preferredTransform
            .concatenating(CGAffineTransform(translationX: -orientedRect.origin.x, y: -orientedRect.origin.y))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: tx, y: ty))
        layerInstruction.setTransform(normalizedTransform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        videoComp.instructions = [instruction]

        // Burn-in subtitle layer if provided.
        let subText = request.subtitleText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !subText.isEmpty {
            let parentLayer = CALayer()
            let videoLayer = CALayer()
            parentLayer.frame = CGRect(origin: .zero, size: renderSize)
            videoLayer.frame = CGRect(origin: .zero, size: renderSize)
            parentLayer.addSublayer(videoLayer)

            let textLayer = CATextLayer()
            textLayer.string = subText
            textLayer.alignmentMode = .center
            textLayer.isWrapped = true
            textLayer.fontSize = max(24, renderSize.width * 0.042)
            textLayer.foregroundColor = UIColor.white.cgColor
            textLayer.backgroundColor = UIColor.black.withAlphaComponent(0.55).cgColor
            textLayer.cornerRadius = 8
            textLayer.frame = CGRect(
                x: renderSize.width * 0.08,
                y: renderSize.height * 0.08,
                width: renderSize.width * 0.84,
                height: max(56, renderSize.height * 0.12)
            )
            parentLayer.addSublayer(textLayer)
            videoComp.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: parentLayer)
        }

        // Local AVFoundation fallback applies a fixed linear gain estimate (NOT true EBU R128 LUFS metering).
        // True 2-pass loudnorm (-14 LUFS) runs on PineDesk PC via FFmpeg.
        var audioMix: AVMutableAudioMix?
        var appliedGainApprox = false
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        if let srcAudio = audioTracks.first,
           let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try compAudio.insertTimeRange(timeRange, of: srcAudio, at: .zero)
            let gainLinear = Float(max(0.2, min(1.5, pow(10.0, (request.targetLUFS - (-16.0)) / 20.0))))
            let params = AVMutableAudioMixInputParameters(track: compAudio)
            params.setVolume(gainLinear, at: .zero)
            let mix = AVMutableAudioMix()
            mix.inputParameters = [params]
            audioMix = mix
            appliedGainApprox = true
        }

        let presetName: String
        switch resolution.lowercased() {
        case "4k", "2160p": presetName = AVAssetExportPreset3840x2160
        case "720p", "540p": presetName = AVAssetExportPreset1280x720
        default: presetName = AVAssetExportPreset1920x1080
        }

        guard let session = AVAssetExportSession(asset: composition, presetName: presetName) else {
            throw NSError(domain: "com.pinepocket.studio", code: 3, userInfo: [NSLocalizedDescriptionKey: "Không khởi tạo được AVAssetExportSession."])
        }

        let outName = "pinepocket_export_\(Int(Date().timeIntervalSince1970)).mp4"
        let outURL = SandboxStorage.shared.exportURL(filename: outName)
        try? FileManager.default.removeItem(at: outURL)

        session.outputURL = outURL
        session.outputFileType = .mp4
        session.videoComposition = videoComp
        session.audioMix = audioMix
        session.shouldOptimizeForNetworkUse = true

        if request.stripMetadata {
            // Clears all QuickTime GPS / device / creation metadata on export.
            session.metadata = []
            session.metadataItemFilter = AVMetadataItemFilter.forSharing()
        }

        await session.export()

        guard session.status == .completed else {
            throw session.error ?? NSError(domain: "com.pinepocket.studio", code: 4, userInfo: [NSLocalizedDescriptionKey: "Xuất video thất bại."])
        }

        let fileSize = (try? outURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard FileManager.default.fileExists(atPath: outURL.path), fileSize > 0 else {
            throw NSError(domain: "com.pinepocket.studio", code: 5, userInfo: [NSLocalizedDescriptionKey: "Tệp video xuất ra không tồn tại hoặc rỗng (0 byte)."])
        }

        SandboxStorage.shared.markExcludedFromBackup(outURL)
        let sha = (try? core.sha256File(path: outURL.path)) ?? ""
        let loudnessNote = appliedGainApprox
            ? "Xuất cục bộ chỉ ước lượng gain tuyến tính (chưa đo LUFS thật). Gửi sang PineDesk PC để chuẩn hóa -14 LUFS."
            : "Tệp không có luồng âm thanh."

        return VideoExportResult(
            outputURL: outURL,
            sha256: sha,
            usedResolution: resolution,
            metadataStripped: request.stripMetadata,
            selfHealAttempts: 0,
            loudnessNormalized: false,
            loudnessNote: loudnessNote
        )
    }
}

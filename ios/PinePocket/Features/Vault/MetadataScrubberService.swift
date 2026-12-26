import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct MetadataScrubComparison: Identifiable {
    let id = UUID()
    let filename: String
    let outputURL: URL
    let beforeTags: [String]
    let afterTags: [String]
    let bytesBefore: Int
    let bytesAfter: Int
    let sha256After: String
}

/// 1-tap Metadata Scrubber using Rust JPEG/PNG segment stripping,
/// ImageIO fallback (HEIC/WebP), and AVAssetExportSession QuickTime stripping for videos.
enum MetadataScrubberService {
    static func scrubImageData(_ data: Data, originalFilename: String, core: PinePocketCoreBridge = .shared) throws -> MetadataScrubComparison {
        let ext = (originalFilename as NSString).pathExtension.lowercased()
        let baseName = ((originalFilename as NSString).deletingPathExtension as NSString).lastPathComponent
        let cleanFilename = "\(baseName)_clean.\(ext.isEmpty ? "jpg" : ext)"

        let tmpInput = FileManager.default.temporaryDirectory.appendingPathComponent("pp_raw_\(UUID().uuidString).\(ext.isEmpty ? "jpg" : ext)")
        try data.write(to: tmpInput)
        defer { try? FileManager.default.removeItem(at: tmpInput) }

        let outputURL = SandboxStorage.shared.exportURL(filename: cleanFilename)
        try? FileManager.default.removeItem(at: outputURL)

        if ["jpg", "jpeg", "png"].contains(ext),
           let rep = try? core.scrubImageFile(inputPath: tmpInput.path, outputPath: outputURL.path) {
            SandboxStorage.shared.markExcludedFromBackup(outputURL)
            let afterRep = try? core.inspectMediaFile(path: outputURL.path)
            return MetadataScrubComparison(
                filename: cleanFilename,
                outputURL: outputURL,
                beforeTags: rep.removedTags.isEmpty ? detectImageIOTags(at: tmpInput) : rep.removedTags,
                afterTags: afterRep?.removedTags ?? [],
                bytesBefore: rep.bytesBefore,
                bytesAfter: rep.bytesAfter,
                sha256After: rep.sha256After
            )
        }

        // ImageIO fallback for HEIC / other iOS native image formats: re-encode stripping EXIF/GPS/TIFF/MakerApple.
        let beforeTags = detectImageIOTags(at: tmpInput)
        guard let source = CGImageSourceCreateWithURL(tmpInput as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw NSError(domain: "com.pinepocket.scrub", code: 1, userInfo: [NSLocalizedDescriptionKey: "Không đọc được dữ liệu ảnh."])
        }
        let targetType: CFString = ext == "png" ? UTType.png.identifier as CFString : UTType.jpeg.identifier as CFString
        guard let dest = CGImageDestinationCreateWithURL(outputURL as CFURL, targetType, 1, nil) else {
            throw NSError(domain: "com.pinepocket.scrub", code: 2, userInfo: [NSLocalizedDescriptionKey: "Không tạo được ảnh sạch metadata."])
        }
        let cleanProps: [CFString: Any] = [
            kCGImagePropertyExifDictionary: kCFNull as Any,
            kCGImagePropertyGPSDictionary: kCFNull as Any,
            kCGImagePropertyTIFFDictionary: kCFNull as Any,
            kCGImagePropertyMakerAppleDictionary: kCFNull as Any,
            kCGImagePropertyIPTCDictionary: kCFNull as Any
        ]
        CGImageDestinationAddImage(dest, cgImage, cleanProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "com.pinepocket.scrub", code: 3, userInfo: [NSLocalizedDescriptionKey: "Xuất ảnh sạch thất bại."])
        }

        SandboxStorage.shared.markExcludedFromBackup(outputURL)
        let afterBytes = (try? Data(contentsOf: outputURL).count) ?? 0
        let sha = (try? core.sha256File(path: outputURL.path)) ?? ""
        return MetadataScrubComparison(
            filename: cleanFilename,
            outputURL: outputURL,
            beforeTags: beforeTags,
            afterTags: detectImageIOTags(at: outputURL),
            bytesBefore: data.count,
            bytesAfter: afterBytes,
            sha256After: sha
        )
    }

    static func scrubVideoData(_ data: Data, originalFilename: String, core: PinePocketCoreBridge = .shared) async throws -> MetadataScrubComparison {
        let baseName = ((originalFilename as NSString).deletingPathExtension as NSString).lastPathComponent
        let cleanFilename = "\(baseName)_clean.mp4"
        let tmpInput = FileManager.default.temporaryDirectory.appendingPathComponent("pp_vraw_\(UUID().uuidString).mov")
        try data.write(to: tmpInput)
        defer { try? FileManager.default.removeItem(at: tmpInput) }

        let beforeRep = try? core.inspectMediaFile(path: tmpInput.path)
        let outputURL = SandboxStorage.shared.exportURL(filename: cleanFilename)
        try? FileManager.default.removeItem(at: outputURL)

        let asset = AVURLAsset(url: tmpInput)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw NSError(domain: "com.pinepocket.scrub", code: 4, userInfo: [NSLocalizedDescriptionKey: "Không khởi tạo được bộ xóa metadata video."])
        }
        session.outputURL = outputURL
        session.outputFileType = .mp4
        session.metadata = []
        session.metadataItemFilter = AVMetadataItemFilter.forSharing()
        await session.export()

        guard session.status == .completed else {
            throw session.error ?? NSError(domain: "com.pinepocket.scrub", code: 5, userInfo: [NSLocalizedDescriptionKey: "Xóa metadata video thất bại."])
        }
        SandboxStorage.shared.markExcludedFromBackup(outputURL)
        let afterRep = try? core.inspectMediaFile(path: outputURL.path)
        let sha = (try? core.sha256File(path: outputURL.path)) ?? ""

        return MetadataScrubComparison(
            filename: cleanFilename,
            outputURL: outputURL,
            beforeTags: beforeRep?.removedTags ?? [],
            afterTags: afterRep?.removedTags ?? [],
            bytesBefore: data.count,
            bytesAfter: afterRep?.bytesAfter ?? 0,
            sha256After: sha
        )
    }

    private static func detectImageIOTags(at url: URL) -> [String] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return []
        }
        var found: [String] = []
        if props[kCGImagePropertyExifDictionary] != nil { found.append("EXIF") }
        if props[kCGImagePropertyGPSDictionary] != nil { found.append("GPS") }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            if tiff[kCGImagePropertyTIFFMake] != nil || tiff[kCGImagePropertyTIFFModel] != nil {
                found.append("DEVICE_MODEL")
            }
            if tiff[kCGImagePropertyTIFFDateTime] != nil {
                found.append("CREATION_DATE")
            }
        }
        if props[kCGImagePropertyIPTCDictionary] != nil { found.append("IPTC") }
        if props[kCGImagePropertyMakerAppleDictionary] != nil { found.append("MAKER_APPLE") }
        return found
    }
}

import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 把「静态图 + 实况视频」合成为 macOS 照片 App 能识别的 Live Photo 文件对。
///
/// 配对靠两处元数据里的同一个 UUID：
/// - 静态图（HEIC，编码失败时退回 JPEG）：Apple MakerApple 字典的 `17` 键；
/// - 动态视频（.mov）：`com.apple.quicktime.content.identifier`，外加一条
///   `com.apple.quicktime.still-image-time` timed metadata 轨标记静帧时刻。
///
/// 只做文件级操作：不重编码视频（透传原码流），失败时不动原始文件，由调用方保留兜底。
public enum LivePhotoComposer {
    public struct Result: Sendable, Equatable {
        public var stillPath: String
        public var moviePath: String

        public init(stillPath: String, moviePath: String) {
            self.stillPath = stillPath
            self.moviePath = moviePath
        }
    }

    /// 计算实况配对：返回 `[实况视频下标: 所属静态图下标]`。
    /// 按引擎输出顺序扫描，静态图与紧随其后的 `live` 成对；没有对应静态图的 `live` 不配对。
    public static func pairIndices(kinds: [String]) -> [Int: Int] {
        var unmatchedImages: [Int] = []
        var pairs: [Int: Int] = [:]
        for (index, kind) in kinds.enumerated() {
            if kind == "image" {
                unmatchedImages.append(index)
            } else if kind == "live", let imageIndex = unmatchedImages.popLast() {
                pairs[index] = imageIndex
            }
        }
        return pairs
    }

    /// 合成一对文件。成对文件与静态图同名：`<base>.heic` + `<base>.mov`。
    ///
    /// - Returns: 成功时的成对路径；任何一步失败都返回 nil，原始文件保持不变。
    public static func compose(
        stillImage: String,
        liveVideo: String,
        identifier: String = UUID().uuidString
    ) async -> Result? {
        await Task.detached(priority: .userInitiated) {
            await composeAsync(stillImage: stillImage, liveVideo: liveVideo, identifier: identifier)
        }.value
    }

    // MARK: - 文件编排

    static func composeAsync(stillImage: String, liveVideo: String, identifier: String) async -> Result? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: stillImage), fm.fileExists(atPath: liveVideo) else {
            Log.warning("实况合成跳过：源文件不存在 \(stillImage) / \(liveVideo)")
            return nil
        }
        let stillURL = URL(fileURLWithPath: stillImage)
        let liveURL = URL(fileURLWithPath: liveVideo)
        let directory = stillURL.deletingLastPathComponent()
        let base = stillURL.deletingPathExtension()
        let movieDest = base.appendingPathExtension("mov")
        // 绝不覆盖已有文件（与容器规整同一策略）：目标存在就保留原始产物。
        guard !fm.fileExists(atPath: movieDest.path) else {
            Log.warning("实况合成跳过：目标已存在 \(movieDest.path)")
            return nil
        }

        let token = UUID().uuidString
        let tempMovie = directory.appendingPathComponent(".liuying-live-\(token).mov")
        guard await writeMovie(source: liveURL, destination: tempMovie, identifier: identifier) else {
            try? fm.removeItem(at: tempMovie)
            Log.warning("实况合成失败：无法写入动态视频 \(liveURL.lastPathComponent)")
            return nil
        }

        guard
            let still = writeStill(
                stillURL: stillURL, base: base, identifier: identifier, token: token
            )
        else {
            try? fm.removeItem(at: tempMovie)
            Log.warning("实况合成失败：无法写入静态图 \(stillURL.lastPathComponent)")
            return nil
        }

        do {
            try fm.moveItem(at: tempMovie, to: movieDest)
        } catch {
            try? fm.removeItem(at: tempMovie)
            try? fm.removeItem(at: still.tempURL)
            Log.warning("实况合成失败：落位动态视频失败 \(error.localizedDescription)")
            return nil
        }

        let stillDest = still.destinationURL
        do {
            if fm.fileExists(atPath: stillDest.path) {
                // 只有「目标就是原始静图本身」（如原图已是 jpg，走 JPEG 回退）才允许替换。
                guard stillDest.path == stillImage else {
                    try? fm.removeItem(at: movieDest)
                    try? fm.removeItem(at: still.tempURL)
                    Log.warning("实况合成跳过：目标已存在 \(stillDest.path)")
                    return nil
                }
                _ = try fm.replaceItemAt(stillDest, withItemAt: still.tempURL)
            } else {
                try fm.moveItem(at: still.tempURL, to: stillDest)
            }
        } catch {
            try? fm.removeItem(at: movieDest)
            try? fm.removeItem(at: still.tempURL)
            Log.warning("实况合成失败：落位静态图失败 \(error.localizedDescription)")
            return nil
        }

        // 清掉原始下载产物；与落位路径相同时（理论上只有源 jpg 走 JPEG 回退）不能删。
        if stillImage != stillDest.path {
            try? fm.removeItem(atPath: stillImage)
        }
        if liveVideo != movieDest.path {
            try? fm.removeItem(atPath: liveVideo)
        }
        Log.info("已合成实况照片：\(stillDest.lastPathComponent) + \(movieDest.lastPathComponent)")
        return Result(stillPath: stillDest.path, moviePath: movieDest.path)
    }

    // MARK: - 静态图（HEIC / JPEG + MakerApple 17）

    /// 把源图写成临时文件：优先 HEIC，ImageIO 不支持 HEIC 编码时退回 JPEG。
    private static func writeStill(
        stillURL: URL, base: URL, identifier: String, token: String
    ) -> (tempURL: URL, destinationURL: URL)? {
        let directory = base.deletingLastPathComponent()
        let candidates = [
            ("heic", UTType.heic.identifier),
            ("jpg", UTType.jpeg.identifier),
        ]
        for (ext, type) in candidates {
            let destination = base.appendingPathExtension(ext)
            let temp = directory.appendingPathComponent(".liuying-live-\(token).\(ext)")
            try? FileManager.default.removeItem(at: temp)
            if writeStillImage(
                source: stillURL, destination: temp, type: type, identifier: identifier
            ) {
                return (temp, destination)
            }
            try? FileManager.default.removeItem(at: temp)
        }
        return nil
    }

    static func writeStillImage(
        source: URL, destination: URL, type: String, identifier: String
    ) -> Bool {
        guard let src = CGImageSourceCreateWithURL(source as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else {
            return false
        }
        guard
            let dest = CGImageDestinationCreateWithURL(
                destination as CFURL, type as CFString, 1, nil
            )
        else {
            return false
        }
        var props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.95,
            // 配对标识：Live Photo 的静态图侧。
            kCGImagePropertyMakerAppleDictionary: ["17": identifier],
        ]
        if let srcProps = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let orientation = srcProps[kCGImagePropertyOrientation]
        {
            props[kCGImagePropertyOrientation] = orientation
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    // MARK: - 动态视频（MOV + content identifier + still-image-time）

    static func writeMovie(source: URL, destination: URL, identifier: String) async -> Bool {
        let asset = AVURLAsset(url: source)
        let videoTracks = try? await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks?.first else { return false }
        let audioTrack = (try? await asset.loadTracks(withMediaType: .audio))?.first

        let transform: CGAffineTransform
        do {
            transform = try await videoTrack.load(.preferredTransform)
        } catch {
            Log.warning("实况视频：读取轨道方向失败 \(error.localizedDescription)")
            return false
        }

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
        } catch {
            Log.warning("实况视频：无法创建 AVAssetWriter \(error.localizedDescription)")
            return false
        }

        // 配对标识：Live Photo 的视频侧。
        let identifierItem = AVMutableMetadataItem()
        identifierItem.identifier = .quickTimeMetadataContentIdentifier
        identifierItem.value = identifier as NSString
        identifierItem.extendedLanguageTag = "und"
        writer.metadata = [identifierItem]

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil)
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = transform
        guard writer.canAdd(videoInput) else { return false }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if audioTrack != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }

        // still-image-time timed metadata 轨：相册靠它确定静帧时刻，缺了就不触发实况。
        let specification: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String:
                "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String:
                "com.apple.metadata.datatype.int8",
        ]
        var metadataDesc: CMFormatDescription?
        let descStatus = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [specification] as CFArray,
            formatDescriptionOut: &metadataDesc
        )
        guard descStatus == noErr, let metadataDesc else { return false }
        let metadataInput = AVAssetWriterInput(
            mediaType: .metadata, outputSettings: nil, sourceFormatHint: metadataDesc
        )
        metadataInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(metadataInput) else { return false }
        writer.add(metadataInput)
        let metadataAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metadataInput)

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            return false
        }
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { return false }
        reader.add(videoOutput)
        var audioOutput: AVAssetReaderTrackOutput?
        if let audioTrack {
            let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            if reader.canAdd(output) {
                reader.add(output)
                audioOutput = output
            }
        }

        guard writer.startWriting() else {
            Log.warning("实况视频：startWriting 失败 \(writer.error?.localizedDescription ?? "")")
            return false
        }
        guard reader.startReading() else {
            writer.cancelWriting()
            return false
        }
        writer.startSession(atSourceTime: .zero)

        let stillTimeItem = AVMutableMetadataItem()
        stillTimeItem.keySpace = .quickTimeMetadata
        stillTimeItem.key = "com.apple.quicktime.still-image-time" as NSString
        stillTimeItem.value = NSNumber(value: Int8(0))
        stillTimeItem.dataType = "com.apple.metadata.datatype.int8"
        let stillGroup = AVTimedMetadataGroup(
            items: [stillTimeItem],
            timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 600))
        )
        guard metadataAdaptor.append(stillGroup) else {
            Log.warning("实况视频：写入 still-image-time 失败")
            writer.cancelWriting()
            return false
        }
        metadataInput.markAsFinished()

        guard drain(input: videoInput, output: videoOutput, reader: reader) else {
            writer.cancelWriting()
            return false
        }
        if let audioInput {
            if let audioOutput {
                guard drain(input: audioInput, output: audioOutput, reader: reader) else {
                    writer.cancelWriting()
                    return false
                }
            } else {
                audioInput.markAsFinished()
            }
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        guard writer.status == .completed else {
            Log.warning("实况视频：finishWriting 失败 \(writer.error?.localizedDescription ?? "")")
            return false
        }
        return true
    }

    /// 同步拉取样本写入 writer（非实时模式）。`copyNextSampleBuffer` 返回 nil 即 EOF。
    private static func drain(
        input: AVAssetWriterInput, output: AVAssetReaderTrackOutput, reader: AVAssetReader
    ) -> Bool {
        while true {
            var waited = 0
            while !input.isReadyForMoreMediaData {
                if reader.status == .failed || reader.status == .cancelled { return false }
                waited += 1
                // 上限约 10s：writer 出错时 isReadyForMoreMediaData 可能一直为 false。
                if waited > 5_000 { return false }
                Thread.sleep(forTimeInterval: 0.002)
            }
            guard let sample = output.copyNextSampleBuffer() else { break }
            guard input.append(sample) else { return false }
        }
        input.markAsFinished()
        return reader.status != .failed
    }
}

import AVFoundation
import CoreGraphics
import CoreMedia
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import LiuYingCore

final class LivePhotoComposerTests: XCTestCase {
    private let identifier = "11111111-2222-3333-4444-555555555555"

    // MARK: - 配对

    func testPairIndicesPairsImagesWithFollowingLive() {
        let pairs = LivePhotoComposer.pairIndices(
            kinds: ["image", "live", "image", "image", "live"]
        )
        XCTAssertEqual(pairs, [1: 0, 4: 3])
    }

    func testPairIndicesIgnoresOrphanLive() {
        XCTAssertEqual(LivePhotoComposer.pairIndices(kinds: ["live", "image"]), [:])
        XCTAssertEqual(
            LivePhotoComposer.pairIndices(kinds: ["image", "live", "live"]),
            [1: 0]
        )
    }

    // MARK: - 合成

    func testComposeProducesRecognizablePair() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let still = directory.appendingPathComponent("标题 - 01 - 图片 #1.jpg")
        let live = directory.appendingPathComponent("标题 - 02 - 图片 #1 · 实况.mp4")
        try TestMedia.writeStill(to: still, width: 160, height: 192)
        try TestMedia.writeMovie(to: live, width: 160, height: 192)

        let result = try await unwrapAsync(
            await LivePhotoComposer.compose(
                stillImage: still.path, liveVideo: live.path, identifier: identifier
            ),
            "合成应成功"
        )

        // 同名成对：<base>.heic（或 jpg 回退）+ <base>.mov
        XCTAssertEqual(
            URL(fileURLWithPath: result.moviePath).deletingPathExtension().lastPathComponent,
            "标题 - 01 - 图片 #1"
        )
        XCTAssertEqual(URL(fileURLWithPath: result.moviePath).pathExtension, "mov")
        XCTAssertEqual(URL(fileURLWithPath: result.stillPath).pathExtension, "heic")
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.stillPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.moviePath))
        // 原始下载产物已清理
        XCTAssertFalse(FileManager.default.fileExists(atPath: still.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))

        // 静态图：MakerApple 17 = identifier
        let stillProps = try TestMedia.imageProperties(at: URL(fileURLWithPath: result.stillPath))
        let makerApple = stillProps[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any]
        XCTAssertEqual(makerApple?["17"] as? String, identifier)

        // 动态视频：content identifier 元数据
        let asset = AVURLAsset(url: URL(fileURLWithPath: result.moviePath))
        let metadata = try await asset.load(.metadata)
        let contentID = metadata.first { $0.identifier == .quickTimeMetadataContentIdentifier }
        let value = try await contentID?.load(.value)
        XCTAssertEqual(value as? String, identifier)

        // 有且仅有一条 still-image-time timed metadata 轨，且带一条样本
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(videoTracks.count, 1)
        let metadataTracks = try await asset.loadTracks(withMediaType: .metadata)
        XCTAssertEqual(metadataTracks.count, 1)
        if let track = metadataTracks.first {
            let formats = try await track.load(.formatDescriptions)
            let ids = formats.flatMap { description -> [String] in
                (CMMetadataFormatDescriptionGetIdentifiers(description) as? [String]) ?? []
            }
            XCTAssertTrue(
                ids.contains("mdta/com.apple.quicktime.still-image-time"),
                "timed metadata 轨标识不符：\(ids)"
            )
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            XCTAssertTrue(reader.canAdd(output))
            reader.add(output)
            let adaptor = AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: output)
            XCTAssertTrue(reader.startReading())
            var groups: [AVTimedMetadataGroup] = []
            while let group = adaptor.nextTimedMetadataGroup() { groups.append(group) }
            XCTAssertEqual(groups.count, 1)
            let item = groups.first?.items.first
            XCTAssertEqual(item?.key as? String, "com.apple.quicktime.still-image-time")
            XCTAssertEqual((item?.value as? NSNumber)?.intValue, 0)
        }
    }

    func testComposeRefusesToOverwriteExistingTarget() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let still = directory.appendingPathComponent("图片 #1.jpg")
        let live = directory.appendingPathComponent("图片 #1 · 实况.mp4")
        try TestMedia.writeStill(to: still, width: 160, height: 192)
        try TestMedia.writeMovie(to: live, width: 160, height: 192)
        // 同名 .mov 已存在：拒绝覆盖，原始文件保持不动
        let existing = directory.appendingPathComponent("图片 #1.mov")
        try Data("keep".utf8).write(to: existing)

        let result = await LivePhotoComposer.compose(
            stillImage: still.path, liveVideo: live.path, identifier: identifier
        )
        XCTAssertNil(result)
        XCTAssertTrue(FileManager.default.fileExists(atPath: still.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: live.path))
        XCTAssertEqual(try Data(contentsOf: existing), Data("keep".utf8))
    }

    func testComposeFailsWhenSourceMissing() async {
        let result = await LivePhotoComposer.compose(
            stillImage: "/nonexistent/a.jpg", liveVideo: "/nonexistent/a.mp4"
        )
        XCTAssertNil(result)
    }

    // MARK: - 视频库

    func testScannerHidesCompanionMovieAndKeepsStill() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = root.appendingPathComponent("作者", isDirectory: true)
        try FileManager.default.createDirectory(at: owner, withIntermediateDirectories: true)
        let base = "标题 - 01 - 图片 #1"
        try Data("heic".utf8).write(to: owner.appendingPathComponent("\(base).heic"))
        try Data("mov".utf8).write(to: owner.appendingPathComponent("\(base).mov"))
        // 没有同名静态图的 .mov 是普通视频，不能被误藏。
        try Data("mov".utf8).write(to: owner.appendingPathComponent("独立短片.mov"))
        try Data("jpg".utf8).write(to: owner.appendingPathComponent("标题 - 02 - 图片 #2.jpg"))

        let items = LibraryScanner.scanSync(root: root.path) ?? []
        let names = Set(items.map(\.fileName))
        XCTAssertTrue(names.contains("\(base).heic"))
        XCTAssertFalse(names.contains("\(base).mov"), "实况伴生 mov 不应单独出现")
        XCTAssertTrue(names.contains("独立短片.mov"))
        XCTAssertTrue(names.contains("标题 - 02 - 图片 #2.jpg"))
        XCTAssertTrue(items.first { $0.fileName == "\(base).heic" }?.isImage == true)
    }

    func testImageThumbnailUsesImageIO() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let still = directory.appendingPathComponent("still.jpg")
        let target = directory.appendingPathComponent("thumb.png")
        try TestMedia.writeStill(to: still, width: 160, height: 192)
        XCTAssertTrue(Thumbnailer.writeImageThumbnail(path: still.path, target: target.path, maxWidth: 64))
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(target as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
        let width = (props[kCGImagePropertyPixelWidth as String] as? Int) ?? 0
        let height = (props[kCGImagePropertyPixelHeight as String] as? Int) ?? 0
        XCTAssertEqual(max(width, height), 64, "缩略图应按最大边等比缩小")
    }

    // MARK: - 工具

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("liuying-livephoto-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private func unwrapAsync<T>(
    _ expression: @autoclosure () async throws -> T?, _ message: String = ""
) async throws -> T {
    let value = try await expression()
    return try XCTUnwrap(value, message)
}

/// 测试素材生成：最小 JPEG 与最小 H.264 mp4。
enum TestMedia {
    enum Failure: Error {
        case cannotCreateStill
        case cannotCreateMovie(String)
        case cannotEncodeFrame
    }

    static func writeStill(to url: URL, width: Int, height: Int) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let image = context.makeImage()
        else {
            throw Failure.cannotCreateStill
        }
        guard
            let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
            )
        else { throw Failure.cannotCreateStill }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.cannotCreateStill }
    }

    static func writeMovie(to url: URL, width: Int, height: Int, frames: Int = 6) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input, sourcePixelBufferAttributes: attributes
        )
        guard writer.canAdd(input) else { throw Failure.cannotCreateMovie("canAdd") }
        writer.add(input)
        guard writer.startWriting() else {
            throw Failure.cannotCreateMovie(writer.error?.localizedDescription ?? "startWriting")
        }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<frames {
            var waited = 0
            while !input.isReadyForMoreMediaData, waited < 2_000 {
                waited += 1
                Thread.sleep(forTimeInterval: 0.002)
            }
            guard let pool = adaptor.pixelBufferPool else { throw Failure.cannotEncodeFrame }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
            guard let pixelBuffer else { throw Failure.cannotEncodeFrame }
            guard
                adaptor.append(
                    pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)
                )
            else {
                throw Failure.cannotCreateMovie(writer.error?.localizedDescription ?? "append")
            }
        }
        input.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        semaphore.wait()
        guard writer.status == .completed else {
            throw Failure.cannotCreateMovie(writer.error?.localizedDescription ?? "finish")
        }
    }

    static func imageProperties(at url: URL) throws -> [String: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else {
            throw Failure.cannotCreateStill
        }
        return props
    }
}

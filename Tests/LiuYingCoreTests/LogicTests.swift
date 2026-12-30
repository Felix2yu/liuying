import XCTest
@testable import LiuYingCore

final class URLExtractorTests: XCTestCase {
    func testExtractsPlainVideoURL() {
        let urls = URLExtractor.extract(from: "看看这个 https://www.bilibili.com/video/BV1GJ411x7h7 不错")
        XCTAssertEqual(urls, ["https://www.bilibili.com/video/BV1GJ411x7h7"])
    }

    func testConcatenatedURLsWithoutNewlineAreSplit() {
        // iOS 快捷指令漏写换行时两条 URL 会粘成一条。负向前瞻就是为了这个。
        let text = "https://b23.tv/abc123https://b23.tv/def456"
        XCTAssertEqual(
            URLExtractor.extract(from: text),
            ["https://b23.tv/abc123", "https://b23.tv/def456"]
        )
    }

    func testStripsTrailingCJKPunctuation() {
        let cases: [(String, String)] = [
            ("https://b23.tv/abc123。", "https://b23.tv/abc123"),
            ("https://b23.tv/abc123，", "https://b23.tv/abc123"),
            ("https://b23.tv/abc123；", "https://b23.tv/abc123"),
            ("https://b23.tv/abc123）", "https://b23.tv/abc123"),
            ("https://b23.tv/abc123】", "https://b23.tv/abc123"),
            ("https://b23.tv/abc123.", "https://b23.tv/abc123"),
            ("https://b23.tv/abc123;", "https://b23.tv/abc123"),
            ("https://b23.tv/abc123)", "https://b23.tv/abc123"),
            ("https://b23.tv/abc123]", "https://b23.tv/abc123"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(URLExtractor.extract(from: input), [expected], "输入：\(input)")
        }
    }

    func testExtractsNonBilibiliURLsToo() {
        // 抓取面是所有 http(s) 链接；B 站之外的交给 Downie。
        let text = """
        https://www.youtube.com/watch?v=x
        https://www.xiaohongshu.com/explore/abc
        https://evil.com/bilibili.com
        """
        XCTAssertEqual(URLExtractor.extract(from: text).count, 3)
    }

    func testClassifiesBilibiliHosts() {
        XCTAssertTrue(URLExtractor.isBilibiliHost("https://b23.tv/abc"))
        XCTAssertTrue(URLExtractor.isBilibiliHost("https://www.bilibili.com/video/BV1GJ411x7h7"))
        XCTAssertTrue(URLExtractor.isBilibiliHost("https://bilibili.com/x"))
        XCTAssertTrue(URLExtractor.isBilibiliHost("https://bilibili.tv/zh/x"))
        XCTAssertTrue(URLExtractor.isBilibiliHost("https://t.bilibili.com/1276791191865655317"))
        XCTAssertFalse(URLExtractor.isBilibiliHost("https://m.bilibili.com/video/BV1"))
        XCTAssertFalse(URLExtractor.isBilibiliHost("https://www.xiaohongshu.com/explore/abc"))
        XCTAssertFalse(URLExtractor.isBilibiliHost("https://evil.com/bilibili.com"))
    }

    func testRejectsNonHTTPURLs() {
        let text = ["ftp://example.com/a", "file:///etc/passwd", "mailto:a@b.com"].joined(separator: " ")
        XCTAssertEqual(URLExtractor.extract(from: text), [])
    }

    func testAcceptsAllFourHosts() {
        let text = """
        https://b23.tv/a
        https://www.bilibili.com/video/BV1GJ411x7h7
        https://bilibili.com/video/BV1GJ411x7h7
        https://bilibili.tv/zh/video/BV1GJ411x7h7
        """
        XCTAssertEqual(URLExtractor.extract(from: text).count, 4)
    }

    func testUppercaseSchemeIsAccepted() {
        XCTAssertEqual(
            URLExtractor.extract(from: "HTTPS://B23.TV/abc123"),
            ["HTTPS://B23.TV/abc123"]
        )
    }

    func testDeduplicatesWithinOneCall() {
        let text = """
        https://b23.tv/abc123
        https://b23.tv/abc123
        """
        XCTAssertEqual(URLExtractor.extract(from: text), ["https://b23.tv/abc123"])
    }

    func testQueryStringAfterVideoPathIsKept() {
        let url = "https://www.bilibili.com/video/BV1GJ411x7h7?spm_id_from=333.999&vd_source=abc"
        XCTAssertEqual(URLExtractor.extract(from: url), [url])
    }

    func testNoURLsReturnsEmpty() {
        XCTAssertEqual(URLExtractor.extract(from: "今天天气不错\n没有链接"), [])
        XCTAssertEqual(URLExtractor.extract(from: ""), [])
    }
}

final class ShareLinkTransportTests: XCTestCase {
    func testRoundTripsURLWithQueryAndFragment() throws {
        let target = "https://example.com/watch?v=a%20b&list=1#t=3"
        let url = try XCTUnwrap(ShareLinkTransport.makeURL(text: "看看这个 \(target)"))
        XCTAssertEqual(url.scheme, "liuying")
        XCTAssertEqual(url.host, "share")
        XCTAssertEqual(ShareLinkTransport.text(from: url), target)
    }

    func testCarriesMultipleURLsFromSharedText() throws {
        let text = "https://b23.tv/abc123\nhttps://example.com/video/2"
        let url = try XCTUnwrap(ShareLinkTransport.makeURL(text: text))
        XCTAssertEqual(ShareLinkTransport.text(from: url), text)
    }

    func testRejectsInvalidTransportURLs() {
        let target = "https%3A%2F%2Fexample.com%2Fvideo"
        let invalid = [
            "liuying://other/share?url=\(target)",
            "https://share/share?url=\(target)",
            "liuying://share/other?url=\(target)",
            "liuying://share?url=file%3A%2F%2F%2Fetc%2Fpasswd",
            "liuying://share?url=\(target)&url=\(target)",
            "liuying://share",
            "liuying://user@share/share?url=\(target)",
            "liuying://share:123/share?url=\(target)",
            "liuying://share/share?url=\(target)#fragment",
        ]
        for value in invalid {
            XCTAssertNil(ShareLinkTransport.text(from: URL(string: value)!), value)
        }
    }
}

final class CanonicalKeyTests: XCTestCase {
    func testExtractsBVFromAnyForm() {
        XCTAssertEqual(
            CanonicalKey.localKey("https://www.bilibili.com/video/BV1GJ411x7h7?spm=x"),
            "BV1GJ411x7h7"
        )
        XCTAssertEqual(CanonicalKey.localKey("BV1GJ411x7h7"), "BV1GJ411x7h7")
    }

    func testExtractsAVWithBoundaries() {
        XCTAssertEqual(CanonicalKey.localKey("https://www.bilibili.com/video/av170001"), "av170001")
        XCTAssertEqual(CanonicalKey.localKey("https://www.bilibili.com/av170001?x=1"), "av170001")
        XCTAssertNil(CanonicalKey.localKey("https://www.bilibili.com/video/xav170001"))
    }

    func testShortLinkHasNoLocalKey() {
        XCTAssertNil(CanonicalKey.localKey("https://b23.tv/abc123"))
    }

    func testDynamicIDExtraction() {
        XCTAssertEqual(
            CanonicalKey.dynamicID(in: "https://t.bilibili.com/1276791191865655317"),
            "1276791191865655317"
        )
        XCTAssertEqual(
            CanonicalKey.dynamicID(in: "https://t.bilibili.com/1276791191865655317?share_source=copy"),
            "1276791191865655317"
        )
        // 非纯数字路径（活动页等）与非动态域名都不认。
        XCTAssertNil(CanonicalKey.dynamicID(in: "https://t.bilibili.com/blackboard/foo"))
        XCTAssertNil(CanonicalKey.dynamicID(in: "https://www.bilibili.com/1276791191865655317"))
        XCTAssertNil(CanonicalKey.dynamicID(in: "https://evil.com/t.bilibili.com/123"))
        // 动态链接本地抠不出 BV，去重键要靠 API 解析。
        XCTAssertNil(CanonicalKey.localKey("https://t.bilibili.com/1276791191865655317"))
    }

    func testBVIDExtractionFromRedirectTarget() {
        XCTAssertEqual(
            CanonicalKey.bvid(in: "https://www.bilibili.com/video/BV1p8nh61Efm/?share_source=copy"),
            "BV1p8nh61Efm"
        )
        XCTAssertNil(CanonicalKey.bvid(in: "https://www.bilibili.com/"))
    }

    func testBVRequiresAtLeastTenBodyChars() {
        XCTAssertNil(CanonicalKey.localKey("https://www.bilibili.com/video/BV1GJ411x7h"))
        // 旧版用 search 取前 12 个字符，更长的串按前缀识别，行为保持一致。
        XCTAssertEqual(CanonicalKey.localKey("https://www.bilibili.com/video/BV1GJ411x7h7x"), "BV1GJ411x7h7")
    }

    func testAudioOnlyKeySeparatesBilibiliModesOnly() {
        let biliURL = "https://www.bilibili.com/video/BV1GJ411x7h7?p=2"
        XCTAssertEqual(CanonicalKey.audioOnlyKey("BV1GJ411x7h7#p2", url: biliURL, audioOnly: false), "BV1GJ411x7h7#p2")
        XCTAssertEqual(CanonicalKey.audioOnlyKey("BV1GJ411x7h7#p2", url: biliURL, audioOnly: true), "BV1GJ411x7h7#p2#audio")
        XCTAssertEqual(
            CanonicalKey.audioOnlyKey("123", url: "https://x.com/i/status/123", audioOnly: true),
            "123"
        )
    }
}

final class BiliDlArgsTests: XCTestCase {
    private let url = "https://www.bilibili.com/video/BV1GJ411x7h7"

    func testDefaultArgvSnapshot() {
        let args = BiliDlArgs.build(
            config: BiliDlConfig(),
            url: url,
            downloadDir: "/Downloads/Bilibili",
            workDir: "/support/work/task-7",
            authFileExists: false,
            binaryPath: "/Applications/留影.app/Contents/MacOS/liuying-engine"
        )
        XCTAssertEqual(args, [
            "/Applications/留影.app/Contents/MacOS/liuying-engine",
            "--batch",
            url,
            "-d", "/Downloads/Bilibili",
            "--no-progress", "--no-color",
            "--tmp-dir", "/support/work/task-7",
            "-q", "127",
            "-aq", "30280",
            "--vcodec", "av1:copy",
            "--download-vcodec-priority", "av1,hevc,avc",
            "--output-format", "mp4",
            "-tp", "{owner_uname}/{title}",
            "--no-danmaku",
            "--no-subtitle",
            "--no-cover",
        ])
    }

    func testAudioOnlyAddsFlagForBilibili() {
        // 参数来自任务自身的 mediaMode，而不是全局 config.audioOnly。
        let args = BiliDlArgs.build(
            config: BiliDlConfig(), url: url, downloadDir: "/d",
            binaryPath: "liuying-engine", mediaMode: .audio
        )
        XCTAssertTrue(args.contains("-audio-only"))
    }

    func testGlobalAudioOnlyDoesNotLeakIntoArgs() {
        var config = BiliDlConfig()
        config.audioOnly = true
        let args = BiliDlArgs.build(
            config: config, url: url, downloadDir: "/d",
            binaryPath: "liuying-engine", mediaMode: .video
        )
        XCTAssertFalse(args.contains("-audio-only"))
    }

    func testAudioOnlyDoesNotAddFlagForOtherEmbeddedSites() {
        let otherURLs = [
            "https://x.com/i/status/123",
            "https://www.xiaohongshu.com/explore/abcdefabcdefabcdefabcdef",
            "https://www.douyin.com/video/123456789012345678",
        ]
        for otherURL in otherURLs {
            let args = BiliDlArgs.build(
                config: BiliDlConfig(), url: otherURL, downloadDir: "/d",
                binaryPath: "liuying-engine", mediaMode: .audio
            )
            XCTAssertFalse(args.contains("-audio-only"), otherURL)
        }
    }

    func testAllTogglesInverted() {
        var config = BiliDlConfig()
        config.downloadAllPages = false
        config.downloadDanmaku = true
        config.downloadSubtitle = true
        config.saveCover = true
        let args = BiliDlArgs.build(
            config: config, url: url, downloadDir: "/d",
            binaryPath: "liuying-engine"
        )
        XCTAssertFalse(args.contains("--batch"))
        XCTAssertFalse(args.contains("--no-danmaku"))
        XCTAssertFalse(args.contains("--no-subtitle"))
        XCTAssertTrue(args.contains("--save-cover"))
        XCTAssertFalse(args.contains("--tmp-dir"))
    }

    func testAuthFileFlagsOnlyWhenFileExists() {
        let without = BiliDlArgs.build(
            config: BiliDlConfig(), url: url, downloadDir: "/d", authFileExists: false, binaryPath: "liuying-engine"
        )
        XCTAssertFalse(without.contains("--auth-file"))
        XCTAssertFalse(without.contains("--auth-profile"))

        let with = BiliDlArgs.build(
            config: BiliDlConfig(), url: url, downloadDir: "/d", authFileExists: true, binaryPath: "liuying-engine"
        )
        XCTAssertTrue(with.contains("--auth-file"))
        XCTAssertTrue(with.contains("--auth-profile"))
        XCTAssertTrue(with.contains(AppIdentity.expand("~/.config/yutto/auth.toml")))
    }

    func testExtraArgsAppendedVerbatimAtEnd() {
        var config = BiliDlConfig()
        config.extraArgs = ["--proxy", "http://127.0.0.1:6152", "-n", "4"]
        let args = BiliDlArgs.build(
            config: config, url: url, downloadDir: "/d", binaryPath: "liuying-engine"
        )
        XCTAssertEqual(Array(args.suffix(4)), ["--proxy", "http://127.0.0.1:6152", "-n", "4"])
    }

    func testEmptyOptionalValuesAreOmitted() {
        var config = BiliDlConfig()
        config.vcodec = ""
        config.vcodecPriority = []
        config.outputFormat = ""
        config.subpathTemplate = ""
        config.videoQuality = 0
        config.audioQuality = 0
        let args = BiliDlArgs.build(config: config, url: url, downloadDir: "/d", binaryPath: "liuying-engine")
        for flag in ["--vcodec", "--download-vcodec-priority", "--output-format", "-tp", "-q", "-aq"] {
            XCTAssertFalse(args.contains(flag), "\(flag) 不该出现")
        }
    }
}

final class ContainerPolicyTests: XCTestCase {
    private let policy = ["av1": "mkv", "hevc": "mov", "avc": "mp4"]

    func testNormalizesAVCSpellings() {
        XCTAssertEqual(ContainerPolicy.normalizeVideoCodec("avc1"), "avc")
        XCTAssertEqual(ContainerPolicy.normalizeVideoCodec("H264"), "avc")
        XCTAssertEqual(ContainerPolicy.normalizeVideoCodec("HEVC"), "hevc")
        XCTAssertEqual(ContainerPolicy.normalizeVideoCodec("av1"), "av1")
    }

    func testAV1GoesToMKV() {
        XCTAssertEqual(
            ContainerPolicy.targetContainer(
                vcodec: "av1", acodec: "opus", policy: policy, currentExtension: "mp4"
            ),
            "mkv"
        )
    }

    func testHEVCGoesToMOV() {
        XCTAssertEqual(
            ContainerPolicy.targetContainer(
                vcodec: "hevc", acodec: "aac", policy: policy, currentExtension: "mp4"
            ),
            "mov"
        )
    }

    func testAVCStaysMP4() {
        XCTAssertNil(ContainerPolicy.targetContainer(
            vcodec: "h264", acodec: "aac", policy: policy, currentExtension: "mp4"
        ))
    }

    func testLosslessAudioForcesMKVForMP4Target() {
        XCTAssertEqual(
            ContainerPolicy.targetContainer(
                vcodec: "h264", acodec: "flac", policy: policy, currentExtension: "mp4"
            ),
            "mkv"
        )
        for codec in ContainerPolicy.losslessAudioCodecs {
            XCTAssertEqual(
                ContainerPolicy.targetContainer(
                    vcodec: "avc1", acodec: codec, policy: policy, currentExtension: "mp4"
                ),
                "mkv",
                codec
            )
        }
    }

    func testAlreadyCorrectExtensionReturnsNil() {
        XCTAssertNil(ContainerPolicy.targetContainer(
            vcodec: "av1", acodec: "opus", policy: policy, currentExtension: "MKV"
        ))
    }

    func testEmptyPolicyOrFailedProbeIsPassthrough() {
        XCTAssertNil(ContainerPolicy.targetContainer(
            vcodec: "av1", acodec: "opus", policy: [:], currentExtension: "mp4"
        ))
        XCTAssertNil(ContainerPolicy.targetContainer(
            vcodec: "", acodec: "aac", policy: policy, currentExtension: "mp4"
        ))
        XCTAssertNil(ContainerPolicy.targetContainer(
            vcodec: "vp9", acodec: "aac", policy: policy, currentExtension: "webm"
        ))
    }

    func testRemuxArgumentsForAV1() {
        let args = ContainerPolicy.remuxArguments(
            source: "/d/a.mp4", destination: "/d/a.mkv",
            videoCodec: "av1", audioCodec: "opus", targetExtension: "mkv"
        )
        XCTAssertEqual(args, ["-y", "-i", "/d/a.mp4", "-c:v", "copy", "-c:a", "copy", "/d/a.mkv"])
    }

    func testRemuxArgumentsForHEVCToMOV() {
        let args = ContainerPolicy.remuxArguments(
            source: "/d/a.mp4", destination: "/d/a.mov",
            videoCodec: "hevc", audioCodec: "aac", targetExtension: "mov"
        )
        XCTAssertEqual(
            args,
            ["-y", "-i", "/d/a.mp4", "-c:v", "copy", "-c:a", "copy", "-tag:v", "hvc1", "/d/a.mov"]
        )
    }

    func testRemuxArgumentsForMP4AddsFaststart() {
        let args = ContainerPolicy.remuxArguments(
            source: "/d/a.mkv", destination: "/d/a.mp4",
            videoCodec: "avc", audioCodec: "aac", targetExtension: "mp4"
        )
        XCTAssertEqual(args.suffix(3), ["-movflags", "+faststart", "/d/a.mp4"])
    }

    func testRemuxArgumentsTranscodesLosslessAudioOnlyForMP4Family() {
        let mp4 = ContainerPolicy.remuxArguments(
            source: "/d/a.mkv", destination: "/d/a.mp4",
            videoCodec: "avc", audioCodec: "flac", targetExtension: "mp4"
        )
        XCTAssertTrue(mp4.contains("-c:a"))
        XCTAssertTrue(mp4.contains("aac"))

        let mkv = ContainerPolicy.remuxArguments(
            source: "/d/a.mp4", destination: "/d/a.mkv",
            videoCodec: "av1", audioCodec: "flac", targetExtension: "mkv"
        )
        XCTAssertEqual(Array(mkv[5..<7]), ["-c:a", "copy"])
    }
}

final class LinkPrunerTests: XCTestCase {
    private let bv1 = "https://www.bilibili.com/video/BV1GJ411x7h7"
    private let bv2 = "https://www.bilibili.com/video/BV1p8nh61Efm"

    func testEmptyConsumedIsIdentity() {
        let text = "\(bv1)\n\(bv2)\n"
        let outcome = LinkPruner.prune(text: text, consumed: [])
        XCTAssertEqual(outcome.text, text)
        XCTAssertFalse(outcome.changed)
    }

    func testUnrelatedLinesAreByteIdentical() {
        let text = "第 1 行\n\(bv1)\n第 3 行有全角标点「测试」：ok\n\(bv2)"
        let outcome = LinkPruner.prune(text: text, consumed: [bv1])
        XCTAssertEqual(outcome.text, "第 1 行\n第 3 行有全角标点「测试」：ok\n\(bv2)")
        XCTAssertEqual(outcome.removedLines, 1)
    }

    func testSameURLOnTwoLinesBothRemoved() {
        let text = "\(bv1)\n中间\n\(bv1)\n"
        let outcome = LinkPruner.prune(text: text, consumed: [bv1])
        XCTAssertEqual(outcome.text, "中间\n")
        XCTAssertEqual(outcome.removedLines, 2)
    }

    func testCRLFIsPreserved() {
        let text = "a\r\n\(bv1)\r\nb\r\n"
        let outcome = LinkPruner.prune(text: text, consumed: [bv1])
        XCTAssertEqual(outcome.text, "a\r\nb\r\n")
        XCTAssertEqual(outcome.text.utf8.filter { $0 == 0x0D }.count, 2, "CR 不能被吞掉")
    }

    func testLoneCarriageReturnIsPreserved() {
        let text = "a\r\(bv1)\rb\r"
        let outcome = LinkPruner.prune(text: text, consumed: [bv1])
        XCTAssertEqual(outcome.text, "a\rb\r")
    }

    func testMixedLineEndingsAreEachPreserved() {
        let text = "a\n\(bv2)\r\nb\r"
        let outcome = LinkPruner.prune(text: text, consumed: [bv2])
        XCTAssertEqual(outcome.text, "a\nb\r")
    }

    func testBOMIsPreserved() {
        let text = "\u{FEFF}a\n\(bv1)\n"
        let outcome = LinkPruner.prune(text: text, consumed: [bv1])
        XCTAssertEqual(outcome.text, "\u{FEFF}a\n")
    }

    func testMissingFinalNewlineIsNotInvented() {
        let text = "a\n\(bv1)"
        let outcome = LinkPruner.prune(text: text, consumed: [bv1])
        XCTAssertEqual(outcome.text, "a\n")
    }

    func testURLInsideProseKeepsProse() {
        let text = "分享 \(bv1) 好看\n"
        let outcome = LinkPruner.prune(text: text, consumed: [bv1])
        XCTAssertEqual(outcome.text, "分享 好看\n")
        XCTAssertEqual(outcome.removedLines, 0)
        XCTAssertEqual(outcome.modifiedLines, 1)
        XCTAssertEqual(outcome.removedURLs, 1)
    }

    func testMixedConsumedAndKeptOnOneLine() {
        let text = "\(bv1) \(bv2)\n"
        let outcome = LinkPruner.prune(text: text, consumed: [bv1])
        XCTAssertEqual(outcome.text, "\(bv2)\n")
        XCTAssertEqual(outcome.removedURLs, 1)
    }

    func testCanonicalKeyMatchesURLWithParams() {
        let withParams = "https://www.bilibili.com/video/BV1GJ411x7h7?spm_id_from=333.999"
        let outcome = LinkPruner.prune(text: "\(withParams)\n", consumed: ["BV1GJ411x7h7"])
        XCTAssertEqual(outcome.text, "")
    }

    func testConsumedRawShortLinkIsRemoved() {
        let short = "https://b23.tv/abc123"
        let outcome = LinkPruner.prune(text: "\(short)\n\(bv1)\n", consumed: [short])
        XCTAssertEqual(outcome.text, "\(bv1)\n")
    }

    func testPreviewListsTouchedLines() {
        let text = "\(bv1)\n分享 \(bv2) 好看\n"
        let outcome = LinkPruner.prune(text: text, consumed: [bv1, bv2])
        XCTAssertEqual(outcome.previews.count, 2)
        XCTAssertEqual(outcome.removedLines, 1)
        XCTAssertEqual(outcome.modifiedLines, 1)
    }

    func testEmptyLinesAndWhitespaceOnlyLinesSurvive() {
        let text = "\n\n   \n\(bv1)\n\n"
        let outcome = LinkPruner.prune(text: text, consumed: [bv1])
        XCTAssertEqual(outcome.text, "\n\n   \n\n")
    }

    func testIndentedURLOnlyLineIsDroppedEntirely() {
        let outcome = LinkPruner.prune(text: "  \(bv1)  \nkeep\n", consumed: [bv1])
        XCTAssertEqual(outcome.text, "keep\n")
    }
}

final class TOMLReaderTests: XCTestCase {
    func testReadsProfileTable() {
        let text = """
        # yutto 登录态
        [profiles.default]
        sessdata = "abc%2C123"
        bili_jct = "deadbeef"
        updated_at = 1760000000
        """
        let tables = TOMLReader.parse(text)
        XCTAssertEqual(tables["profiles.default"]?["sessdata"], "abc%2C123")
        XCTAssertEqual(tables["profiles.default"]?["bili_jct"], "deadbeef")
        XCTAssertEqual(tables["profiles.default"]?["updated_at"], "1760000000")
    }

    func testCommentInsideQuotesIsNotAComment() {
        let tables = TOMLReader.parse(#"[a]"# + "\n" + #"k = "value # not comment""#)
        XCTAssertEqual(tables["a"]?["k"], "value # not comment")
    }

    func testValueContainingEqualsSign() {
        let tables = TOMLReader.parse("[a]\nk = \"x=y=z\"")
        XCTAssertEqual(tables["a"]?["k"], "x=y=z")
    }

    func testLiteralStringAndBareValue() {
        let tables = TOMLReader.parse("[a]\nlit = 'raw\\n'\nnum = 42\nflag = true")
        XCTAssertEqual(tables["a"]?["lit"], "raw\\n")
        XCTAssertEqual(tables["a"]?["num"], "42")
        XCTAssertEqual(tables["a"]?["flag"], "true")
    }

    func testNestedTablePath() {
        let tables = TOMLReader.parse("[basic]\ndir = \"/x\"\n\n[auth]\nauth_profile = \"p\"")
        XCTAssertEqual(tables["basic"]?["dir"], "/x")
        XCTAssertEqual(tables["auth"]?["auth_profile"], "p")
    }

    func testCRLFLineEndings() {
        let tables = TOMLReader.parse("[profiles.default]\r\nsessdata = \"S\"\r\n")
        XCTAssertEqual(tables["profiles.default"]?["sessdata"], "S")
    }
}

final class AuthFileTests: XCTestCase {
    private var directory: String!

    override func setUp() {
        super.setUp()
        directory = NSTemporaryDirectory() + "liuying-auth-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: directory)
        super.tearDown()
    }

    private func write(_ text: String, name: String = "auth.toml") -> String {
        let path = (directory as NSString).appendingPathComponent(name)
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    func testReadsSessdataFromDefaultProfile() {
        let path = write("[profiles.default]\nsessdata = \"SECRET1\"\nbili_jct = \"j\"\n")
        XCTAssertEqual(AuthFile.sessdata(path: path, profile: "default"), "SECRET1")
    }

    func testReadsUppercaseAlias() {
        let path = write("[profiles.default]\nSESSDATA = \"SECRET2\"\n")
        XCTAssertEqual(AuthFile.sessdata(path: path, profile: "default"), "SECRET2")
    }

    func testSelectsNamedProfile() {
        let path = write("[profiles.default]\nsessdata = \"A\"\n[profiles.alt]\nsessdata = \"B\"\n")
        XCTAssertEqual(AuthFile.sessdata(path: path, profile: "alt"), "B")
        XCTAssertEqual(AuthFile.sessdata(path: path, profile: "missing"), nil)
    }

    func testMissingFileReturnsNil() {
        XCTAssertNil(AuthFile.sessdata(path: directory + "/nope.toml", profile: "default"))
        XCTAssertFalse(AuthFile.exists(path: directory + "/nope.toml"))
    }

    func testOverrideWinsOverFile() {
        let path = write("[profiles.default]\nsessdata = \"FROM_FILE\"\n")
        XCTAssertEqual(
            AuthFile.resolveSessdata(override: "FROM_SETTINGS", path: path, profile: "default"),
            "FROM_SETTINGS"
        )
        XCTAssertEqual(
            AuthFile.resolveSessdata(override: "  ", path: path, profile: "default"),
            "FROM_FILE"
        )
    }
}

final class LibraryPathTests: XCTestCase {
    private let root = "/Users/x/Downloads/Bilibili"

    private func parse(_ relative: String) -> LibraryVideo? {
        LibraryPath.parse(
            path: root + "/" + relative, root: root, bytes: 1024, modified: Date(timeIntervalSince1970: 0)
        )
    }

    func testParsesOwnerAndEmojiTitle() {
        let item = parse("白依Baii/🖤拜托 什么叫黑白通吃啊🤍.mkv")
        XCTAssertEqual(item?.owner, "白依Baii")
        XCTAssertEqual(item?.title, "🖤拜托 什么叫黑白通吃啊🤍")
        XCTAssertEqual(item?.container, "mkv")
    }

    func testParsesFLACAudio() {
        let item = parse("UP/无损音频.FLAC")
        XCTAssertEqual(item?.owner, "UP")
        XCTAssertEqual(item?.title, "无损音频")
        XCTAssertEqual(item?.container, "flac")
    }

    func testParsesFullWidthPunctuationInTitle() {
        let item = parse("萌爱moi/四种风格一次看够！：全角「测试」.mp4")
        XCTAssertEqual(item?.title, "四种风格一次看够！：全角「测试」")
    }

    func testParsesDashPageLabel() {
        let item = parse("UP主 😀/标题：全角「测试」 - 01 - 分P名.mkv")
        XCTAssertEqual(item?.title, "标题：全角「测试」")
        XCTAssertEqual(item?.pageLabel, "01 · 分P名")
        XCTAssertEqual(item?.displayTitle, "标题：全角「测试」 · P01 · 分P名")
    }

    func testParsesTrailingParenPageLabel() {
        let item = parse("UP/标题(3).mp4")
        XCTAssertEqual(item?.title, "标题")
        XCTAssertEqual(item?.pageLabel, "3")
    }

    /// yutto 的真实多 P 命名：P1 无后缀，P2 起是 `标题 (1).mkv`（括号前有一个空格）。
    func testParsesRealYuttoMultiPartNaming() {
        let item = parse("黑马程序员/AI 名词课，什么是 LLM、Token、Agent？ (1).mkv")
        XCTAssertEqual(item?.title, "AI 名词课，什么是 LLM、Token、Agent？")
        XCTAssertEqual(item?.pageLabel, "1")
    }

    func testFileAtRootHasNoOwner() {
        let item = parse("散装视频.mp4")
        XCTAssertNil(item?.owner)
        XCTAssertEqual(item?.title, "散装视频")
    }

    func testRejectsNonMediaFiles() {
        XCTAssertNil(parse("UP/.DS_Store"))
        XCTAssertNil(parse("UP/标题.nfo"))
        XCTAssertNil(parse("UP/标题.ass"))
    }

    func testParsesImagesAndLivePhotoStill() {
        let jpg = parse("作者/标题 - 01 - 图片 #1.jpg")
        XCTAssertEqual(jpg?.container, "jpg")
        XCTAssertEqual(jpg?.isImage, true)
        XCTAssertEqual(jpg?.pageLabel, "01 · 图片 #1")

        let heic = parse("作者/标题 - 01 - 图片 #1.heic")
        XCTAssertEqual(heic?.container, "heic")
        XCTAssertEqual(heic?.isImage, true)
        XCTAssertEqual(heic?.title, "标题")

        let video = parse("UP/视频.mp4")
        XCTAssertEqual(video?.isImage, false)
    }

    func testSiblingDirectoryWithSharedPrefixIsNotTreatedAsRoot() {
        let item = LibraryPath.parse(
            path: "/Users/x/Downloads/Bilibili2/UP/a.mp4",
            root: root, bytes: 1, modified: Date()
        )
        // 不在 root 下：整条路径都算相对路径，第一段是 Users。
        XCTAssertNotEqual(item?.owner, "UP")
    }

    func testBytesAndModifiedAreCarried() {
        let item = parse("UP/a.mkv")
        XCTAssertEqual(item?.bytes, 1024)
        XCTAssertEqual(item?.modified, Date(timeIntervalSince1970: 0))
        XCTAssertEqual(item?.fileName, "a.mkv")
    }
}

final class ConfigTests: XCTestCase {
    func testDefaultsMatchLegacyPython() {
        let config = AppConfig()
        XCTAssertEqual(config.pollInterval, 15)
        XCTAssertEqual(config.downloadDir, "~/Downloads/Bilibili")
        XCTAssertEqual(config.bilibiliBackend, .biliDL)
        XCTAssertEqual(config.otherBackend, .downie, "非 B 站链接默认走 Downie")
        XCTAssertEqual(config.maxTasksPerRound, 20)
        XCTAssertTrue(config.notify)
        XCTAssertEqual(config.biliDL.videoQuality, 127)
        XCTAssertEqual(config.biliDL.audioQuality, 30_280)
        XCTAssertFalse(config.biliDL.audioOnly)
        XCTAssertEqual(config.biliDL.vcodec, "av1:copy")
        XCTAssertEqual(config.biliDL.vcodecPriority, ["av1", "hevc", "avc"])
        XCTAssertEqual(config.biliDL.outputFormat, "mp4")
        XCTAssertEqual(config.biliDL.subpathTemplate, "{owner_uname}/{title}")
        XCTAssertTrue(config.biliDL.downloadAllPages)
        XCTAssertFalse(config.biliDL.downloadDanmaku)
        XCTAssertFalse(config.biliDL.downloadSubtitle)
        XCTAssertFalse(config.biliDL.saveCover)
        XCTAssertEqual(config.biliDL.authFile, "~/.config/yutto/auth.toml")
        XCTAssertEqual(config.biliDL.authProfile, "default")
        XCTAssertEqual(config.biliDL.outputContainers, ["av1": "mkv", "hevc": "mov", "avc": "mp4"])
        XCTAssertTrue(config.biliDL.livePhotoCompose)
        XCTAssertEqual(config.downie.appName, "Downie 4")
        XCTAssertEqual(config.downie.postprocessing, "mp4")
        XCTAssertFalse(config.clipboardMonitor)
    }

    func testDecodesLegacyConfigJSON() throws {
        let json = """
        {
          "watch_file": "",
          "poll_interval": 20,
          "download_dir": "~/Movies/Bili",
          "bilibili_backend": "downie",
          "other_backend": "yutto",
          "notify": false,
          "yutto": {
            "binary": "/Applications/留影.app/Contents/MacOS/liuying-engine",
            "video_quality": 120,
            "vcodec_priority": ["hevc", "av1", "avc"],
            "extra_args": ["-x", "auto"]
          },
          "downie": {"app_name": "Downie", "postprocessing": "audio"}
        }
        """
        let config = try AppConfig.decode(fromJSON: Data(json.utf8))
        XCTAssertEqual(config.pollInterval, 20)
        XCTAssertEqual(config.downloadDir, "~/Movies/Bili")
        XCTAssertEqual(config.bilibiliBackend, .downie)
        XCTAssertEqual(config.otherBackend, .biliDL)
        XCTAssertFalse(config.notify)
        XCTAssertEqual(config.biliDL.binary, "/Applications/留影.app/Contents/MacOS/liuying-engine")
        XCTAssertEqual(config.biliDL.videoQuality, 120)
        XCTAssertEqual(config.biliDL.vcodecPriority, ["hevc", "av1", "avc"])
        XCTAssertEqual(config.biliDL.extraArgs, ["-x", "auto"])
        XCTAssertEqual(config.downie.appName, "Downie")
        XCTAssertEqual(config.downie.postprocessing, "audio")
        // 未出现的键保持默认
        XCTAssertEqual(config.biliDL.audioQuality, 30_280)
        XCTAssertFalse(config.biliDL.audioOnly)
        XCTAssertTrue(config.biliDL.downloadAllPages)
    }

    func testPartialAndMalformedFieldsFallBackToDefaults() throws {
        let json = """
        {"poll_interval": "not-a-number", "other_backend": "bogus", "yutto": {"video_quality": null}}
        """
        let config = try AppConfig.decode(fromJSON: Data(json.utf8))
        XCTAssertEqual(config.pollInterval, 15)
        XCTAssertEqual(config.bilibiliBackend, .biliDL)
        XCTAssertEqual(config.otherBackend, .downie, "畸形值应退回默认")
        XCTAssertEqual(config.biliDL.videoQuality, 127)
    }

    func testRoundTrip() throws {
        var config = AppConfig()
        config.watchFile = "/tmp/links.txt"
        config.pollInterval = 60
        config.biliDL.extraArgs = ["--proxy", "auto"]
        config.biliDL.audioOnly = true
        config.biliDL.outputContainers = ["av1": "mkv"]
        let decoded = try AppConfig.decode(fromJSON: config.encodedJSON())
        XCTAssertEqual(decoded, config)
    }

    func testNormalizeClampsAndFills() {
        var config = AppConfig()
        config.pollInterval = 1
        config.maxTasksPerRound = 0
        config.subscriptionInterval = 5
        config.biliDLTimeout = 1
        config.downloadDir = "   "
        config.biliDL.vcodecPriority = []
        config.biliDL.subpathTemplate = "  "
        config.normalize()
        XCTAssertEqual(config.pollInterval, 5)
        XCTAssertEqual(config.maxTasksPerRound, 1)
        XCTAssertEqual(config.subscriptionInterval, 60)
        XCTAssertEqual(config.biliDLTimeout, 60)
        XCTAssertEqual(config.downloadDir, "~/Downloads/Bilibili")
        XCTAssertEqual(config.biliDL.vcodecPriority, ["av1", "hevc", "avc"])
        XCTAssertEqual(config.biliDL.subpathTemplate, "{owner_uname}/{title}")
    }

    func testBackendRoutingByHost() {
        var config = AppConfig()
        XCTAssertEqual(config.backend(for: "https://www.bilibili.com/video/BV1GJ411x7h7"), .biliDL)
        XCTAssertEqual(config.backend(for: "https://b23.tv/abc123"), .biliDL)
        XCTAssertEqual(config.backend(for: "https://bilibili.tv/zh/video/BV1GJ411x7h7"), .biliDL)
        // 动态短链也走内嵌引擎（引擎 ParseInput 会调 web-dynamic API 换 BV）。
        XCTAssertEqual(config.backend(for: "https://t.bilibili.com/1276791191865655317"), .biliDL)

        // X 由内嵌引擎处理（syndication + HLS），不再交给 Downie。
        XCTAssertEqual(config.backend(for: "https://x.com/i/status/1"), .biliDL)
        XCTAssertEqual(config.backend(for: "https://twitter.com/u/status/123"), .biliDL)
        XCTAssertEqual(config.backend(for: "https://t.co/abc"), .biliDL)

        // 小红书读首屏 SSR，抖音带 ttwid 二次请求读 videoInfoRes，都走内嵌引擎。
        XCTAssertEqual(config.backend(for: "https://www.xiaohongshu.com/explore/abc"), .biliDL)
        XCTAssertEqual(config.backend(for: "https://xhslink.com/a/abc"), .biliDL)
        XCTAssertEqual(config.backend(for: "https://www.douyin.com/video/7123"), .biliDL)
        XCTAssertEqual(config.backend(for: "https://v.douyin.com/abc/"), .biliDL)

        // 两个方向都能由用户改
        config.bilibiliBackend = .downie
        config.otherBackend = .biliDL
        XCTAssertEqual(config.backend(for: "https://b23.tv/abc"), .downie)
        XCTAssertEqual(config.backend(for: "https://x.com/u/status/1"), .downie)
        XCTAssertEqual(config.backend(for: "https://example.com/a"), .biliDL)
    }

    func testIsXHost() {
        XCTAssertTrue(URLExtractor.isXHost("https://x.com/u/status/1"))
        XCTAssertTrue(URLExtractor.isXHost("https://mobile.twitter.com/u/status/1"))
        XCTAssertTrue(URLExtractor.isXHost("https://t.co/abc"))
        XCTAssertFalse(URLExtractor.isXHost("https://www.bilibili.com/video/BV1"))
        // 长得像但不是：不能因为路径里有 x.com 就误判。
        XCTAssertFalse(URLExtractor.isXHost("https://example.com/x.com/status/1"))
    }

    func testIsXiaohongshuHost() {
        XCTAssertTrue(URLExtractor.isXiaohongshuHost("https://www.xiaohongshu.com/explore/abc"))
        XCTAssertTrue(URLExtractor.isXiaohongshuHost("https://xhslink.cn/o/16vUpJWByhV"))
        XCTAssertTrue(URLExtractor.isXiaohongshuHost("https://xhslink.com/a/abc"))
        XCTAssertFalse(URLExtractor.isXiaohongshuHost("https://www.douyin.com/video/7123"))
        XCTAssertFalse(URLExtractor.isXiaohongshuHost("https://example.com/xhslink.cn/o/abc"))
    }

    func testIsDouyinHost() {
        XCTAssertTrue(URLExtractor.isDouyinHost("https://v.douyin.com/fy9rPadJ1SU/"))
        XCTAssertTrue(URLExtractor.isDouyinHost("https://www.iesdouyin.com/share/video/7123/"))
        XCTAssertTrue(URLExtractor.isDouyinHost("https://www.douyin.com/video/7123"))
        XCTAssertFalse(URLExtractor.isDouyinHost("https://example.com/v.douyin.com/abc"))
    }

    func testRoutingSurvivesRoundTrip() throws {
        var config = AppConfig()
        config.otherBackend = .biliDL
        let decoded = try AppConfig.decode(fromJSON: config.encodedJSON())
        XCTAssertEqual(decoded.backend(for: "https://example.com"), .biliDL)
    }

    func testQualityOptionTablesMatchBili() {
        XCTAssertEqual(BiliQuality.videoOptions.first?.value, 127)
        XCTAssertEqual(BiliQuality.audioOptions.first?.value, 30_251)
        XCTAssertTrue(BiliQuality.videoOptions.contains { $0.value == 116 })
        XCTAssertEqual(BiliQuality.videoLabel(127), "127 · 8K")
        XCTAssertEqual(BiliQuality.audioLabel(99_999), "99999")
    }

    /// 完全替代 yutto：旧的 "yutto" 路由值、yutto 配置段、yutto_timeout 都要迁过来。
    /// 仓库改名前的 "bili-dl" 路由值也要迁到当前 rawValue，避免用户设置丢失。
    func testMigratesLegacyYuttoKeys() throws {
        let json = """
        {
          "bilibili_backend": "yutto",
          "other_backend": "bili-dl",
          "yutto_timeout": 7200,
          "yutto": {"video_quality": 64, "auth_profile": "vip", "save_cover": true}
        }
        """
        let config = try AppConfig.decode(fromJSON: Data(json.utf8))
        XCTAssertEqual(config.bilibiliBackend, .biliDL)
        XCTAssertEqual(config.otherBackend, .biliDL)
        XCTAssertEqual(config.biliDLTimeout, 7200)
        XCTAssertEqual(config.biliDL.videoQuality, 64)
        XCTAssertEqual(config.biliDL.authProfile, "vip")
        XCTAssertTrue(config.biliDL.saveCover)
        // 再编码一次不应把旧键写回去
        let encoded = String(decoding: try config.encodedJSON(), as: UTF8.self)
        XCTAssertFalse(encoded.contains("\"yutto\""))
        XCTAssertFalse(encoded.contains("yutto_timeout"))
        XCTAssertTrue(encoded.contains("\"bili_dl\""))
        XCTAssertTrue(encoded.contains("bili_dl_timeout"))
    }

    /// new 键与 old 键同时存在时，new 键优先。
    func testNewKeysTakePrecedenceOverLegacy() throws {
        let json = """
        {
          "bili_dl_timeout": 120,
          "yutto_timeout": 7200,
          "bili_dl": {"video_quality": 32},
          "yutto": {"video_quality": 127}
        }
        """
        let config = try AppConfig.decode(fromJSON: Data(json.utf8))
        XCTAssertEqual(config.biliDLTimeout, 120)
        XCTAssertEqual(config.biliDL.videoQuality, 32)
    }
}

final class BundledToolTests: XCTestCase {
    /// 相对名走内嵌/PATH 解析；裸测试进程不在 .app 里，断言只要求「不崩且结果可为 nil」。
    func testRelativeNameResolvesWithoutCrash() {
        _ = BundledTool.resolveBiliDl(configured: "liuying-engine")
    }

    /// 显式绝对路径必须是可执行的才返回，否则 nil（不允许配置把下载引到坏路径）。
    func testAbsolutePathRequiresExecutable() {
        XCTAssertNil(BundledTool.resolveBiliDl(configured: "/definitely/not/a/real/liuying-engine"))
        XCTAssertEqual(
            BundledTool.resolveBiliDl(configured: "/bin/sh"),
            "/bin/sh"
        )
    }
}
final class ShareTextTests: XCTestCase {
    /// 真实分享文案：标题在【】里，链接后面挂着 vd_source 追踪参数。
    private let shareText = "【给孩子做了一个半飞行的玩具车】https://www.bilibili.com/video/BV1QUW46oEuT?vd_source=6201f106793887d0ae2bb2a58c19b20f"

    func testExtractsURLFromShareText() {
        XCTAssertEqual(
            URLExtractor.extract(from: shareText),
            ["https://www.bilibili.com/video/BV1QUW46oEuT?vd_source=6201f106793887d0ae2bb2a58c19b20f"]
        )
    }

    func testShareTextRoutesToBiliDl() {
        let config = AppConfig()
        let url = try! XCTUnwrap(URLExtractor.extract(from: shareText).first)
        XCTAssertTrue(URLExtractor.isBilibiliHost(url))
        XCTAssertEqual(config.backend(for: url), .biliDL)
        XCTAssertEqual(CanonicalKey.localKey(url), "BV1QUW46oEuT")
    }

    func testDifferentTrackingParamsShareOneKey() {
        // 同一个视频以不同 vd_source / spm 分享多次，去重键必须一致，否则会重复下载。
        let a = "https://www.bilibili.com/video/BV1QUW46oEuT?vd_source=aaa"
        let b = "https://www.bilibili.com/video/BV1QUW46oEuT?spm_id_from=333.999"
        let c = "https://b23.tv/BV1QUW46oEuT"
        XCTAssertEqual(CanonicalKey.localKey(a), CanonicalKey.localKey(b))
        XCTAssertEqual(CanonicalKey.localKey(b), CanonicalKey.localKey(c))
    }

    func testTitleInBracketsIsNotPartOfURL() {
        let text = "【标题里有逗号，也有空格】 https://www.bilibili.com/video/BV1QUW46oEuT"
        XCTAssertEqual(
            URLExtractor.extract(from: text),
            ["https://www.bilibili.com/video/BV1QUW46oEuT"]
        )
    }
}

// MARK: - P0 回归：监听文件热更新

final class ICloudLinkSourceTests: XCTestCase {
    func testReconfigureSwitchesToNewPath() async throws {
        let directory = NSTemporaryDirectory() + "liuying-linksource-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }

        let first = (directory as NSString).appendingPathComponent("first.txt")
        let second = (directory as NSString).appendingPathComponent("second.txt")
        let urlA = "https://www.bilibili.com/video/BV1GJ411x7h7"
        let urlB = "https://www.bilibili.com/video/BV1p8nh61Efm"
        try Data(urlA.utf8).write(to: URL(fileURLWithPath: first))
        try Data(urlB.utf8).write(to: URL(fileURLWithPath: second))

        let source = ICloudLinkSource(configuredPath: first)
        let before = await source.collect()
        XCTAssertEqual(before, [urlA])

        await source.reconfigure(configuredPath: second)
        let path = await source.path
        XCTAssertEqual(path, second, "设置里改「监听文件」必须真的切到新路径")
        let after = await source.collect()
        XCTAssertEqual(after, [urlB])
    }

    /// 众妙分享扩展与快捷指令各写各的 links.txt：两个容器必须同时监听、逐文件签名。
    func testAutoDiscoverWatchesMultipleContainers() async throws {
        let root = NSTemporaryDirectory() + "liuying-discovery-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: root) }

        let shortcutsDir = (root as NSString).appendingPathComponent(
            "\(ICloudDiscovery.shortcutsContainer)/Documents/Bili"
        )
        let zhongmiaoDir = (root as NSString).appendingPathComponent(
            "iCloud~im~yufei~zhongmiao/Documents/Bili"
        )
        try FileManager.default.createDirectory(atPath: shortcutsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: zhongmiaoDir, withIntermediateDirectories: true)

        let urlA = "https://www.bilibili.com/video/BV1GJ411x7h7"
        let urlB = "https://www.bilibili.com/video/BV1p8nh61Efm"
        let shortcutsFile = (shortcutsDir as NSString).appendingPathComponent("links.txt")
        let zhongmiaoFile = (zhongmiaoDir as NSString).appendingPathComponent("links.txt")
        try Data(urlA.utf8).write(to: URL(fileURLWithPath: shortcutsFile))
        try Data(urlB.utf8).write(to: URL(fileURLWithPath: zhongmiaoFile))

        let source = ICloudLinkSource(configuredPath: "", discoveryRoot: root)
        let first = await source.collect()
        XCTAssertEqual(first, [urlA, urlB], "两个容器的链接都要采到，快捷指令在前")
        let primary = await source.path
        XCTAssertEqual(primary, shortcutsFile, "主文件仍是快捷指令容器（去重清单位置不变）")

        // 逐文件签名：都没变时不重复采集。
        let again = await source.collect()
        XCTAssertEqual(again, [])

        // 只动众妙那个文件 → 重新读它（整文件提取，去重交给任务库）。
        let urlC = "https://b23.tv/new123"
        try Data("\(urlB)\n\(urlC)\n".utf8).write(to: URL(fileURLWithPath: zhongmiaoFile))
        let third = await source.collect()
        XCTAssertEqual(third, [urlB, urlC])
    }

    /// 文件选择器授权的落点可能是 iCloud Drive 根下的一级文件夹（CloudDocs/Bili/links.txt）。
    func testNarrowDiscoveryFindsCloudDocsTopLevelFolder() throws {
        let root = NSTemporaryDirectory() + "liuying-clouddocs-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: root) }

        let dir = (root as NSString).appendingPathComponent("com~apple~CloudDocs/Bili")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let file = (dir as NSString).appendingPathComponent("links.txt")
        try Data("https://b23.tv/abc123\n".utf8).write(to: URL(fileURLWithPath: file))

        let found = ICloudDiscovery.narrowSyncAll(root: root)
        XCTAssertEqual(found, [file])
    }
}

// MARK: - P0 回归：每轮最多处理确实限流

final class EngineRoundLimitTests: XCTestCase {
    private func fixture(limit: Int, directory: String) async throws -> (Engine, TaskStore, Int64) {
        let linkFile = (directory as NSString).appendingPathComponent("links.txt")
        try Data().write(to: URL(fileURLWithPath: linkFile))

        var config = AppConfig()
        config.watchFile = linkFile
        config.downloadDir = (directory as NSString).appendingPathComponent("out")
        config.otherBackend = .biliDL
        config.maxTasksPerRound = limit
        config.notify = false
        // 不存在的 binary 让下载立即失败，不起子进程、不联网。
        config.biliDL.binary = "liuying-missing-\(UUID().uuidString)"

        let store = try TaskStore(path: (directory as NSString).appendingPathComponent("state.db"))
        let maybeID = try await store.add(NewTask(
            rawURL: "https://example.com/v/1", taskKey: "key-1", source: .manual
        ))
        let id = try XCTUnwrap(maybeID)
        return (Engine(store: store, config: config), store, id)
    }

    func testMaxTasksPerRoundLimitsOneRound() async throws {
        let directory = NSTemporaryDirectory() + "liuying-engine-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }

        let (engine, store, id) = try await fixture(limit: 1, directory: directory)
        await engine.runOnce()
        let task = try await store.task(id: id)
        XCTAssertEqual(task?.attempts, 1, "每轮最多 1 个时，一轮只能 claim 一次")
        XCTAssertEqual(task?.state, .pending)
    }

    /// P1：失败必须带退避，不能因为「上限放开」就在同一轮里连打 3 次。
    func testFailedTaskIsBackedOffAndNotReclaimedInSameRound() async throws {
        let directory = NSTemporaryDirectory() + "liuying-engine-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }

        let (engine, store, id) = try await fixture(limit: 20, directory: directory)
        await engine.runOnce()
        let task = try await store.task(id: id)
        XCTAssertEqual(task?.attempts, 1)
        XCTAssertNotNil(task?.nextRetryAt, "失败后要写入下次可重试时间")
        let duringBackoff = try await store.claim(limit: 1)
        XCTAssertTrue(duringBackoff.isEmpty, "退避期内不能立刻重领")

        try await store.clearRetryDelay(id: id)
        let afterBackoff = try await store.claim(limit: 1)
        XCTAssertEqual(afterBackoff.first?.attempts, 2, "退避到点后可继续")
    }
}

// MARK: - P1 回归：去重键、短链失败重试、Downie 确认、视频库错误态

private final class RedirectCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func reset() { lock.lock(); defer { lock.unlock() }; value = 0 }
    func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

private let redirectCounter = RedirectCounter()

/// 永远失败的短链跳转，用来验证「解析失败不进缓存」。
private final class AlwaysFailingRedirectProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        _ = redirectCounter.next()
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

final class P1RegressionTests: XCTestCase {
    func testNonBilibiliHostCannotClaimABVID() {
        XCTAssertNil(CanonicalKey.localKey("https://example.com/video/BV1GJ411x7h7"))
        XCTAssertEqual(
            CanonicalKey.localKey("https://www.bilibili.com/video/BV1GJ411x7h7"),
            "BV1GJ411x7h7"
        )
    }

    func testPageParameterSeparatesKeysButNotVideoID() {
        let base = "https://www.bilibili.com/video/BV1GJ411x7h7"
        XCTAssertEqual(CanonicalKey.localKey(base), "BV1GJ411x7h7")
        XCTAssertEqual(CanonicalKey.localKey(base + "?p=1"), "BV1GJ411x7h7")
        XCTAssertEqual(CanonicalKey.localKey(base + "?p=2"), "BV1GJ411x7h7#p2")
        XCTAssertEqual(CanonicalKey.videoID(in: base + "?p=2"), "BV1GJ411x7h7")
    }

    func testLowercaseBVPrefixIsNormalized() {
        XCTAssertEqual(CanonicalKey.localKey("bv1GJ411x7h7"), "BV1GJ411x7h7")
    }

    func testShortLinkResolutionFailureIsNotCached() async {
        redirectCounter.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AlwaysFailingRedirectProtocol.self]
        let resolver = KeyResolver(session: URLSession(configuration: configuration))
        let short = "https://b23.tv/abc123"
        let first = await resolver.key(for: short)
        let second = await resolver.key(for: short)
        XCTAssertEqual(first, short)
        XCTAssertEqual(second, short)
        XCTAssertEqual(redirectCounter.count, 2, "失败结果不能缓存，网络恢复后必须重新解析")
    }

    func testConfirmTurnsSentIntoDone() async throws {
        let directory = NSTemporaryDirectory() + "liuying-confirm-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }

        let store = try TaskStore(path: (directory as NSString).appendingPathComponent("state.db"))
        let maybeID = try await store.add(NewTask(
            rawURL: "https://example.com/v/1", taskKey: "key-1", source: .icloud
        ))
        let id = try XCTUnwrap(maybeID)
        try await store.finish(id: id, state: .sent, backend: "downie")
        let sent = try await store.task(id: id)
        XCTAssertEqual(sent?.state, .sent)
        let reclaimed = try await store.claim(limit: 1)
        XCTAssertTrue(reclaimed.isEmpty, "已交给 Downie 不能被自动重领")

        let engine = Engine(store: store, config: AppConfig())
        await engine.confirm(taskID: id)
        let confirmed = try await store.task(id: id)
        XCTAssertEqual(confirmed?.state, .done)
    }

    func testMissingDownloadDirectoryIsReportedAsScanError() async {
        let scanner = LibraryScanner()
        let outcome = await scanner.scanChecked(
            root: NSTemporaryDirectory() + "liuying-missing-\(UUID().uuidString)"
        )
        XCTAssertTrue(outcome.items.isEmpty)
        XCTAssertNotNil(outcome.error, "超时/没权限不能伪装成空库")
    }

    func testAddSharedMarksTaskSourceAsShare() async throws {
        let directory = NSTemporaryDirectory() + "liuying-shared-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let linkFile = (directory as NSString).appendingPathComponent("links.txt")
        try Data().write(to: URL(fileURLWithPath: linkFile))

        var config = AppConfig()
        config.watchFile = linkFile
        config.notify = false
        let store = try TaskStore(path: (directory as NSString).appendingPathComponent("state.db"))
        let engine = Engine(store: store, config: config)

        let result = await engine.addShared(text: "https://www.bilibili.com/video/BV1GJ411x7h7")
        XCTAssertEqual(result.added, 1)
        XCTAssertNil(result.failure)
        let recent = try await store.recent(limit: 1)
        XCTAssertEqual(recent.first?.source, .share)
    }

    func testAddManualReportsParsedAddedAndDuplicates() async throws {
        let directory = NSTemporaryDirectory() + "liuying-manual-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let linkFile = (directory as NSString).appendingPathComponent("links.txt")
        try Data().write(to: URL(fileURLWithPath: linkFile))

        var config = AppConfig()
        config.watchFile = linkFile
        config.notify = false
        let store = try TaskStore(path: (directory as NSString).appendingPathComponent("state.db"))
        let engine = Engine(store: store, config: config)
        let url = "https://www.bilibili.com/video/BV1GJ411x7h7"

        let first = await engine.addManual(text: url)
        XCTAssertEqual(first.parsed, 1)
        XCTAssertEqual(first.added, 1)
        XCTAssertEqual(first.duplicates, 0)
        XCTAssertNil(first.failure)

        let again = await engine.addManual(text: "复制了同一条 \(url)")
        XCTAssertEqual(again.added, 0)
        XCTAssertEqual(again.duplicates, 1)

        let empty = await engine.addManual(text: "这里没有链接")
        XCTAssertEqual(empty.parsed, 0)
    }
}

// MARK: - P2 回归

/// publish 是异步回调，测试用带锁的盒子接住最新快照。
private final class SnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = EngineSnapshot()

    func set(_ snapshot: EngineSnapshot) {
        lock.lock()
        value = snapshot
        lock.unlock()
    }

    var snapshot: EngineSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class P2RegressionTests: XCTestCase {
    /// 实机 UI 验证发现的竞态：publish 在 store.stats()/recent() 上挂起时，
    /// 把开头的旧拷贝写回 snapshot 会抹掉期间 start() 设置的 isRunning，
    /// 表现为引擎明明在轮询、菜单栏却一直显示「引擎未运行」。
    func testPublishDoesNotClobberRunningState() async throws {
        let directory = NSTemporaryDirectory() + "liuying-publish-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }

        let linkFile = (directory as NSString).appendingPathComponent("links.txt")
        try Data().write(to: URL(fileURLWithPath: linkFile))
        var config = AppConfig()
        config.watchFile = linkFile
        config.downloadDir = (directory as NSString).appendingPathComponent("out")
        config.notify = false
        config.biliDL.binary = "liuying-missing-\(UUID().uuidString)"
        let store = try TaskStore(path: (directory as NSString).appendingPathComponent("state.db"))
        let engine = Engine(store: store, config: config)
        let box = SnapshotBox()
        await engine.setSnapshotSink { box.set($0) }

        await engine.start()
        // 让多轮 publish 与 start / runRound 交错：旧实现会在这里把 isRunning 写回 false。
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask { await engine.refreshSnapshot() }
            }
        }
        await engine.refreshSnapshot()
        XCTAssertTrue(box.snapshot.isRunning, "引擎启动后快照必须保持 isRunning=true")
    }

    func testChineseQuotesAndFollowingTextDoNotJoinURL() {
        let cases: [(String, String)] = [
            ("分享「https://b23.tv/abc123」给你看", "https://b23.tv/abc123"),
            ("《https://b23.tv/abc123》完整版", "https://b23.tv/abc123"),
            ("链接“https://b23.tv/abc123”复制", "https://b23.tv/abc123"),
            ("https://b23.tv/abc123：这个是标题", "https://b23.tv/abc123"),
            ("https://b23.tv/abc123！", "https://b23.tv/abc123"),
            ("\"https://b23.tv/abc123\"", "https://b23.tv/abc123"),
            ("https://b23.tv/abc123，快看", "https://b23.tv/abc123"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(URLExtractor.extract(from: input), [expected], "输入：\(input)")
        }
    }

    func testUndoManualRemovesExactlyTheNewTasks() async throws {
        let directory = NSTemporaryDirectory() + "liuying-undo-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }

        var config = AppConfig()
        config.notify = false
        let store = try TaskStore(path: (directory as NSString).appendingPathComponent("state.db"))
        let engine = Engine(store: store, config: config)

        let result = await engine.addManual(text: """
        https://www.bilibili.com/video/BV1GJ411x7h7
        https://www.bilibili.com/video/BV1xx411c7mD
        """)
        XCTAssertEqual(result.added, 2)
        XCTAssertEqual(result.addedIDs.count, 2)
        XCTAssertNil(result.failure)

        let removed = await engine.undoManual(taskIDs: result.addedIDs)
        XCTAssertEqual(removed, 2)
        let remainingKeys = try await store.knownKeys()
        XCTAssertTrue(remainingKeys.isEmpty, "撤销后去重键也要释放")
    }

    /// 下载期间的进度 ticker 不查库，只从 snapshot 拷贝投影。
    /// stats/recent 必须随 publish 缓存进 snapshot，否则每次进度发布都会把
    /// 队列数据抹空，UI 在「有任务」和「队列为空」之间来回闪。
    func testPublishCachesQueueDataForProgressOnlyUpdates() async throws {
        let directory = NSTemporaryDirectory() + "liuying-publish-cache-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }

        var config = AppConfig()
        config.notify = false
        let store = try TaskStore(path: (directory as NSString).appendingPathComponent("state.db"))
        _ = try await store.add(NewTask(
            rawURL: "https://example.com/v/1",
            taskKey: "key-1",
            source: .manual
        ))
        let engine = Engine(store: store, config: config)
        let box = SnapshotBox()
        await engine.setSnapshotSink { box.set($0) }
        await engine.refreshSnapshot()

        XCTAssertEqual(box.snapshot.recent.count, 1)
        XCTAssertEqual(box.snapshot.stats[.pending], 1)

        // 进度 ticker 直接从 actor 内部的 snapshot 拷贝，缓存缺失就会发布空队列。
        let cached = await engine.snapshot
        XCTAssertEqual(cached.recent.count, 1, "快照缓存必须保留队列数据")
        XCTAssertEqual(cached.stats[.pending], 1, "快照缓存必须保留状态统计")
    }

    func testShowMoreHistoryExpandsSnapshotLimit() async throws {
        let directory = NSTemporaryDirectory() + "liuying-history-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }

        var config = AppConfig()
        config.notify = false
        let store = try TaskStore(path: (directory as NSString).appendingPathComponent("state.db"))
        for index in 0..<35 {
            _ = try await store.add(NewTask(
                rawURL: "https://example.com/v/\(index)",
                taskKey: "key-\(index)",
                source: .manual
            ))
        }
        let engine = Engine(store: store, config: config)
        let box = SnapshotBox()
        await engine.setSnapshotSink { box.set($0) }
        await engine.refreshSnapshot()

        XCTAssertEqual(box.snapshot.recent.count, 30)
        XCTAssertTrue(box.snapshot.recentTruncated, "还有 5 条更旧记录")

        await engine.showMoreHistory()
        XCTAssertEqual(box.snapshot.recentLimit, 80)
        XCTAssertEqual(box.snapshot.recent.count, 35)
        XCTAssertFalse(box.snapshot.recentTruncated)
    }

    func testResetToDefaultsRestoresEveryField() async {
        let name = "liuying-p2-config-\(UUID().uuidString)"
        await MainActor.run {
            let defaults = UserDefaults(suiteName: name)!
            defer { defaults.removePersistentDomain(forName: name) }
            let store = ConfigStore(defaults: defaults)
            store.update {
                $0.pollInterval = 300
                $0.notify = false
                $0.downloadDir = "/tmp/liuying-elsewhere"
            }
            XCTAssertEqual(store.config.pollInterval, 300)

            store.resetToDefaults()
            XCTAssertEqual(store.config.pollInterval, 15)
            XCTAssertTrue(store.config.notify)
            XCTAssertEqual(store.config.downloadDir, "~/Downloads/Bilibili")
        }
    }
}

final class MediaModeTests: XCTestCase {
    func testDefaultModeFollowsGlobalAudioOnlyAndBackend() {
        var config = AppConfig()
        XCTAssertEqual(config.defaultMediaMode, .video)

        config.biliDL.audioOnly = true
        XCTAssertEqual(config.defaultMediaMode, .audio)

        config.bilibiliBackend = .downie
        XCTAssertEqual(config.defaultMediaMode, .video, "走 Downie 时全局仅音频不应生效")
    }

    func testDisplayNames() {
        XCTAssertEqual(MediaMode.video.displayName, "视频 + 音频")
        XCTAssertEqual(MediaMode.audio.displayName, "仅音频")
    }
}

final class ShareLinkModeTests: XCTestCase {
    private let biliURL = "https://www.bilibili.com/video/BV1GJ411x7h7"

    func testRoundTripAudioMode() {
        guard let url = ShareLinkTransport.makeURL(text: biliURL, mediaMode: .audio) else {
            return XCTFail("构造分享链接失败")
        }
        let link = ShareLinkTransport.sharedLink(from: url)
        XCTAssertEqual(link?.text, biliURL)
        XCTAssertEqual(link?.mediaMode, .audio)
    }

    func testLegacySingleParamLinkStaysVideo() {
        guard let url = ShareLinkTransport.makeURL(text: biliURL) else {
            return XCTFail("构造分享链接失败")
        }
        let link = ShareLinkTransport.sharedLink(from: url)
        XCTAssertEqual(link?.text, biliURL)
        XCTAssertEqual(link?.mediaMode, .video)
        XCTAssertEqual(ShareLinkTransport.text(from: url), biliURL)
    }

    func testUnknownModeFallsBackToVideo() {
        var components = URLComponents()
        components.scheme = ShareLinkTransport.scheme
        components.host = ShareLinkTransport.host
        components.path = ShareLinkTransport.path
        components.queryItems = [
            URLQueryItem(name: "url", value: biliURL),
            URLQueryItem(name: "mode", value: "flac"),
        ]
        guard let url = components.url else { return XCTFail("URL 构造失败") }
        XCTAssertEqual(ShareLinkTransport.sharedLink(from: url)?.mediaMode, .video)
    }

    func testRejectsUnknownQueryParams() {
        var components = URLComponents()
        components.scheme = ShareLinkTransport.scheme
        components.host = ShareLinkTransport.host
        components.queryItems = [
            URLQueryItem(name: "url", value: biliURL),
            URLQueryItem(name: "extra", value: "x"),
        ]
        guard let url = components.url else { return XCTFail("URL 构造失败") }
        XCTAssertNil(ShareLinkTransport.sharedLink(from: url))
    }
}

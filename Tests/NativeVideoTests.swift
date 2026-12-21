import AppKit
import AVKit
import AVFoundation
import CoreVideo

/// All files and frames belong to this disposable project. No NSWindow,
/// network connection, camera, microphone or external player is needed.
@main @MainActor struct NativeVideoTests {
    static func main() async throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent("Feynman-Video-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = try Files.create(root, title: "视频测试", intent: "")
        let file = root.appendingPathComponent("演示 片段.mov")
        try await createMovie(file)

        let entry = Entry(kind: .concepts, title: "媒体引用", body: "")
        let noteURL = project.url.appendingPathComponent(entry.path)
        let markdown = try PageAttachment.insert(file, name: file.lastPathComponent, beside: noteURL)
        let parts = markdown.components(separatedBy: "\n\n")
        guard parts.count == 2, parts[0].hasPrefix("<video controls"),
              parts[0].contains("../references/files/"), parts[0].contains("%20") else {
            throw Failure("视频未生成相对路径和资料链接。")
        }
        var saved = entry
        saved.body = markdown
        try Files.write(saved, in: project.url)
        let again = try PageAttachment.insert(file, name: file.lastPathComponent, beside: noteURL)
        let snapshot = try Files.scan(project.url)
        let refs = snapshot.entries.filter { $0.kind == .references }
        guard again == markdown, refs.count == 1, let ref = refs.first,
              ref.assets.count == 1, let asset = ref.assets.first,
              parts[1].contains("(feynman:" + ref.id + ")"),
              snapshot.reference(for: asset, from: entry.path)?.id == ref.id,
              snapshot.resolve(entry.id)?.body.clean == markdown else { throw Failure("视频登记或引用关联有误。") }

        let model = Workspace(initialRoot: root)
        model.open(project, at: .entry(entry.id))
        let registered = try model.assetURL(asset).resolvingSymlinksInPath()
        let view = NativeMediaView(raw: parts[0], model: model, path: entry.path)
        guard let controls = view.subviews.compactMap({ $0 as? AVPlayerView }).first,
              let player = controls.player, let item = player.currentItem,
              let url = (item.asset as? AVURLAsset)?.url, url.isFileURL,
              registered.path == view.sourceURL?.path, registered.path == url.resolvingSymlinksInPath().path,
              fm.contentsEqual(atPath: file.path, andPath: registered.path) else {
            throw Failure("视频控件未使用项目登记的原始文件副本。")
        }
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        try await waitFor("视频就绪超时") {
            if item.status == .failed { throw item.error ?? Failure("视频解码失败。") }
            return item.status == .readyToPlay
        }
        guard item.duration.seconds >= 0.9, item.duration.seconds <= 1.1,
              player.rate == 0, view.window == nil else { throw Failure("时长或自动播放状态错误。") }
        // Exercise a real forward and backward seek, not just the duration metadata.
        for value in [8, 2] {
            let target = CMTime(value: Int64(value), timescale: 12)
            let timeout = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                item.cancelPendingSeeks()
            }
            let finished = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            timeout.cancel()
            guard finished, abs(player.currentTime().seconds - target.seconds) < 1.0 / 24 else {
                throw Failure("视频未定位至第 \(value) 帧。")
            }
        }
        try await waitFor("视频比例未更新") { view.height(for: 96) == 64 }
        print("原生视频通过：一秒无声短片、文件登记与复用、资料关联、播放器加载、前后定位及显示比例")
    }

    private static func waitFor(_ reason: String, until ready: () throws -> Bool) async throws {
        for _ in 0..<400 {
            if try ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(reason)
    }

    private static func createMovie(_ file: URL) async throws {
        // Pass uncompressed BGRA samples through the MOV writer. No video
        // encoder service or GPU is required to create this 288 KB fixture.
        let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
        var hint: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCVPixelFormatType_32BGRA,
              width: 96, height: 64, extensions: nil, formatDescriptionOut: &hint) == noErr,
              let format = hint else { throw Failure("无法创建视频样本格式。") }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        guard writer.canAdd(input) else { throw Failure("无法创建测试视频轨道。") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure("无法启动视频编码。") }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        for index in 0..<12 {
            try await waitFor("写入视频帧超时") {
                if writer.status == .failed { throw writer.error ?? Failure("视频编码失败。") }
                return input.isReadyForMoreMediaData
            }
            var pixels = [UInt32](repeating: 0xff264156, count: 96 * 64)
            for y in 0..<64 {
                for x in index*8..<(index+1)*8 { pixels[96*y+x] = 0xffe7923b }
            }
            var size = pixels.count * MemoryLayout<UInt32>.size
            var block: CMBlockBuffer?
            guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size,
                  blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: size,
                  flags: 0, blockBufferOut: &block) == noErr, let block,
                  pixels.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!,
                        blockBuffer: block, offsetIntoDestination: 0, dataLength: size) }) == noErr else {
                throw Failure("无法建立视频样本。")
            }
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 12),
                                            presentationTimeStamp: CMTime(value: Int64(index), timescale: 12),
                                            decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
                  sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                  sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
                  let sample, input.append(sample) else {
                throw writer.error ?? Failure("无法写入测试视频帧。")
            }
        }
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        input.markAsFinished()
        writer.finishWriting {}
        try await waitFor("视频封装超时") { writer.status != .writing }
        guard writer.status == .completed else { throw writer.error ?? Failure("测试视频封装失败。") }
    }
}

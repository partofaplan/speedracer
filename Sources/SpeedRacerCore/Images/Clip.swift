import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A clip as the image engine hands it over: a run of JPEG pictures in an AVI file, one per frame.
///
/// The engine can write WebM as well, which nothing on a Mac but a browser plays, and MP4 only with a
/// program the app does not ship. So the app asks for this, the plainest of its formats, and makes the
/// MP4 itself. See `Clip`.
public enum MotionJPEG {
    public struct Frames: Equatable, Sendable {
        /// Each frame as a JPEG file, in order.
        public var jpegs: [Data]
        public var fps: Double
    }

    /// The most frames read from one file. A minute at the fastest rate a model here is made for.
    static let frameLimit = 1500

    /// Reads the frames of an AVI file. `nil` when it is not one, or has no frames.
    ///
    /// An AVI file is a tree of chunks: four letters, a length, and that many bytes, padded to an even
    /// number. Lists are chunks that hold chunks. The frames are the chunks of the list named `movi`.
    public static func frames(inAVI data: Data) -> Frames? {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, name(bytes, 0) == "RIFF", name(bytes, 8) == "AVI " else { return nil }
        var found = Frames(jpegs: [], fps: 0)
        var fromHeader = 0.0
        walk(bytes, from: 12, to: bytes.count, inMovie: false, frames: &found, headerRate: &fromHeader)
        if found.fps <= 0 { found.fps = fromHeader }
        guard !found.jpegs.isEmpty, found.fps > 0, found.fps <= 240 else { return nil }
        return found
    }

    private static func name(_ bytes: [UInt8], _ at: Int) -> String {
        guard at >= 0, at + 4 <= bytes.count else { return "" }
        return String(decoding: bytes[at..<(at + 4)], as: UTF8.self)
    }

    private static func number(_ bytes: [UInt8], _ at: Int) -> Int? {
        guard at >= 0, at + 4 <= bytes.count else { return nil }
        return Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
    }

    private static func walk(_ bytes: [UInt8], from start: Int, to end: Int, inMovie: Bool, frames: inout Frames, headerRate: inout Double) {
        var at = start
        while at + 8 <= end, frames.jpegs.count < frameLimit {
            let id = name(bytes, at)
            guard let length = number(bytes, at + 4), length >= 0, at + 8 + length <= end else { return }
            let body = at + 8
            if id == "LIST" {
                guard length >= 4 else { return }
                walk(bytes, from: body + 4, to: body + length, inMovie: name(bytes, body) == "movi", frames: &frames, headerRate: &headerRate)
            } else if id == "avih", let micros = number(bytes, body), micros > 0 {
                // The file's own header gives the time one frame is shown for.
                headerRate = 1_000_000 / Double(micros)
            } else if id == "strh", name(bytes, body) == "vids", let scale = number(bytes, body + 20), let rate = number(bytes, body + 24), scale > 0, rate > 0 {
                // The video stream's header gives the same as a fraction, which is exact.
                frames.fps = Double(rate) / Double(scale)
            } else if inMovie, length > 0, id.hasSuffix("dc") || id.hasSuffix("db") {
                frames.jpegs.append(Data(bytes[body..<(body + length)]))
            }
            at = body + length + (length % 2)
        }
    }
}

/// A finished clip, ready to keep: the video as an MP4 file that the Mac, a phone and most other things play,
/// and its first and last frames as pictures.
public struct Clip: Equatable, Sendable {
    /// H.264 video in an MP4 file.
    public var mp4: Data
    /// The first frame as a PNG, which stands for the clip wherever a picture is shown.
    public var poster: Data
    /// The last frame as a PNG, which is where a clip that carries on from this one starts.
    public var lastFrame: Data
    public var frameCount: Int
    public var fps: Double
    public var width: Int
    public var height: Int

    public var seconds: Double { fps > 0 ? Double(frameCount) / fps : 0 }

    /// Makes the MP4 from the engine's AVI file.
    public static func make(fromAVI data: Data) async throws -> Clip {
        guard let frames = MotionJPEG.frames(inAVI: data) else {
            throw EngineError("The image engine finished without a clip the app could read.")
        }
        return try await make(from: frames)
    }

    public static func make(from frames: MotionJPEG.Frames) async throws -> Clip {
        let pictures = frames.jpegs.compactMap(picture)
        guard let first = pictures.first, let last = pictures.last, pictures.count == frames.jpegs.count else {
            throw EngineError("A frame of the clip could not be read.")
        }
        guard let poster = png(first), let ending = png(last) else { throw EngineError("A frame of the clip could not be kept as a picture.") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("speedracer-clip-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        try await write(pictures, fps: frames.fps, to: file)
        return Clip(mp4: try Data(contentsOf: file), poster: poster, lastFrame: ending, frameCount: pictures.count, fps: frames.fps,
                    width: first.width, height: first.height)
    }

    private static func picture(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func png(_ image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// Bits a second for the video: enough that a clip of a few seconds shows no blocks, at a few megabytes.
    static func bitRate(width: Int, height: Int, fps: Double) -> Int {
        min(24_000_000, max(2_000_000, Int(Double(width * height) * fps * 0.6)))
    }

    /// Writes pictures of one size as H.264 video. The encoder takes even sizes only, which every size the app asks a model for is.
    static func write(_ pictures: [CGImage], fps: Double, to file: URL) async throws {
        guard let first = pictures.first, fps > 0 else { throw EngineError("There are no frames to make a clip of.") }
        let width = first.width - first.width % 2, height = first.height - first.height % 2
        guard width > 0, height > 0 else { throw EngineError("The clip's frames are too small.") }
        try? FileManager.default.removeItem(at: file)
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate(width: width, height: height, fps: fps),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: fps,
            ] as [String: Any],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw EngineError("This Mac cannot write the clip as video.") }
        writer.add(input)
        // Moves the facts about the file to its start, so a browser can begin playing before it has the whole of it.
        writer.shouldOptimizeForNetworkUse = true
        guard writer.startWriting() else { throw EngineError(writer.error?.localizedDescription ?? "The clip could not be written.") }
        writer.startSession(atSourceTime: .zero)

        // A frame's time is a whole number of these ticks, which keeps rates such as 16 and 24 a second exact.
        let ticks = CMTimeScale(600)
        let perFrame = CMTimeValue((Double(ticks) / fps).rounded())
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        for (index, picture) in pictures.enumerated() {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw EngineError(writer.error?.localizedDescription ?? "The clip could not be written.") }
                try await Task.sleep(for: .milliseconds(2))
            }
            guard let pool = adaptor.pixelBufferPool else { throw EngineError("The clip could not be written.") }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            guard let buffer = made else { throw EngineError("The clip could not be written.") }
            CVPixelBufferLockBaseAddress(buffer, [])
            let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            context?.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard context != nil, adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index) * perFrame, timescale: ticks)) else {
                throw EngineError(writer.error?.localizedDescription ?? "The clip could not be written.")
            }
        }
        input.markAsFinished()
        // The last frame is shown for as long as the others.
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(pictures.count) * perFrame, timescale: ticks))
        await writer.finishWriting()
        guard writer.status == .completed else { throw EngineError(writer.error?.localizedDescription ?? "The clip could not be written.") }
    }
}

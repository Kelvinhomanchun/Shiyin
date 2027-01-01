import AVFoundation
import os

private let decodeLog = Logger(subsystem: "com.weiwei.shiyin", category: "decode")

enum AudioDecoderError: LocalizedError {
    case noAudioTrack
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .noAudioTrack: return String(localized: "這個檔案裡沒有聲音")
        case .unreadable(let reason): return String(localized: "讀不到這個錄音檔，可能檔案已損壞或不是支援的格式（\(reason)）")
        }
    }
}

extension AVURLAsset {
    /// Open recordings and imports with this: for mp3/aac/flac without an index the system estimates length from the
    /// opening bitrate, so seeks and trims land in the wrong place and the tail can be silently lost (upstream D281).
    /// Precise timing counts from the file; indexed formats (m4a, mp4, wav) are unaffected.
    static func precise(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    }
}

/// 把任何 AVFoundation 讀得到的音訊或影片檔，解碼成 16 kHz 單聲道 Float32（design §6.1）。取代第二版的 ffmpeg。
enum AudioDecoder {
    static let sampleRate: Double = 16_000

    /// progress：讀到第幾秒 ÷ 總長度（匯出的進度，design §94）；有給時每約 10 秒看一次取消
    static func decode(_ url: URL, progress: ((Double) -> Void)? = nil) async throws -> [Float] {
        try await read(url, channels: 1, progress: progress)
    }

    /// 保留聲道解碼（design §17.3）：雙聲道錄音的麥克風、電腦聲音分開轉錄用。每個聲道一個陣列；單聲道的檔案回傳一個
    static func decodeChannels(_ url: URL) async throws -> [[Float]] {
        let asset = AVURLAsset.precise(url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw AudioDecoderError.noAudioTrack }
        let formats = try await track.load(.formatDescriptions)
        let count = formats.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame }
            .map(Int.init) ?? 1
        guard count > 1 else { return [try await decode(url)] }
        let interleaved = try await read(url, channels: count)
        var channels = [[Float]](repeating: [], count: count)
        for c in 0..<count { channels[c].reserveCapacity(interleaved.count / count) }
        for (i, sample) in interleaved.enumerated() { channels[i % count].append(sample) }
        return channels
    }

    /// 解碼成 16 kHz Float32；channels 大於 1 時是交錯排列（左右左右…）
    private static func read(_ url: URL, channels: Int, progress: ((Double) -> Void)? = nil) async throws -> [Float] {
        let stream = try await Stream(url, channels: channels)
        var samples: [Float] = []
        samples.reserveCapacity((stream.estimatedCount + 16_000) * channels)
        guard let progress else {
            try stream.fill(&samples, upTo: .max)
            return samples
        }
        let chunk = Int(sampleRate) * 10 * channels
        while !stream.finished {
            try Task.checkCancellation()
            try stream.fill(&samples, upTo: samples.count + chunk)
            progress(min(1, Double(samples.count / channels) / Double(max(1, stream.estimatedCount))))
        }
        return samples
    }

    /// 依序讀出 16 kHz Float32，不用一次解碼整段（長錄音分段轉錄，design §21.16）。只能在同一個執行緒依序用
    ///
    /// 讀到壞掉的一小段（Teams 下載的錄音常有幾個壞的 AAC 封包，AVAssetReader 會在那裡整個停掉，-11800／-50）：
    /// 從壞掉的地方往後跳一點重新開始讀，跳過的時間補靜音，後面的時間點才對得上（KelNote）
    final class Stream {
        private let asset: AVURLAsset
        private let track: AVAssetTrack
        private let channels: Int
        private var reader: AVAssetReader
        private var output: AVAssetReaderTrackOutput
        /// 依檔案長度估計的取樣數（每個聲道），算進度用
        let estimatedCount: Int
        private(set) var finished = false
        /// 跳過了幾段壞掉的地方、一共幾秒（補成靜音）
        private(set) var skips = 0
        private(set) var skippedSeconds = 0.0
        /// 已經交出去的長度（秒）：下一個取樣應該在的時間
        private var position = 0.0
        /// 重新開始讀之後，第一個 buffer 前面要補多少靜音
        private var resumed = false
        /// 同一個地方一直讀不過去時，越跳越遠
        private var skipStep = 0.5
        private static let maxSkips = 200

        init(_ url: URL, channels: Int = 1) async throws {
            asset = AVURLAsset.precise(url)
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw AudioDecoderError.noAudioTrack }
            self.track = track
            self.channels = channels
            (reader, output) = try Self.start(asset, track, channels: channels, from: 0)
            if let duration = try? await asset.load(.duration).seconds, duration.isFinite {
                estimatedCount = Int(duration * sampleRate)
            } else {
                estimatedCount = 0
            }
        }

        private static func start(_ asset: AVURLAsset, _ track: AVAssetTrack, channels: Int, from seconds: Double) throws
            -> (AVAssetReader, AVAssetReaderTrackOutput) {
            let reader: AVAssetReader
            do { reader = try AVAssetReader(asset: asset) } catch { throw AudioDecoderError.unreadable(error.localizedDescription) }
            if seconds > 0 {
                reader.timeRange = CMTimeRange(start: CMTime(seconds: seconds, preferredTimescale: 1000), end: .positiveInfinity)
            }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            output.alwaysCopiesSampleData = false
            reader.add(output)
            guard reader.startReading() else {
                throw AudioDecoderError.unreadable(reader.error?.localizedDescription ?? String(localized: "無法開始讀取"))
            }
            return (reader, output)
        }

        /// 接著讀，直到 samples 至少有 count 個取樣或讀完
        func fill(_ samples: inout [Float], upTo count: Int) throws {
            while samples.count < count, !finished {
                guard let buffer = output.copyNextSampleBuffer() else {
                    if reader.status == .failed {
                        try skipDamage(after: reader.error)
                        continue
                    }
                    finished = true
                    return
                }
                guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
                let length = CMBlockBufferGetDataLength(block)
                guard length >= 4 else { continue }
                if resumed {
                    resumed = false
                    let at = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                    if at.isFinite, at > position {
                        let gap = Int(((at - position) * sampleRate).rounded())
                        samples.append(contentsOf: repeatElement(0, count: gap * channels))
                        position += Double(gap) / sampleRate
                        skippedSeconds += Double(gap) / sampleRate
                    }
                }
                // block buffer 不一定連續，用複製的方式最保險
                var chunk = [Float](repeating: 0, count: length / 4)
                let status = chunk.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: (length / 4) * 4, destination: $0.baseAddress!)
                }
                if status == kCMBlockBufferNoErr {
                    samples.append(contentsOf: chunk)
                    position += Double(chunk.count / channels) / sampleRate
                    skipStep = 0.5
                }
            }
        }

        /// 讀到壞掉的地方：從目前的位置往後跳一點重新開始。一開始就讀不了、跳太多次，照原本回報讀不到
        private func skipDamage(after error: Error?) throws {
            let reason = error?.localizedDescription ?? String(localized: "讀取中斷")
            let duration = Double(estimatedCount) / sampleRate
            guard position > 0, skips < Self.maxSkips, duration == 0 || position + skipStep < duration else {
                if position > 0, duration > 0, position + skipStep >= duration { finished = true; return }   // 壞在最後面：前面的照用
                throw AudioDecoderError.unreadable(reason)
            }
            skips += 1
            let from = position + skipStep
            skipStep = min(skipStep * 2, 30)
            decodeLog.info("audio decode: damaged at \(String(format: "%.2f", self.position), privacy: .public)s (\(reason, privacy: .public)), resuming at \(String(format: "%.2f", from), privacy: .public)s")
            (reader, output) = try Self.start(asset, track, channels: channels, from: from)
            resumed = true
        }
    }

    /// 寫成 16 kHz 單聲道 16-bit WAV（匯出 wav、macOS 內建辨識的暫存檔都用這個）
    /// progress：寫了多少 ÷ 全部（匯出的進度，design §94）；有給時每一段看取消，取消時刪掉寫到一半的檔案
    static func writeWAV(_ samples: [Float], to url: URL, progress: ((Double) -> Void)? = nil) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        var index = 0
        while index < samples.count {
            let count = min(160_000, samples.count - index)
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count))!
            buffer.frameLength = AVAudioFrameCount(count)
            samples[index..<(index + count)].withUnsafeBufferPointer {
                buffer.floatChannelData![0].update(from: $0.baseAddress!, count: count)
            }
            try file.write(from: buffer)
            index += count
            if let progress {
                if Task.isCancelled {
                    file.close()
                    try? FileManager.default.removeItem(at: url)
                    throw CancellationError()
                }
                progress(Double(index) / Double(max(1, samples.count)))
            }
        }
        file.close()
    }
}

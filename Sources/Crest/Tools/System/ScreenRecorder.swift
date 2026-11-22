import Foundation
import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

/// Records a display to .mov with ScreenCaptureKit + AVAssetWriter.
/// Crest's own windows (the notch) are excluded from the recording.
final class ScreenRecorder: NSObject, ObservableObject, SCStreamOutput, SCStreamDelegate {
    static let shared = ScreenRecorder()

    @Published private(set) var isRecording = false
    @Published private(set) var isStarting = false
    @Published private(set) var startDate: Date?
    @Published var errorMessage: String?
    @Published private(set) var needsPermission = false

    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var micInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var outputURL: URL?
    private let sampleQueue = DispatchQueue(label: "crest.recorder.samples", qos: .userInitiated)

    // MARK: Start

    func start(displayID: CGDirectDisplayID?, systemAudio: Bool, microphone: Bool, showCursor: Bool, to url: URL) {
        guard !isRecording, !isStarting else { return }
        isStarting = true
        errorMessage = nil
        needsPermission = false
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.begin(displayID: displayID, systemAudio: systemAudio, microphone: microphone,
                                     showCursor: showCursor, url: url)
            } catch {
                await MainActor.run {
                    self.isStarting = false
                    self.cleanup()
                    let ns = error as NSError
                    if ns.domain == SCStreamErrorDomain && ns.code == SCStreamError.userDeclined.rawValue {
                        self.needsPermission = true
                        self.errorMessage = "Allow Crest in Privacy & Security › Screen Recording."
                    } else {
                        self.needsPermission = !CGPreflightScreenCaptureAccess()
                        self.errorMessage = self.needsPermission
                            ? "Allow Crest in Privacy & Security › Screen Recording."
                            : "Couldn't start recording: \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    private func begin(displayID: CGDirectDisplayID?, systemAudio: Bool, microphone: Bool, showCursor: Bool, url: URL) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
            throw NSError(domain: "Crest", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display to record."])
        }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])

        let scale = NSScreen.screens.first { $0.displayID == display.displayID }?.backingScaleFactor ?? 2
        // Keep within encoder limits while staying sharp.
        var w = Int(CGFloat(display.width) * scale)
        var h = Int(CGFloat(display.height) * scale)
        let maxW = 7680
        if w > maxW { h = h * maxW / w; w = maxW }
        w -= w % 2; h -= h % 2

        let config = SCStreamConfiguration()
        config.width = w
        config.height = h
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = showCursor
        config.queueDepth = 6
        config.capturesAudio = systemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        var useMic = false
        if #available(macOS 15.0, *), microphone {
            config.captureMicrophone = true
            useMic = true
        }

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let useHEVC = w > 4096 || h > 2304
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: useHEVC ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: min(60_000_000, w * h * 5),
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoMaxKeyFrameIntervalKey: 120,
            ] as [String: Any],
        ])
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw NSError(domain: "Crest", code: 2, userInfo: [NSLocalizedDescriptionKey: "Can't encode video."]) }
        writer.add(video)

        var audio: AVAssetWriterInput?
        if systemAudio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.aacSettings(channels: 2))
            a.expectsMediaDataInRealTime = true
            if writer.canAdd(a) { writer.add(a); audio = a }
        }
        var mic: AVAssetWriterInput?
        if useMic {
            let m = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.aacSettings(channels: 1))
            m.expectsMediaDataInRealTime = true
            if writer.canAdd(m) { writer.add(m); mic = m }
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        if audio != nil { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue) }
        if #available(macOS 15.0, *), mic != nil {
            try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: sampleQueue)
        }

        guard writer.startWriting() else { throw writer.error ?? NSError(domain: "Crest", code: 3) }

        sampleQueue.sync {
            self.writer = writer
            self.videoInput = video
            self.audioInput = audio
            self.micInput = mic
            self.sessionStarted = false
        }
        self.stream = stream
        self.outputURL = url

        try await stream.startCapture()

        await MainActor.run {
            self.isStarting = false
            self.isRecording = true
            let start = Date()
            self.startDate = start
            LiveActivityCenter.shared.timer = .init(symbol: "record.circle", tint: Palette.red,
                                                    endDate: nil, startDate: start, pausedText: nil)
        }
    }

    private static func aacSettings(channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC,
         AVSampleRateKey: 48_000,
         AVNumberOfChannelsKey: channels,
         AVEncoderBitRateKey: channels == 1 ? 96_000 : 160_000]
    }

    // MARK: Stop

    /// Stops and finalizes the file. `done` receives the movie URL on success.
    func stop(done: ((URL?) -> Void)? = nil) {
        guard isRecording, let stream else { done?(nil); return }
        isRecording = false
        Task { [weak self] in
            try? await stream.stopCapture()
            self?.finish(done: done)
        }
    }

    private func finish(done: ((URL?) -> Void)?) {
        sampleQueue.async { [weak self] in
            guard let self else { return }
            let url = self.outputURL
            guard let writer = self.writer, writer.status == .writing, self.sessionStarted else {
                self.writer?.cancelWriting()
                if let url { try? FileManager.default.removeItem(at: url) }
                DispatchQueue.main.async {
                    self.cleanup()
                    self.errorMessage = "Nothing was recorded."
                    done?(nil)
                }
                return
            }
            self.videoInput?.markAsFinished()
            self.audioInput?.markAsFinished()
            self.micInput?.markAsFinished()
            writer.finishWriting {
                let ok = writer.status == .completed
                DispatchQueue.main.async {
                    self.cleanup()
                    if !ok { self.errorMessage = "Couldn't save the recording." }
                    done?(ok ? url : nil)
                }
            }
        }
    }

    private func cleanup() {
        stream = nil
        sampleQueue.async {
            self.writer = nil
            self.videoInput = nil
            self.audioInput = nil
            self.micInput = nil
            self.sessionStarted = false
        }
        isRecording = false
        startDate = nil
        if LiveActivityCenter.shared.timer?.symbol == "record.circle" {
            LiveActivityCenter.shared.timer = nil
        }
        TimerService.shared.publishLive()
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid, let writer, writer.status == .writing else { return }
        if type == .screen {
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: raw), status == .complete else { return }
            if !sessionStarted {
                writer.startSession(atSourceTime: sampleBuffer.presentationTimeStamp)
                sessionStarted = true
            }
            if let v = videoInput, v.isReadyForMoreMediaData { v.append(sampleBuffer) }
            return
        }
        guard sessionStarted else { return }
        if type == .audio {
            if let a = audioInput, a.isReadyForMoreMediaData { a.append(sampleBuffer) }
        } else if #available(macOS 15.0, *), type == .microphone {
            if let m = micInput, m.isReadyForMoreMediaData { m.append(sampleBuffer) }
        }
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async {
            guard self.isRecording else { return }
            self.isRecording = false
            self.finish { url in
                if let url { CaptureService.shared.didSave(url) }
            }
            self.errorMessage = "Recording stopped: \(error.localizedDescription)"
        }
    }
}

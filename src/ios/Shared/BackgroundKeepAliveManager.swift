//
//  BackgroundKeepAliveManager.swift
//  Antigravity for iOS — Silent background audio keep-alive & iOS background task bridge
//

import Foundation
import Combine
import AVFoundation
import UIKit

@MainActor
final class BackgroundKeepAliveManager: ObservableObject {
    static let shared = BackgroundKeepAliveManager()

    @Published private(set) var isKeepingAlive = false

    private let logger = AppLogger(category: "KeepAlive")
    private var audioPlayer: AVAudioPlayer?
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    private var isInBackground = false
    private var ownsAudioSession = false
    private var interruptionObserver: NSObjectProtocol?

    private static let silentWAVData: Data = makeSilentWAV(sampleRate: 8_000, durationSeconds: 1)

    private init() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleAudioInterruption(typeRaw: typeRaw)
            }
        }
    }

    func prepareForBackground() {
        guard AppSettings.shared.backgroundKeepAliveEnabled,
              shouldKeepAlive(),
              !SpeechRecognizerManager.isRecordingActive else { return }
        startSilentAudioIfNeeded()
    }

    func enterBackground() {
        isInBackground = true
        beginShortBackgroundTaskIfNeeded()
        guard AppSettings.shared.backgroundKeepAliveEnabled,
              shouldKeepAlive(),
              !SpeechRecognizerManager.isRecordingActive else { return }
        startSilentAudioIfNeeded()
    }

    func enterForeground() {
        isInBackground = false
        stopSilentAudio()
        endShortBackgroundTask()
    }

    func stop() {
        stopSilentAudio()
    }

    private func shouldKeepAlive() -> Bool {
        ISHKernel.shared.isBooted
            || !ChatStore.shared.activeSessionIds.isEmpty
            || !ChatStore.shared.pendingApprovalSessionIds.isEmpty
            || AntigravityManager.shared.isUpdatingAgy
    }

    private func startSilentAudioIfNeeded() {
        if let player = audioPlayer, player.isPlaying {
            if !isKeepingAlive { isKeepingAlive = true }
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            ownsAudioSession = true

            let player: AVAudioPlayer
            if let existing = audioPlayer {
                player = existing
            } else {
                player = try AVAudioPlayer(data: Self.silentWAVData, fileTypeHint: AVFileType.wav.rawValue)
                player.numberOfLoops = -1
                player.volume = 0.0
                player.prepareToPlay()
                audioPlayer = player
            }

            if player.play() {
                isKeepingAlive = true
                logger.info("Background keep-alive started")
            }
        } catch {
            logger.warning("Failed to start background keep-alive audio: \(error.localizedDescription)")
        }
    }

    private func stopSilentAudio() {
        audioPlayer?.stop()
        if ownsAudioSession {
            ownsAudioSession = false
            if !SpeechRecognizerManager.isRecordingActive {
                try? AVAudioSession.sharedInstance().setActive(false)
            }
        }
        if isKeepingAlive {
            isKeepingAlive = false
            logger.info("Background keep-alive stopped")
        }
    }

    private func beginShortBackgroundTaskIfNeeded() {
        guard backgroundTaskId == .invalid else { return }
        backgroundTaskId = UIApplication.shared.beginBackgroundTask(withName: "AntigravityBackgroundWork") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endShortBackgroundTask()
            }
        }
    }

    private func endShortBackgroundTask() {
        guard backgroundTaskId != .invalid else { return }
        let taskId = backgroundTaskId
        backgroundTaskId = .invalid
        UIApplication.shared.endBackgroundTask(taskId)
    }

    private func handleAudioInterruption(typeRaw: UInt?) {
        guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            if isKeepingAlive { isKeepingAlive = false }
        case .ended:
            if isInBackground,
               AppSettings.shared.backgroundKeepAliveEnabled,
               shouldKeepAlive(),
               !SpeechRecognizerManager.isRecordingActive {
                startSilentAudioIfNeeded()
            }
        @unknown default:
            break
        }
    }

    private static func makeSilentWAV(sampleRate: UInt32, durationSeconds: UInt32) -> Data {
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)
        let dataSize: UInt32 = byteRate * durationSeconds
        let chunkSize: UInt32 = 36 + dataSize

        var data = Data(capacity: Int(44 + dataSize))
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: "RIFF".utf8)
        appendLE(chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1)) // PCM
        appendLE(channels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }
}

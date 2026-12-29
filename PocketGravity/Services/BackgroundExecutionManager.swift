import Foundation
import UIKit
import AVFoundation
import UserNotifications

/// Keeps active Agent streaming / reasoning / tool loops alive when the user switches apps
/// or locks the screen on iOS 15, using:
/// 1. Standard UIBackgroundTask (~30s grace window).
/// 2. Optional zero-volume silent audio loop with `.mixWithOthers` ONLY while `isRunning == true`
///    (does NOT interrupt music/videos and releases immediately when generation finishes).
/// 3. Optional local notification when a background task completes or awaits tool approval.
@MainActor
final class BackgroundExecutionManager {
    static let shared = BackgroundExecutionManager()

    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var silentPlayer: AVAudioPlayer?
    private var audioSessionActive = false

    private init() {}

    func beginExecution(keepAliveAudio: Bool) {
        startSystemBackgroundTask()
        if keepAliveAudio {
            startSilentAudioKeepAlive()
        }
    }

    func endExecution() {
        stopSilentAudioKeepAlive()
        endSystemBackgroundTask()
    }

    var isInBackground: Bool {
        UIApplication.shared.applicationState != .active
    }

    // MARK: - 1. Standard iOS Background Task

    private func startSystemBackgroundTask() {
        endSystemBackgroundTask()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "PocketGravityAgentRun") { [weak self] in
            Task { @MainActor in
                self?.endSystemBackgroundTask()
            }
        }
    }

    private func endSystemBackgroundTask() {
        if backgroundTaskID != .invalid {
            let id = backgroundTaskID
            backgroundTaskID = .invalid
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    // MARK: - 2. Zero-Volume Non-Intrusive Silent Audio Keep-Alive (Only During Active Runs)

    private func startSilentAudioKeepAlive() {
        guard silentPlayer?.isPlaying != true else { return }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            audioSessionActive = true

            let wavData = Self.makeSilentWAVData(durationSeconds: 1, sampleRate: 8000)
            let player = try AVAudioPlayer(data: wavData, fileTypeHint: AVFileType.wav.rawValue)
            player.numberOfLoops = -1
            player.volume = 0.0
            player.prepareToPlay()
            player.play()
            self.silentPlayer = player
        } catch {
            // Gracefully fall back to standard backgroundTask if audio session cannot activate
            self.silentPlayer = nil
        }
    }

    private func stopSilentAudioKeepAlive() {
        if let player = silentPlayer {
            player.stop()
            silentPlayer = nil
        }
        if audioSessionActive {
            audioSessionActive = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// Generates a minimal 44-byte RIFF/WAVE header + zero-filled PCM silence purely in memory.
    private static func makeSilentWAVData(durationSeconds: Int, sampleRate: UInt32) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate: UInt32 = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = numChannels * (bitsPerSample / 8)
        let dataSize: UInt32 = byteRate * UInt32(max(1, durationSeconds))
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
        appendLE(UInt32(16))         // Subchunk1Size (PCM)
        appendLE(UInt16(1))          // AudioFormat (PCM = 1)
        appendLE(numChannels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }

    // MARK: - 3. Local Completion Notifications

    func requestNotificationPermissionIfNeeded() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            if settings.authorizationStatus == .notDetermined {
                center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
            }
        }
    }

    func notifyIfInBackground(title: String, body: String, enabled: Bool) {
        guard enabled, isInBackground else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = String(body.prefix(120))
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.4, repeats: false)
        let req = UNNotificationRequest(
            identifier: "pg_bg_\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }
}

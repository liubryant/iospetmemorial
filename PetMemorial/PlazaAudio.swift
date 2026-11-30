import AVFoundation
import SwiftUI

enum PlazaSound: String, CaseIterable, Identifiable {
    case beach = "01", slowTime = "02", soundBath = "03", templeBell = "04", lake = "05"
    case sunnyBay = "06", afternoonBreeze = "07", summerRestaurant = "08", sleepingCat = "09", rainforest = "10"

    static let defaultSound: Self = .beach
    var id: String { rawValue }

    var title: String {
        switch self {
        case .beach: L("海风湾沙滩")
        case .slowTime: L("慢时光")
        case .soundBath: L("音愈境")
        case .templeBell: L("禅钟晚夜")
        case .lake: L("湖心谣")
        case .sunnyBay: L("晴日湾")
        case .afternoonBreeze: L("微风午后")
        case .summerRestaurant: L("夏日餐厅")
        case .sleepingCat: L("加菲猫眠时")
        case .rainforest: L("热带雨林梦")
        }
    }

    var resourceURL: URL? {
        Bundle.main.url(forResource: rawValue, withExtension: "m4a", subdirectory: "PlazaSounds")
    }
}

@MainActor
final class PlazaAudioPlayer: ObservableObject {
    @Published var showFailure = false
    private var player: AVAudioPlayer?
    private var currentSound: PlazaSound?
    private var sessionActive = false
    private var interrupted = false

    func update(sound: PlazaSound?, shouldPlay: Bool) {
        if currentSound != sound {
            stop()
            currentSound = sound
            showFailure = false
        }
        guard let sound, shouldPlay, !interrupted else {
            pause()
            return
        }
        guard player?.isPlaying != true else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.ambient)
            try session.setActive(true)
            sessionActive = true
            if player == nil {
                guard let url = sound.resourceURL else { throw CocoaError(.fileNoSuchFile) }
                let next = try AVAudioPlayer(contentsOf: url)
                next.numberOfLoops = -1
                next.volume = 0.32
                next.prepareToPlay()
                player = next
            }
            guard player?.play() == true else { throw CocoaError(.fileReadUnknown) }
            showFailure = false
        } catch {
            stop()
            showFailure = true
        }
    }

    func handleInterruption(_ notification: Notification, sound: PlazaSound?, shouldPlay: Bool) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began {
            interrupted = true
            player?.pause()
            sessionActive = false
        } else {
            interrupted = false
            let options = AVAudioSession.InterruptionOptions(
                rawValue: notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            if options.contains(.shouldResume) { update(sound: sound, shouldPlay: shouldPlay) }
        }
    }

    func stop() {
        player?.stop()
        player = nil
        currentSound = nil
        deactivate()
    }

    private func pause() {
        player?.pause()
        deactivate()
    }

    private func deactivate() {
        guard sessionActive else { return }
        sessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false)
    }
}

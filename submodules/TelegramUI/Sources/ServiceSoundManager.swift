import Foundation
import SwiftSignalKit
import AudioToolbox
import AVFoundation
import AppBundle

private func loadSystemSoundFromBundle(name: String) -> SystemSoundID? {
    let path = "\(getAppBundle().resourcePath!)/\(name)"
    let url = URL(fileURLWithPath: path)
    var sound: SystemSoundID = 0
    if AudioServicesCreateSystemSoundID(url as CFURL, &sound) == noErr {
        return sound
    }
    return nil
}

public final class ServiceSoundManager {
    private let queue = Queue()
    private var messageDeliverySound: SystemSoundID?
    private var incomingMessageSound: SystemSoundID?
    private var chatSignal: AVAudioPlayer?
    private var signalType: Int?
    
    init() {
        self.queue.async {
            self.messageDeliverySound = loadSystemSoundFromBundle(name: "MessageSent.mp3")
            self.incomingMessageSound = loadSystemSoundFromBundle(name: "notification.mp3")
        }
    }
    
    public func playMessageDeliveredSound() {
        self.queue.async {
            if let messageDeliverySound = self.messageDeliverySound {
                AudioServicesPlaySystemSound(messageDeliverySound)
            }
        }
    }
    
    private func makeChatTone(_ type: Int) -> Data {
        let rate = 22050
        let (frequency, duration) = [(820.0, 0.11), (1046.5, 0.16), (659.25, 0.13), (1850.0, 0.022), (510.0, 0.085)][type]
        let count = Int(Double(rate) * duration)
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        append(UInt32(36 + count * 2))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1)); append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: "data".utf8); append(UInt32(count * 2))
        for i in 0..<count {
            let t = Double(i) / Double(rate), phase = 2 * Double.pi * frequency * t
            let envelope = min(1, t * 700) * exp(-5 * t / duration)
            let wave = type == 4 ? sin(phase * (1 - 0.45 * t / duration)) : (type == 1 ? 0.6 * sin(phase) + 0.4 * sin(1.5 * phase) : sin(phase))
            append(Int16(24000 * envelope * wave))
        }
        return data
    }

    public func playIncomingMessageSound(inOpenChat: Bool = false) {
        self.queue.async {
            let defaults = UserDefaults.standard, key = "ayu.plugin.runtime.in_chat_sound"
            if inOpenChat, defaults.bool(forKey: key), defaults.bool(forKey: key + ".enabled") {
                let type = max(0, min(4, defaults.integer(forKey: key + ".sound_type")))
                if self.signalType != type || self.chatSignal == nil {
                    if type == 0, let url = getAppBundle().url(forResource: "notification", withExtension: "mp3") {
                        self.chatSignal = try? AVAudioPlayer(contentsOf: url)
                    } else { self.chatSignal = try? AVAudioPlayer(data: self.makeChatTone(type)) }
                    self.signalType = type
                }
                if let signal = self.chatSignal {
                    signal.currentTime = 0
                    signal.volume = Float(max(1, min(10, defaults.integer(forKey: key + ".volume") + 1))) / 10
                    if signal.play() { return }
                }
            }
            if let incomingMessageSound = self.incomingMessageSound {
                AudioServicesPlaySystemSound(incomingMessageSound)
            }
        }
    }
    
    public func playVibrationSound() {
        self.queue.async {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
    }
    
    public func playLockSound() {
        self.queue.async {
            AudioServicesPlaySystemSound(1100)
        }
    }
}

public let serviceSoundManager = ServiceSoundManager()

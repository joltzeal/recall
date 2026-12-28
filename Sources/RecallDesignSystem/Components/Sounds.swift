import AppKit
import SwiftUI

enum RecallSound: String, CaseIterable {
    case completion = "Tink"
    case recovery = "Pop"

    @MainActor
    func makeSound() -> NSSound? {
        // Use a private copy so the volume applies only to this interaction.
        guard let sound = NSSound(named: rawValue)?.copy() as? NSSound else { return nil }
        sound.volume = 0.18
        return sound
    }
}

@MainActor
final class RecallSoundPlayer {
    private var current: NSSound?

    func play(_ cue: RecallSound) {
        // Both system effects have a silent tail. Suppress rapid repeats only during the audible part.
        if let current, current.isPlaying {
            guard current.currentTime >= 0.3 else { return }
            current.stop()
        }
        guard let sound = cue.makeSound() else { return }
        current = sound
        sound.play()
    }
}

struct RecallSoundSamples: View {
    let play: @MainActor (RecallSound) -> Void

    var body: some View {
        HStack {
            RecallButton { play(.completion) } label: {
                RecallLabel(L10n.text("试听完成音"), symbol: "speaker.wave.2")
            }
            RecallButton { play(.recovery) } label: {
                RecallLabel(L10n.text("试听恢复音"), symbol: "speaker.wave.2")
            }
        }.buttonStyle(Pill())
    }
}

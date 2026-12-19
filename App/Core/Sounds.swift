import AppKit

/// The camera shutter and recording sounds, from macOS's own system sounds when they exist.
enum Sounds {
    private static let systemSounds = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/"
    private static var cache: [String: NSSound] = [:]

    private static func sound(_ file: String, fallback: String) -> NSSound? {
        if let cached = cache[file] { return cached }
        let sound = NSSound(contentsOfFile: systemSounds + file, byReference: true) ?? NSSound(named: fallback)
        if let sound { cache[file] = sound }
        return sound
    }

    private static func play(_ sound: NSSound?) {
        guard Prefs.playSounds, let sound else { return }
        sound.stop()
        sound.play()
    }

    static func shutter() { play(sound("Screen Capture.aif", fallback: "Tink")) }
    static func recordingStarted() { play(sound("begin_record.caf", fallback: "Pop")) }
    static func recordingStopped() { play(sound("end_record.caf", fallback: "Bottle")) }
    static func tick() { play(NSSound(named: "Tink")) }
}

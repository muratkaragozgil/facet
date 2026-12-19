import AppKit

/// Connects the modules to `Features` at launch.
enum FeatureRegistry {
    static func registerAll() {
        Features.annotate = AnnotateModule.shared
        Features.recording = RecordingModule.shared
        Features.scrolling = ScrollingModule.shared
        Features.studio = StudioModule.shared
    }
}

import WhisperKit

/// WhisperKit is the only on-device speech engine that reports the spoken language, which is what
/// the no-picker requirement needs: Apple's Speech framework has voice activity detection and a
/// locale per recogniser, but no language identification.
///
/// For now this only proves the package resolves and links in both the device and the simulator
/// build. The recogniser swap lands behind the same interface as the current one.
enum WhisperAvailability {
    static var engineName: String { "WhisperKit" }
}

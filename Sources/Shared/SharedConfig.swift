import Foundation

/// Values the app and the broadcast extension must agree on.
public enum SharedConfig {
    public static let appGroupID = "group.com.khaledtranslate.livearabictranslator"
    public static let audioPort: UInt16 = 47823
    /// "LAT1" - first four bytes of every frame.
    public static let frameMagic: UInt32 = 0x4C41_5431
    /// "LAT2" - a short text note from the extension, so its state is visible in the app.
    public static let diagnosticMagic: UInt32 = 0x4C41_5432
    public static let defaultSourceLanguage = "en"
    public static let targetLanguage = "ar"
    public static let broadcastExtensionBundleID = "com.khaledtranslate.livearabictranslator.broadcast"
}

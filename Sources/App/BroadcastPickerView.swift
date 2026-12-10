import ReplayKit
import SwiftUI

/// The system's broadcast button. Capture can only start when the user taps this and confirms.
struct BroadcastPickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let view = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        view.preferredExtension = SharedConfig.broadcastExtensionBundleID
        view.showsMicrophoneButton = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}

struct PiPPreviewView: UIViewRepresentable {
    let manager: PiPManager

    func makeUIView(context: Context) -> UIView {
        manager.makeHostView()
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

import SwiftUI

@main
struct LiveArabicTranslatorApp: App {
    private let isSelfTest = ProcessInfo.processInfo.arguments.contains("-pipelineSelfTest")

    var body: some Scene {
        WindowGroup {
            if isSelfTest {
                SelfTestView()
            } else {
                ContentView()
            }
        }
    }
}

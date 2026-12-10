import SwiftUI
import Translation

struct SelfTestView: View {
    @StateObject private var test = PipelineSelfTest()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(test.lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption)
                        .accessibilityIdentifier("selfTestLine")
                }
                if test.finished {
                    Text("self test finished")
                        .font(.headline)
                        .accessibilityIdentifier("selfTestDone")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .translationTask(test.translator.configuration) { session in
            await test.translator.run(session: session)
        }
        .task {
            await test.run()
        }
    }
}

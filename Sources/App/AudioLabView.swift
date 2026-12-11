import SwiftUI
import UniformTypeIdentifiers

/// The three steps of the field diagnosis, in the order the failure has to be split apart.
struct AudioLabView: View {
    @ObservedObject var lab: AudioLab
    @State private var importing = false

    var body: some View {
        List {
            Section {
                Button("1. اختر ملف صوت إنجليزي (١٥ ثانية)") { importing = true }
                    .accessibilityIdentifier("labPickFile")
                Text(lab.fileLine)
                    .font(.footnote)
                    .accessibilityIdentifier("labFileLine")
            } header: {
                Text("Original file")
            } footer: {
                Text("Save the clip in Files first, then pick it here. It runs through the same recogniser the live session uses, without touching the audio session.")
            }

            Section {
                Button(lab.isCapturing ? "2. أوقف تسجيل صوت البث" : "2. سجّل صوت البث") {
                    if lab.isCapturing { lab.stopCapture() } else { lab.startCapture() }
                }
                .accessibilityIdentifier("labCaptureButton")
                LabeledContent("Recorded", value: String(format: "%.1f s", lab.capturedSeconds))
                LabeledContent("Peak", value: String(format: "%.3f", lab.capturedPeak))
                LabeledContent("Rate", value: lab.capturedRate > 0 ? "\(Int(lab.capturedRate)) Hz" : "—")
                Text(lab.captureState)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("labCaptureState")
            } header: {
                Text("Broadcast sample")
            } footer: {
                Text("Start the broadcast first, play the same clip in the other app with the microphone off, then stop the recording.")
            }

            Section {
                Button("3. افحص الصوت المسجّل") {
                    Task { await lab.runCapturedTest() }
                }
                .disabled(lab.capturedSeconds < 0.2 || lab.busy)
                .accessibilityIdentifier("labTranscribeCapture")
                Text(lab.capturedLine)
                    .font(.footnote)
                    .accessibilityIdentifier("labCapturedLine")
            } header: {
                Text("Captured sample")
            } footer: {
                Text("If step 1 gives text and step 3 does not, the capture or the PCM conversion is wrong. If both give text, the live speech session is the problem.")
            }

            if !lab.notes.isEmpty {
                Section("Lab log") {
                    ForEach(lab.notes, id: \.self) { line in
                        Text(line).font(.caption2)
                    }
                }
            }
        }
        .navigationTitle("Audio lab")
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [.audio, .movie, .mpeg4Movie],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { await lab.runFileTest(url: url) }
            case .failure(let error):
                lab.note("picker: \(error.localizedDescription)")
            }
        }
    }
}

import SwiftUI
import Translation

struct ContentView: View {
    @StateObject private var model = SessionViewModel()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.title2)
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Start the broadcast, and everything on screen gets Arabic captions")
                                .font(.headline)
                            Text("Control Center: press the record button, choose Live Arabic Capture, then come back here and press start. The microphone is under مصدر الصوت if you want to talk instead.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent("Audio frames", value: "\(model.framesReceived)")
                } header: {
                    Text("Broadcast")
                }

                Section {
                    Picker("Source language", selection: Binding(
                        get: { model.sourceLanguage },
                        set: { model.setSourceLanguage($0) }
                    )) {
                        Text("Auto detect").tag("auto")
                        ForEach(model.usableLanguages) { option in
                            Text(option.name).tag(option.code)
                        }
                    }
                    .accessibilityIdentifier("sourceLanguagePicker")
                    LabeledContent("Listening in", value: model.activeLanguage.uppercased())
                } header: {
                    Text("Language")
                } footer: {
                    Text("Arabic is always the caption language. The list holds the languages this iPhone can both hear and translate on device.")
                }

                DeviceStatusSection(translator: model.translator,
                                    speechAuthorization: model.speechAuthorization,
                                    onDeviceSpeech: model.onDeviceSpeech)

                Section {
                    PiPPreviewView(manager: model.pip)
                        .frame(height: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .accessibilityIdentifier("pipPreview")
                    Toggle("Float captions over other apps", isOn: Binding(
                        get: { model.pipActive },
                        set: { _ in model.toggleFloatingCaptions() }
                    ))
                    .accessibilityIdentifier("pipToggle")
                    if let error = model.pipError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Floating captions")
                } footer: {
                    Text("Uses a Picture in Picture window, the only way iOS lets an app stay on top of Instagram, TikTok or YouTube. Keep this app open until the floating window appears; after that it keeps running while you watch something else.")
                }

                Section {
                    GeminiKeyRow()
                    NavigationLink("مصدر الصوت") {
                        CaptureSourceView(model: model)
                    }
                    .accessibilityIdentifier("captureSourceLink")
                    NavigationLink("مختبر الصوت: وين يوقف النص") {
                        AudioLabView(lab: model.lab)
                    }
                    .accessibilityIdentifier("audioLabLink")
                } header: {
                    Text("Diagnosis")
                } footer: {
                    Text("The microphone is the source. The other capture paths are here for testing and are not needed for a session.")
                }

                Section("Live captions") {
                    if model.captions.isEmpty {
                        Text("No captions yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.captions.reversed()) { caption in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(caption.arabic.isEmpty ? "..." : caption.arabic)
                                    .font(.title3)
                                    .environment(\.layoutDirection, .rightToLeft)
                                Text(caption.source)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("Activity") {
                    if model.statusLines.isEmpty {
                        Text("Nothing yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(model.statusLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Live Arabic")
        }
        .translationTask(model.translator.configuration) { session in
            await model.translator.run(session: session)
        }
        .task {
            await model.prepare()
        }
    }
}

private struct DeviceStatusSection: View {
    @ObservedObject var translator: TranslationCoordinator
    let speechAuthorization: String
    let onDeviceSpeech: Bool

    var body: some View {
        Section("On this iPhone") {
            LabeledContent("Speech permission", value: speechAuthorization)
            LabeledContent("On-device speech", value: onDeviceSpeech ? "Yes" : "No")
            LabeledContent("Arabic translation", value: translator.availabilityText)
        }
    }
}

/// Everything that is not the microphone lives here, so the first screen stays one thing.
private struct CaptureSourceView: View {
    @ObservedObject var model: SessionViewModel

    var body: some View {
        List {
            Section {
                Picker("Audio source", selection: Binding(
                    get: { model.audioSource },
                    set: { model.setAudioSource($0, reason: "capture settings") }
                )) {
                    ForEach(SessionViewModel.AudioSource.captureSources) { source in
                        Text(source.title).tag(source)
                    }
                }
                .accessibilityIdentifier("audioSourcePicker")
            }

            if model.audioSource == .screen {
                Section("Screen capture") {
                    Button("اختار التطبيق اللي بدك تترجمو") {
                        model.presentScreenCapturePicker()
                    }
                    .accessibilityIdentifier("presentScreenPicker")
                    Text(model.screenCaptureLine.isEmpty ? "…" : model.screenCaptureLine)
                        .font(.callout)
                        .accessibilityIdentifier("screenCaptureState")
                    Button("جرّب بدون منتقي الشاشة") {
                        model.tryScreenCaptureWithoutPicker()
                    }
                    .font(.callout)
                    .accessibilityIdentifier("screenCaptureFallback")
                }
            }

            if model.audioSource == .broadcast {
                Section("Broadcast") {
                    HStack(spacing: 14) {
                        BroadcastPickerView()
                            .frame(width: 44, height: 44)
                            .accessibilityIdentifier("broadcastPicker")
                        Text("Start the system broadcast, then come back.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(model.broadcastConnections == 0
                         ? "البث مش واصل. اضغط الزر فوق وشغّل البث من مركز التحكم"
                         : "البث واصل وشغال")
                        .font(.callout)
                        .foregroundStyle(model.broadcastConnections == 0 ? .orange : .green)
                        .accessibilityIdentifier("broadcastState")
                }
            }
        }
        .navigationTitle("Audio source")
    }
}

/// Paste the Gemini key once. After that the row only says whether a key is saved, with a way to
/// replace it; the key itself is never displayed again.
private struct GeminiKeyRow: View {
    @State private var draft = ""
    @State private var editing = false
    @State private var saved = GeminiKey.exists
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if saved && !editing {
                HStack {
                    Label("مفتاح Gemini محفوظ", systemImage: "checkmark.seal")
                        .foregroundStyle(.green)
                    Spacer()
                    Button("تغيير") { editing = true }
                        .accessibilityIdentifier("geminiKeyChange")
                }
            } else {
                SecureField("الصق مفتاح Gemini", text: $draft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("geminiKeyField")
                Button("احفظ المفتاح") {
                    do {
                        try GeminiKey.save(draft)
                        draft = ""
                        saved = GeminiKey.exists
                        editing = false
                        error = nil
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("geminiKeySave")
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }
}

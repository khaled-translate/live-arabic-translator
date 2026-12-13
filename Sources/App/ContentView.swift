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
                    HStack(spacing: 12) {
                        BroadcastPickerView()
                            .frame(width: 44, height: 44)
                            .accessibilityIdentifier("broadcastStartButton")
                        Text("ابدأ البث من هالزر: بياخد صوت التطبيقات كلها بدون مايك")
                            .font(.callout)
                    }
                    GeminiKeyRow(onChange: { model.keyDidChange() })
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
                        get: { model.floatingEnabled },
                        set: { model.setFloatingEnabled($0) }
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
                    Text("Uses a Picture in Picture window, the only way iOS lets an app stay on top of Instagram, TikTok or YouTube. The window opens when you leave this app, never on top of it, and it closes itself the moment you come back. Close it for good with its own X, which also turns this switch off.")
                }

                Section {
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
    /// Told when the key is saved or erased, so the coordinator can drop its "no key" note.
    var onChange: () -> Void = {}

    @State private var draft = ""
    @State private var editing = false
    @State private var saved = GeminiKey.exists
    @State private var confirmingDelete = false
    @State private var status: String?
    @State private var error: String?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if saved && !editing {
                HStack {
                    Label("مفتاح Gemini محفوظ", systemImage: "checkmark.seal")
                        .foregroundStyle(.green)
                    Spacer()
                    Button("تغيير") {
                        editing = true
                        fieldFocused = true
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("geminiKeyChange")
                }
                if confirmingDelete {
                    // Confirmed in place, not in a dialog: a sheet on a form row can fail to
                    // appear, and then the button looks dead.
                    HStack(spacing: 12) {
                        Text("تمسح المفتاح من الجهاز؟")
                            .font(.callout)
                        Spacer()
                        Button("امسح", role: .destructive) { erase() }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("geminiKeyDeleteConfirm")
                        Button("إلغاء") { confirmingDelete = false }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("geminiKeyDeleteCancel")
                    }
                } else {
                    Button(role: .destructive) { confirmingDelete = true } label: {
                        Label("امسح المفتاح", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("geminiKeyDelete")
                }
            } else {
                // A real system paste button: one tap, no typing, no permission prompt.
                PasteButton(payloadType: String.self) { strings in
                    if let pasted = strings.first { save(pasted) }
                }
                .buttonBorderShape(.roundedRectangle)
                .accessibilityIdentifier("geminiKeyPaste")

                Text("أو اكتبه أو الصقه بالحقل:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("AIza…", text: $draft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                    .accessibilityIdentifier("geminiKeyField")
                Button("احفظ المفتاح") { save(draft) }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("geminiKeySave")
                if saved {
                    Button("إلغاء") { editing = false; draft = "" }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("geminiKeyCancel")
                }
            }
            if let status {
                Text(status).font(.caption).foregroundStyle(.green)
                    .accessibilityIdentifier("geminiKeyStatus")
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("geminiKeyError")
            }
        }
    }

    private func save(_ raw: String) {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        do {
            try GeminiKey.save(key)
            draft = ""
            saved = GeminiKey.exists
            editing = false
            fieldFocused = false
            error = nil
            // Length only: enough to show something landed, nothing of the key itself on screen.
            status = "تم حفظ المفتاح، \(key.count) حرف. من الآن كل جملة تمر على Gemini."
            onChange()
        } catch {
            status = nil
            self.error = "ما انحفظ المفتاح: \(error.localizedDescription)"
        }
    }

    private func erase() {
        confirmingDelete = false
        switch GeminiKey.delete() {
        case .success:
            saved = GeminiKey.exists
            editing = false
            draft = ""
            error = nil
            status = saved
                ? "لسا في مفتاح محفوظ. جرّب تعيد فتح التطبيق."
                : "انمسح المفتاح من الجهاز. رح يرجع النص من ترجمة Apple على الجهاز."
            onChange()
        case .failure(let failure):
            saved = GeminiKey.exists
            status = nil
            error = "ما انمسح المفتاح: \(failure.localizedDescription)"
        }
    }
}

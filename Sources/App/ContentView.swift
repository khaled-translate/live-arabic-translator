import SwiftUI
import Translation

struct ContentView: View {
    @StateObject private var model = SessionViewModel()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        BroadcastPickerView()
                            .frame(width: 44, height: 44)
                            .accessibilityIdentifier("broadcastPicker")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Start system capture")
                                .font(.headline)
                            Text("Tap the button, pick Live Arabic Capture, then open the video app you want translated.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if model.audioSource == .screen {
                        Text(model.screenCaptureLine.isEmpty ? "…" : model.screenCaptureLine)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("screenCaptureState")
                        Button("جرّب بدون منتقي الشاشة") {
                            model.tryScreenCaptureWithoutPicker()
                        }
                        .font(.callout)
                        .accessibilityIdentifier("screenCaptureFallback")
                    }
                    if model.audioSource == .broadcast {
                        Text(model.broadcastConnections == 0
                             ? "البث مش واصل. اضغط الزر فوق وشغّل البث من مركز التحكم"
                             : "البث واصل وشغال")
                            .font(.callout)
                            .foregroundStyle(model.broadcastConnections == 0 ? .orange : .green)
                            .accessibilityIdentifier("broadcastState")
                    }
                    LabeledContent("Audio frames", value: "\(model.framesReceived)")
                } header: {
                    Text("Capture (broadcast is the primary source)")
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
                    Picker("Audio source", selection: Binding(
                        get: { model.audioSource },
                        set: { model.setAudioSource($0, reason: "picker") }
                    )) {
                        ForEach(SessionViewModel.AudioSource.captureSources) { source in
                            Text(source.title).tag(source)
                        }
                    }
                    .accessibilityIdentifier("audioSourcePicker")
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

                Section("Diagnosis") {
                    NavigationLink("مختبر الصوت: وين يوقف النص") {
                        AudioLabView(lab: model.lab)
                    }
                    .accessibilityIdentifier("audioLabLink")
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

# Live Arabic Translator (iOS)

Watch any video on the iPhone, in any app, and read Arabic captions over it.

Built for Khaled: the videos he watches (Instagram reels, TikTok, YouTube) have no Arabic
audio translation on iOS, and Apple's Live Captions / Live Translation do not support Arabic.
This app works around that with system audio capture, on-device speech recognition, on-device
translation, and a floating Picture-in-Picture caption window that stays on top of other apps.

Nothing here costs money and nothing leaves the phone: no API keys, no server, no subscription.

## How it works

1. **Capture** - a ReplayKit Broadcast Upload Extension (`BroadcastExtension`) captures system
   audio, including audio played by other apps (Instagram, TikTok, YouTube). Apple allows this
   only for a broadcast the user starts from the system broadcast picker; an app cannot tap
   another app's audio on its own.
2. **Transport** - the extension streams 16-bit-free raw Float32 PCM to the containing app over
   a loopback TCP socket (`127.0.0.1:47823`), framed by `AudioFrame`.
3. **Transcribe** - `SFSpeechRecognizer` with `requiresOnDeviceRecognition = true`.
4. **Translate** - Apple's `Translation` framework, on-device models, English -> Arabic, then a
   light Levantine touch-up (`LevantineGlossary`).
5. **Show** - `AVPictureInPictureController` with an `AVSampleBufferDisplayLayer`: the PiP window
   is the only surface iOS lets an app draw over another app, so the caption text is rendered
   into frames and floated above Instagram.

## What is proven, and what is not

| Piece | Where it is checked | Status |
|---|---|---|
| Project builds for iOS Simulator | GitHub Actions, macOS runner | see latest `ci-log` branch / Actions tab |
| Frame codec, caption assembler, glossary | XCTest unit tests, simulator | automated |
| App launches, UI renders, permissions screen | XCUITest, simulator | automated |
| System audio capture from Instagram | **physical iPhone only** | not provable in a simulator |
| On-device Arabic translation models | **physical iPhone only** (download + quality) | not provable in a simulator |
| Floating PiP captions over another app | **physical iPhone only** | not provable in a simulator |
| Installing on the iPhone | needs an Apple signing identity | not done |

Apple's own documentation says simulators do not replicate all device features
(https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices),
and that Safari extensions and system capture surfaces behave differently from a real device.

## Build locally (Mac)

```
brew install xcodegen
xcodegen generate
open LiveArabicTranslator.xcodeproj
```

The Xcode project is generated from `project.yml` and is intentionally not committed.

## Build in CI

`.github/workflows/ios.yml` builds for the simulator and runs the unit and UI tests on every push
to `main`, then pushes the raw `xcodebuild` output to the `ci-log` branch so the log can be read
without a browser.

## Known limits (honest list)

- Arabic is Modern Standard from Apple's model; the Levantine pass is a small phrase map, not a
  real dialect model. Street slang and heavy swearing will still come out weak.
- Capture starts only when the user taps the broadcast button and confirms the system sheet.
  There is no way to start it silently.
- The PiP window shows one or two lines at a time; it is not a full transcript.
- Source language is fixed to English in this version (Instagram content is mostly English);
  other source languages need a picker and a downloaded speech model.

## Languages

Arabic is always the caption language. The source language can be any language the iPhone can
both hear and translate, and the list is asked from the phone at runtime
(`LanguageCatalog`), not hard coded: `SFSpeechRecognizer.supportedLocales()` for speech and
`LanguageAvailability` for the English/German/Turkish/etc to Arabic pair.

- **Auto detect** (default): the recognizer starts in English, and `LanguageAutoDetector` reads
  the recognized text with `NLLanguageRecognizer`. When the same different language is detected
  confidently twice in a row, recognition restarts in that language.
- **Manual pick**: choose one language from the list. This is the reliable mode, because auto
  detect can only judge text a recognizer already produced, so a badly wrong starting language
  gives it poor material to work with.

Languages offered when the device supports them: English, Spanish, French, German, Italian,
Portuguese, Dutch, Turkish, Russian, Ukrainian, Polish, Hindi, Indonesian, Japanese, Korean,
Chinese, Thai, Vietnamese. A language is only shown if the phone reports both speech support and
a supported (or installed) Arabic translation pair.

## Pipeline self test

`-pipelineSelfTest` launch argument runs the whole chain inside the app with no microphone and no
Instagram: `AVSpeechSynthesizer` renders a spoken sentence offline, the frames go through the same
encoder and the same loopback socket the capture extension uses, `SFSpeechRecognizer` transcribes
them, the Translation framework turns the transcript into Arabic, and the app prints the result
plus the per language support table. `Tests/AppUITests/PipelineSelfTestUITests.swift` runs it in
CI and prints the report into the build log.

What this proves: the transport, the framing, the recognizer wiring, the translation wiring and the
language table all work on a real iOS runtime. What it does not prove: capturing another app's
audio, which needs the broadcast extension on a physical iPhone.

# Journal

A private journal for iPhone and Mac. Opening the app is writing: it launches
into a focused page and saves as you type. A mic button records your voice,
keeps the audio, and appends an on-device transcript. Time, place and weather
are captured in the background.

Everything is encrypted on the device (AES-GCM, key in iCloud Keychain) before
it syncs through your private CloudKit database. No server of ours exists.

See [`docs/DESIGN.md`](docs/DESIGN.md) for the decisions behind it.

## Build

```sh
brew install xcodegen
xcodegen generate
open Journal.xcodeproj
```

Targets: `Journal` (iOS 26), `JournalMac` (macOS 26, with a ⌥⌘J quick-capture
panel), `JournalCoreTests` (encryption and entry rules; no signing needed).

## Layout

```
Journal/Shared/Core   encryption format, entry model, rules (pure, unit-tested)
Journal/Shared        SwiftData records, keychain, store, editor session, metadata
Journal/Shared/Views  editor, timeline, settings
Journal/iOS           app entry, recorder, on-device transcription
Journal/macOS         app entry, menu bar, quick capture, global hot key
```

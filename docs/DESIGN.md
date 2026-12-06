# Journal — Design Decisions

A personal journal designed to make journaling a habit by being effortless to use.
Security is the top constraint: the journal is the most private data there is.

## Principles

1. **Opening the app is writing.** No "new entry" button, no blank-state screen.
   Launch lands in a focused editor with the keyboard up. Every keystroke autosaves.
2. **Typing first, voice second.** Most entries are typed. Voice is a button inside
   the editor that records audio and appends the on-device transcript to the same entry.
   There is one entry type, not a "text mode" and a "voice mode".
3. **Metadata is passive.** Time, location, weather (and optionally HealthKit) are captured
   asynchronously when the first keystroke or recording starts. Capture never blocks typing.
4. **Capture never depends on the network or the Mac.** Local first; sync later.
5. **No server we run sees plaintext.** No Railway, no hosted database, no third-party LLM.

## Architecture

```
iPhone ── editor (typed text + optional audio + on-device transcript) + metadata
   │       SwiftData locally; works offline
   ▼
CloudKit private database ── sync only; payloads encrypted client-side
   ▼
Mac (same SwiftUI codebase, macOS target)
   ├─ quick-capture panel: global hotkey → floating editor (desktop typing)
   └─ Mac mini: local LLM via MLX → tags, themes, mood, reflections,
      written back through CloudKit

iPhone ──Tailscale──▶ Mac mini   only for interactive "ask my journal"
```

### Encryption

- A per-user content key is generated on first launch and stored in **iCloud Keychain**
  (always end-to-end encrypted by Apple), so every device of the user has it.
- Entry text, transcripts, metadata and audio files are encrypted with that key
  (CryptoKit AES-GCM) **before** they reach CloudKit. The guarantee holds whether or not
  Advanced Data Protection is enabled.
- Tailscale (WireGuard, device-to-device) rather than Cloudflare Tunnel, which decrypts
  traffic at Cloudflare's edge and exposes a public hostname.

### Audio

Kept for every voice entry, stored as encrypted CloudKit assets. Audio is sealed and saved
the moment recording stops, before transcription, so a failed transcription never loses it.
Speech-quality AAC runs roughly 15–30 MB/hour: a daily five-minute entry is well under 1 GB/year.

## Desktop text capture

- **Mac:** a menu-bar quick-capture panel in the macOS target (global hotkey, type, close).
  Not a full desktop journal; a fast entry point that writes to the same store.
- **Non-Mac machines:** out of scope. Journaling happens on personal Apple devices.

## Reused from `gabrielsnyder/transcribe`

- `AudioRecorder.swift` (interruption- and salvage-hardened capture)
- `TranscriptionEngine.swift` + `ChunkedTranscriber.swift` (iOS 26 SpeechAnalyzer, on-device)
- Recovery logic from `RecordingStore.swift` (resume interrupted transcription)
- Share Extension + App Group plumbing
- Self-hosted-runner CI / TestFlight pipeline, including the entitlement re-signing fix

## What stays readable to iCloud

Only each entry's id, creation date and modified date, so the timeline can sort without
decrypting. Text, transcripts, place, weather and audio are sealed.

## v1 scope

Instant editor, autosave, passive metadata, voice-append, timeline, search, Mac quick capture.
No analysis yet. Known v1 limit: editing the same entry on two devices at once is
last-writer-wins.

## Setup only the owner can do

1. Apple Developer: App ID with iCloud/CloudKit, App Group, WeatherKit; a CloudKit container.
2. GitHub: register the Mac mini's self-hosted runner with this repo.
3. Copy the TestFlight signing secrets from `transcribe` to this repo.

# Release checklist

## Before sync works in TestFlight (one time, then whenever record types change)

TestFlight and App Store builds use CloudKit's **Production** environment, which starts
empty; Xcode builds use **Development**, where SwiftData creates the schema on first save.

1. Run a development build from Xcode (iPhone or Mac) so both record types exist in
   Development: `CD_EntryRecord` and `CD_AttachmentRecord`. Check under CloudKit Console →
   `iCloud.com.gabrielsnyder.Journal` → Development → Record Types.
2. CloudKit Console → **Deploy Schema Changes**.

Needed again only when a new `@Model` type or stored property is added; changes inside the
sealed (encrypted) content don't touch the schema.

Status: **not yet done.** Until it is, TestFlight builds work but don't sync.

## Every TestFlight build

- Automatic once the App Store Connect API key secrets are set (see `.github/workflows/ci.yml`):
  every green build on `main` uploads, build number = UTC timestamp.
- By hand: Xcode → scheme Journal → Any iOS Device → Product → Archive → Distribute App →
  TestFlight Internal Only.

## Still to do

- Real app icon artwork (current one is a placeholder; `python3 scripts/build_icon.py art.png`).
- macOS TestFlight: add the macOS platform to the App Store Connect app, then a Mac deploy job.

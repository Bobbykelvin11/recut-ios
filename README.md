# ReCut (iOS)

A fast re-edit app: turn your own video into a fresh, visibly re-edited version in about a minute.
Everything runs on the iPhone (AVFoundation, Core Image, Core Text, Apple Speech). No accounts, no uploads, no paid APIs.

## What it does
- Import a video from Photos or Files. Output is 9:16 1080x1920 by default (4:5, 1:1, Original also available).
- **Opening**: pick the moment the video starts with (split at the playhead, or move any clip to the start).
- **Hook**: big animated text over the first 1-4 seconds, editable, 5 styles.
- **Sound**: keep the original sound at any volume or turn it off; add a sound file from Files (or the sound of another video); record a voiceover in the app. Volume per track. Apple Music tracks are copy-protected and cannot be used.
- **Captions**: on-device speech recognition, editable lines, 5 styles, adjustable position. Plus free text overlays with position, size and timing.
- **Cut**: trim, split, reorder, delete clips; speed 0.5x-2x.
- **Reframe**: zoom, pan and mirror.
- **Look**: 8 color grades with intensity.
- **Quick Re-edit**: one tap for a new opening, a hook, captions, the Vivid look and a slight zoom, then tweak.
- **Export**: H.264 MP4 with no metadata copied from the source, saved to Photos and to Files > On My iPhone > ReCut, with a "Saved" report listing every change.

Every change is visible or audible. ReCut has no hidden frames, invisible noise or other tricks.

## Build
GitHub Actions (macos-15): `swift test` for the core, then XcodeGen + `xcodebuild archive CODE_SIGNING_ALLOWED=NO`, packaged as an unsigned `ReCut.ipa` artifact for Sideloadly / AltStore. One target, one App ID, no extensions, no App Groups.

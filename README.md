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

## AI Re-edit (1.1)
One tap does it all, then lands in the normal editor (one Undo reverts everything):
1. On-device captions (Apple Speech).
2. Dead-air removal from audio levels (Settings: silence level, minimum pause; a 0.25 s natural gap is kept).
3. Best opening: scores loudness, speech, motion (frame differencing) and faces/saliency (Vision) and moves the strongest 2-4 s to the front.
4. Hook line plus 3 tap-to-swap alternatives, written from the transcript.
5. Look and gentle reframe from brightness/saturation and face position (face kept in frame for 9:16).
6. Voiceover script sized to the new length, shown as a teleprompter in the recorder; suggests replacing the original sound when there is little speech.
7. Summary card of every change and which engine wrote the text.

Writing engines, in order: Apple Foundation Models (on device, iOS 26+ with Apple Intelligence), your own free Groq key
(llama-3.3-70b-versatile, then llama-3.1-8b-instant; key kept in the Keychain; only transcript text is sent), then offline templates.

## Build
GitHub Actions (macos-15): `swift test` for the core, then XcodeGen + `xcodebuild archive CODE_SIGNING_ALLOWED=NO`, packaged as an unsigned `ReCut.ipa` artifact for Sideloadly / AltStore. One target, one App ID, no extensions, no App Groups.

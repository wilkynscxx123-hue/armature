# Armature

A native video editor and character animator for iPhone and iPad, written from nothing in Swift, SwiftUI, Metal, Core Image and AVFoundation. iOS 17 or later. No web view, no server: every tool, including the AI ones, runs on the device.

## What is in it

- **Editing**: layers and clips, nested compositions, split, trim, ripple delete, groups, parents and nulls, cameras with depth, markers, undo history.
- **Animation**: keyframes on every property, curve editor with springs, speed ramps with optical flow, motion blur, masks, mattes, 23 blend modes, puppet pins, text animators.
- **Effects**: 175 effects in 18 groups, each with live animated previews, search, favourites, recents, your own presets with collections, import and export. Effects can be stacked or wired as nodes.
- **Characters**: separates a figure in a picture or video into up to 23 parts with joints, rebuilds what was hidden (pictures only) and can show the rebuilt pixels in red, brushes to correct parts, merge and split, poses, and 15 movement presets made of ordinary keyframes.
- **Assistant**: turns sentences such as "fade in and shake it on the beat" into real edits you can see and undo.
- **Smart tools**: background removal, tracking, captions from speech, beat detection, upscaling, picture correction, object removal, reframing.
- **Sound**: volume and pan keyframes, five-band equaliser, noise reduction, voice lift, reverb, echo, pitch, voice recording while the project plays, and lowering other sounds under a voice.
- **Templates**: six starting projects made of ordinary layers. Any layer can take another picture or video and keep its movement, masks and effects.
- **Colour looks**: import 3D `.cube` files and mix them in.
- **Project files**: pack a whole project with its media into one `.armature` file, and open one on another device.
- **Seven layouts** you can rearrange, rename and keep. Switching never changes the project.
- **Export**: MP4 (H.264, HEVC), MOV with transparency (ProRes where the device can encode it, HEVC otherwise), GIF, PNG frames, sound only.

## Honest limits

- The part model learned from photographs of people. Drawings and anime work, but often need their joints and edges corrected by hand.
- In videos, areas hidden behind another part are not rebuilt.
- The assistant understands editing vocabulary, not free conversation. On devices with Apple Intelligence it also asks Apple's on-device model to rephrase unusual wording.
- iOS does not let apps use the GPU in the background, so exporting needs Armature to stay open.
- Captions need a language whose speech recognition works offline on the device.

## Safety

The app contains no networking code. It asks for three permissions, each only when you use the tool that needs it: adding to Photos, speech recognition (kept on the device) and the microphone. Projects, presets, captions, colour looks and `.armature` files are checked when they are read; damaged values are repaired or the file is refused, and file names can never point outside a project's own folder.

## Build

Open `Armature.xcodeproj` in Xcode 26, choose your team under Signing & Capabilities, and run. Every push is tested on iPhone and iPad simulators and packaged as an unsigned `.ipa` by GitHub Actions.

`tools/` holds the scripts that turned the two neural networks into Core ML files. Their licences are in `Armature/Licences.txt`.

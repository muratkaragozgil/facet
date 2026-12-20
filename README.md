<div align="center">

<img src="docs/icon.png" width="128" height="128" alt="Facet's icon: a violet isometric cube inside four capture brackets, with one facet lifted out">

# Facet

**Screenshots, screen recordings and annotations, from the menu bar.**

Capture an area, a window, the whole screen or a page that scrolls. Record video or GIF with your
camera, voice, clicks and keystrokes. Mark it up, pin it above everything, or paste it straight
into another app.

[![Download](https://img.shields.io/github/v/release/muratkaragozgil/facet?label=download&color=7C3AED)](https://github.com/muratkaragozgil/facet/releases/latest)
[![macOS](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)](#install)
[![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](#build-from-source)
[![Dependencies](https://img.shields.io/badge/dependencies-none-2EA44F)](#how-it-is-put-together)
[![Network](https://img.shields.io/badge/network-none-2EA44F)](#privacy)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

<img src="docs/screenshots/annotate.png" width="100%" alt="The Annotate editor with arrows, numbered steps, a highlight and a blurred email address on a sample dashboard, framed by a gradient background">

</div>

Facet is a native Mac app written from scratch with Apple's frameworks only (ScreenCaptureKit,
AVFoundation, Vision, Core Image, AppKit and SwiftUI). No third-party code, no network access, no
account.

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/quick-access.png" alt="Three Quick Access cards stacked in the bottom-left corner: a recording, an area capture and an annotated screenshot with Copy and Save buttons"></td>
    <td width="50%"><img src="docs/screenshots/recording.png" alt="An area recording in progress with a click highlight, a keystroke bubble showing Shift-Command-4 and the recording control bar"></td>
  </tr>
  <tr>
    <td><b>Quick Access.</b> Every capture lands as a card: copy, save, annotate, pin or drag it into any app.</td>
    <td><b>Record.</b> Clicks, keystrokes, microphone and computer audio, with a control bar that stays out of the video.</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/studio.png" alt="Studio zoomed in on a click, with a gradient background, a large smoothed pointer, a timeline of zoom segments and the layout inspector"></td>
    <td><img src="docs/screenshots/video-editor.png" alt="The video editor with a filmstrip trim bar, format, resolution and quality settings, and Open in Studio"></td>
  </tr>
  <tr>
    <td><b>Studio.</b> Smart zooms that follow your clicks, a smooth pointer and a background, for demo videos.</td>
    <td><b>Video editor.</b> Trim, change the resolution, mute, export MP4 or GIF.</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/scrolling-capture.png" alt="Scrolling Capture outlining a long documentation page, with its panel showing the stitched preview, the image size and Auto-scroll"></td>
    <td><img src="docs/screenshots/history.png" alt="The Capture History window with a grid of area, window, scrolling, fullscreen, recording and GIF captures"></td>
  </tr>
  <tr>
    <td><b>Scrolling Capture.</b> Scroll, or let Facet scroll for you, and get one long image.</td>
    <td><b>History.</b> Every capture of the last month, filterable, one click to reopen.</td>
  </tr>
</table>

## Features

| Feature | What it does |
|---|---|
| **Capture** | Area with a crosshair and a pixel magnifier that reads out colors (Shift for a square, Option from the center, Space to move while dragging, arrow keys to nudge by a point), previous area, fullscreen, window (with its shadow, or on wallpaper, a color or a gradient), self-timer, freeze the screen, hide desktop icons, pointer on or off |
| **Paste once** | Area and window captures go straight to the clipboard with a card in the corner. The first paste closes the card and deletes the capture; nothing piles up. Save, Annotate or Pin on the card keeps it. Marked transient so clipboard managers skip it, and kept off Universal Clipboard |
| **All-In-One** | ⇧⌘5: select once, then move and resize the selection and pick Capture, Copy, Save, Annotate, Pin, Copy Text, Scrolling Capture, Record Video or Record GIF from its toolbar |
| **Scrolling Capture** | Scroll a page or a list, or let Facet scroll it for you, and get one long image. Sticky headers and footers are kept once; vertical or horizontal |
| **Capture Text** | ⇧⌘2: select text anywhere and it is on the clipboard with its line breaks; QR codes too. On-device Vision, 30+ languages |
| **Record** | MP4 or GIF of an area, a window or a screen. Microphone and computer audio, camera bubble, click highlights, keystroke overlay, countdown, pause, restart and cancel, time in the menu bar. A video editor trims, resizes, mutes and exports GIFs |
| **Studio** | Turns a recording into a polished video: background and padding, smart zooms that follow the pointer, a smoothed and resizable pointer, click effects, landscape, square or vertical export |
| **Annotate** | Arrows (four styles, curved too), lines, rectangles, ellipses, text styles, pencil, smart highlighter, numbered steps, blur, secure pixelate, spotlight, crop with aspect ratios, rotate, flip, resize, combine images, backgrounds with presets, color picker, undo for everything, editable `.facet` projects |
| **Quick Access** | Every capture lands as a card in a corner: copy, save, annotate, pin, drag into any app, swipe to close, ⌘C ⌘S ⌘E ⌘P ⌘W. Restore the last one, save or close them all |
| **Pin** | Float a screenshot above every window. Pinch or ⌘± to resize, scroll for opacity, lock it to click through, arrow keys to nudge |
| **History** | A month of captures (or a day, a week, forever), filterable, one click to reopen any of them |
| **Automation** | `facet://` links for Shortcuts, Raycast, Alfred and scripts (Settings → Advanced lists them) |
| **Menu bar** | Every capture and recording action in one menu. Hide the icon in Settings (or ⌘-drag it away): the shortcuts keep working, and it comes back while you record |

### Shortcuts

| Shortcut | Action |
|---|---|
| ⇧⌘4 | Capture Area (Space: window, Control: copy) |
| ⇧⌘3 | Capture Fullscreen |
| ⇧⌘5 | All-In-One |
| ⇧⌘2 | Capture Text |
| ⌥⇧⌘4 | Scrolling Capture |
| ⌥⇧⌘5 | Record Screen (press again to stop) |

macOS keeps ⇧⌘3, ⇧⌘4 and ⇧⌘5 for its own screenshot tool. The first time you press one, Facet
offers to turn macOS's shortcuts off (the same switch as System Settings → Keyboard → Keyboard
Shortcuts → Screenshots), and Settings → General turns them back on. Every shortcut can be changed in
Settings → Shortcuts.

## Install

1. Download the `.dmg` from the [latest release](https://github.com/muratkaragozgil/facet/releases/latest),
   open it and drag Facet to Applications.
2. Open Facet. It is signed but not notarized, so the first time macOS says it can't verify the
   app: click **Done**, then go to System Settings → Privacy & Security and click **Open Anyway**
   next to Facet. (Or build it yourself, below.)
3. Facet lives in the menu bar. Its welcome window asks for what it needs:
   - **Screen Recording** (required): System Settings → Privacy & Security → Screen & System Audio
     Recording. macOS may ask you to reopen Facet afterwards.
   - **Accessibility** (optional): only for the keystroke overlay in recordings and auto-scroll in
     Scrolling Capture.
   - **Camera** and **Microphone**: asked the first time you turn them on for a recording.

The app is universal (Apple silicon and Intel) and needs macOS 15 or later.

## Privacy

Facet has no network code at all: no cloud upload, no updater, no analytics. Text recognition runs
on your Mac. Captures stay in `~/Library/Application Support/Facet/History` until the history
period you choose ends (paste-once captures are deleted as soon as they are pasted); Save writes
copies wherever you choose.

## Build from source

Requirements: Xcode 27 or later on macOS 15 or later.

```sh
git clone https://github.com/muratkaragozgil/facet.git
cd facet
```

**With your Apple developer team** (recommended: macOS keeps permissions across rebuilds), copy
`Config/Signing.local.xcconfig.example` to `Config/Signing.local.xcconfig`, put your team ID and a
bundle identifier of your own in it, then:

```sh
scripts/install.sh
```

That builds the Release configuration, checks the signature, replaces `/Applications/Facet.app` and
opens it.

**Without a team**, build ad hoc (macOS will ask for Screen Recording again after each rebuild):

```sh
xcodebuild -project Facet.xcodeproj -scheme Facet -configuration Release -derivedDataPath build build CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
```

```sh
ditto build/Build/Products/Release/Facet.app /Applications/Facet.app && open -a Facet
```

`scripts/make-dmg.sh` (add `--adhoc` without a team) builds the disk image in `dist/`, and
`swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset docs/icon.png` redraws the
icon, which is made in code.

## How it is put together

Everything under `App/` is one Swift module (an Xcode folder reference, so new files need no
project edits). The core never imports a feature module: Annotate, Recording, Scrolling Capture and
Studio plug in through the protocols in `App/Core/Features.swift` and are connected in
`App/Main/FeatureRegistry.swift`.

| Folder | What lives there |
|---|---|
| `App/Main` | App delegate and main menu, menu bar, global shortcuts (Carbon), actions, `facet://` links, the macOS screenshot shortcut switch |
| `App/Core` | Settings, coordinate spaces, image helpers, backgrounds and gradient presets, permissions, toasts, sounds, the module protocols and the recording event log format |
| `App/Capture` | ScreenCaptureKit wrapper, the selection overlay (magnifier, window picking, All-In-One toolbar), capture modes, text recognition, desktop icon hiding |
| `App/Output` | Capture items and history, the after-capture pipeline, paste-once captures, copy, save and drag |
| `App/QuickAccess`, `App/Pin`, `App/History`, `App/Settings` | The windows of the same names |
| `App/Annotate` | The editor |
| `App/Recording` | Recorder, recording overlays, video editor, GIF export |
| `App/Scrolling` | Scrolling Capture and its stitcher |
| `App/Studio` | Studio |

## License

[MIT](LICENSE) © 2026 Murat Karagozgil

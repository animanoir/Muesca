# Muesca

A local sound library for macOS. Listen, search and drag sounds straight into Ableton Live or Max/MSP. Written in Swift and AppKit, with no dependencies.

## Install

Requires macOS 14 and the Command Line Tools (`xcode-select --install`).

```sh
./build-app.sh install
open /Applications/Muesca.app
```

## Use

| Action | How |
|---|---|
| Add folders | **Add folder**, ⌘O, or drop them on the window or the Dock icon |
| Remove or rescan a folder | Right-click it. Removing a folder never deletes files |
| Listen | ↑ ↓ to move through sounds, click the waveform to jump |
| Play, pause, stop | The buttons in the bar at the bottom. Space plays or pauses, return starts over, esc stops |
| Volume | The slider at the bottom, or ⌘↑ and ⌘↓ |
| See where a sound lives | The bar at the bottom shows its name, tags and folder. Click the folder to open it in Finder |
| Search | ⌘F. `metal -loud` finds "metal" without "loud" |
| Take a sound to Live or Max | Drag its row. ⌘C copies the file |
| Keep the window above Live | **Float over Live**, ⌘T |

Sounds stay where they are: nothing is moved or copied. New recordings show up on their own once they finish writing.

A waveform appears once Muesca has read the file. That happens one time per file, in the background, starting with whatever is on screen. You can listen and drag before it finishes, and quit halfway: it picks up where it left off.

## Cutting a sound

Press **Edit** in the bottom bar, or E, and use the mouse:

| Action | How |
|---|---|
| Select a part | Drag over the waveform. Drag an edge to adjust it |
| Remove it | **Remove** or ⌫ |
| Keep only that part | **Keep only this** or C |
| Bring a removed part back | Click it: removed parts stay there in grey |
| Listen | Space plays the selection, or the result when nothing is selected |
| Zoom | Pinch, or the mouse wheel. Scroll sideways to move along |
| Undo | ⌘Z, as far back as you want |

Nothing is written until you save, and you can move to another sound and come back without losing the cuts.

- **Save as new** (⌘S) writes `name-2+tags.wav` next to the original.
- **Save pieces** turns each part that is left into its own sound.
- **Replace original** (⇧⌘S) moves the original to the Trash. If a Live Set uses that file, Muesca tells you which one before doing it.

WAV, AIFF and CAF keep their format, and every sample away from the cuts stays identical. Cuts land on zero crossings with a 1 ms fade. MP3, AAC and FLAC are saved as a new 24-bit WAV and cannot be replaced. Markers and metadata inside the file are not carried over.

## Tags live in the file name

`balero_seco+mechanical+dry.wav` is the sound `balero_seco` with two tags. The separator is `+` because commas and spaces split file names inside Max messages. A tag is written in lowercase letters, digits and `-`; a lone number needs three digits, so `kick+808.wav` has a tag and `snare+2.wav` does not.

The file name is the source of truth. `~/Library/Application Support/Muesca/library.sqlite` is only a cache, except for the list of folders.

## Structure

- `Sources/MuescaCore`: names, scanning, search, waveforms and SQLite. No AppKit, covered by tests (`swift test`, which needs Xcode).
- `Sources/MuescaAudio`: decoding, cutting and writing files. Tests check the result sample by sample.
- `Sources/Muesca`: the app.
- `.github/workflows/build.yml`: builds, tests and photographs the app on a Mac. Manual only.

## Roadmap

- [x] Folders, list, search and playback
- [x] Drag out to Live and Max
- [ ] Write tags from the app (renames the file and its `.asd`, warns when a Live Set uses it)
- [x] Play, stop, volume and progress bar
- [x] Manual cutting: remove parts, then save as new or replace
- [ ] Playlists, Anchor and Tray

The Chakra Petch typeface is under the SIL Open Font License (`Resources/Fonts/OFL.txt`).

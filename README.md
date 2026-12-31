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
| Listen | ↑ ↓ to move through sounds, space to stop or replay, click the waveform to jump |
| Search | ⌘F. `metal -loud` finds "metal" without "loud" |
| Take a sound to Live or Max | Drag its row. ⌘C copies the file |
| Keep the window above Live | **Float over Live**, ⌘T |

Sounds stay where they are: nothing is moved or copied. New recordings show up on their own once they finish writing.

## Tags live in the file name

`balero_seco+mechanical+dry.wav` is the sound `balero_seco` with two tags. The separator is `+` because commas and spaces split file names inside Max messages.

The file name is the source of truth. `~/Library/Application Support/Muesca/library.sqlite` is only a cache, except for the list of folders.

## Structure

- `Sources/MuescaCore`: names, scanning, search, waveforms and SQLite. No AppKit, covered by tests (`swift test`, which needs Xcode).
- `Sources/Muesca`: the app.
- `.github/workflows/build.yml`: builds, tests and photographs the app on a Mac. Manual only.

## Roadmap

- [x] Folders, list, search and playback
- [x] Drag out to Live and Max
- [ ] Write tags from the app (renames the file and its `.asd`, warns when a Live Set uses it)
- [ ] Playlists, Anchor and Tray
- [ ] Manual cutting: remove parts, then save as new or replace

The Chakra Petch typeface is under the SIL Open Font License (`Resources/Fonts/OFL.txt`).

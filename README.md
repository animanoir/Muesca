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
| Sort | The button above the list, or the View menu: date created, date modified, name or duration, in either direction. Sorted by a date, the open sound shows it |
| Delete a sound | Right-click it and choose **Delete File**, or ⌘⌫. It works on everything selected. ⌘Z brings it back |
| Take a sound to Live or Max | Drag its row. ⌘C copies the file |
| Keep the window above Live | **Float over Live**, ⌘T |
| Light or dark | The half circle button next to **Float over Live**, or the View menu, which can also follow the system |

Sounds stay where they are: nothing is moved or copied. Deleted files go to the Trash together with their `.asd`, never away for good, and Muesca asks first when there are several or when a Live Set or a Max patch uses one. macOS may not let the app into the Trash, so until you quit it keeps a clone aside for ⌘Z. In that case the sound comes back and a copy stays in the Trash. New recordings show up on their own once they finish writing.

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
- **Replace original** (⇧⌘S) moves the original to the Trash. If a Live Set or a Max patch uses that file, Muesca tells you which one before doing it.

WAV, AIFF and CAF keep their format, and every sample away from the cuts stays identical. Cuts land on zero crossings with a 1 ms fade. MP3, AAC and FLAC are saved as a new 24-bit WAV and cannot be replaced. Markers and metadata inside the file are not carried over.

## Tagging

Press T, or click the **Tags** field, and type them separated by commas: `metal, dry, field`. Next to the field you see what the file will be called before you save.

| Action | How |
|---|---|
| Save | Return, or click anywhere else |
| Save and go on to the next sound | ↓ (or ↑ for the previous one). The cursor stays in the field |
| Complete a tag you already use | Tab |
| Add or remove a tag with one click | The row under the field. While you type it only shows the ones that match |
| Tag several sounds at once | Select them (⌘A, ⇧ or ⌘ and click). The field shows the tags they share |
| Leave without saving | Esc |
| Undo | ⌘Z, up to the last 100 changes. The files get their old names back |
| Rename or remove a tag everywhere | Right-click it in the sidebar |

### Tags live in the file name

`balero_seco+mechanical+dry.wav` is the sound `balero_seco` with two tags. You type commas and Muesca writes `+`, because commas and spaces split file names inside Max messages. Accents, capitals and spaces are cleaned up: `Muy Metálico` becomes `muy-metalico`. A lone number needs three digits, so `kick+808.wav` has a tag and `snare+2.wav` does not.

The analysis file that Live leaves next to a sample (`.asd`) is renamed with it. An existing file is never overwritten.

### Sounds that a project already uses

Renaming a sample breaks the Live Sets and Max patches that use it. Before renaming, Muesca looks for the file in every `.als` and `.maxpat` that Spotlight knows about. If one uses it, the file keeps its name and its tags are saved inside it (in an extended attribute, `xyz.animanoir.muesca.tags`). Search and filters work the same. **Rename anyway** writes them in the name regardless.

The first time, macOS may ask whether Muesca can open Documents, Desktop or an external drive. That is this search. If you say no, the projects in that place are not checked.

The same happens with a sound you drag to Live or Max while that program is still open, since the project may not be saved yet. Tags inside a file are lost if it goes through something that drops extended attributes, such as some cloud services or a USB drive formatted as FAT.

`~/Library/Application Support/Muesca/library.sqlite` is only a cache, except for the list of folders.

## Structure

- `Sources/MuescaCore`: names, tags, scanning, search, waveforms and SQLite. No AppKit, covered by tests (`swift test`, which needs Xcode).
- `Sources/MuescaAudio`: decoding, cutting and writing files. Tests check the result sample by sample.
- `Sources/Muesca`: the app.
- `.github/workflows/build.yml`: builds, tests and photographs the app on a Mac. Manual only.

## Roadmap

- [x] Folders, list, search and playback
- [x] Drag out to Live and Max
- [x] Play, stop, volume and progress bar
- [x] Manual cutting: remove parts, then save as new or replace
- [x] Write tags from the app, one sound or many
- [x] Dark theme
- [x] Delete files and sort by date
- [ ] Playlists, Anchor and Tray

The Chakra Petch typeface is under the SIL Open Font License (`Resources/Fonts/OFL.txt`).

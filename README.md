<img src="app/Shared/AppIcon.icon/Assets/typewriter.png" width="128" alt="">

# RE2Metal

Plays the 1999 PC version of *Resident Evil 2* natively on Apple silicon Macs, iPhone and iPad.
Both stories run as arm64 code, drawn with Metal 4.1. No Windows, no Wine, no emulator.

**This repository contains no part of the game.** You need your own copy from
[GOG](https://www.gog.com/game/resident_evil_2). A script on your Mac turns that copy into the
files the apps are built from.

## What you need

- *Resident Evil 2* from GOG, release 1.0 hotfix5. The converter checks this and refuses other versions.
- A Mac with Apple silicon and macOS 27.
- Xcode 27.
- For the phone app: an iPhone or iPad with an A14 chip or later and iOS 27. A free Apple account is enough.
- [Homebrew](https://brew.sh), for three tools:

```bash
brew install innoextract ffmpeg xcodegen
```

You also need about 4 GB of free space while building.

## Build it

1. Download the offline installer from your GOG library. It is two files,
   `setup_resident_evil_2_….exe` and `setup_resident_evil_2_…-1.bin`. Put both in this folder.
2. Convert your copy (under a minute):

   ```bash
   tools/convert.py
   ```

   This copies the game data, re-encodes the movies and translates the programs. It also takes the art for the
   start screen out of your copy, so the finished app looks like the game it plays.

   If the game is already installed somewhere, pass that folder instead: `tools/convert.py "/path/to/Resident Evil 2"`.
3. For the Mac, build the app and open it:

   ```bash
   tools/build.sh mac
   ```

   ```bash
   open build/RE2Metal.app
   ```

4. For iPhone or iPad, open the project in Xcode:

   ```bash
   tools/build.sh iphone
   ```

   Choose the scheme *RE2Metal iPhone* and your device, choose your team under
   *Signing & Capabilities*, and press Run. With a free account the app works for seven days; press Run again to renew it.

To keep your signing settings, create `app/Local.xcconfig` (Git ignores it):

```
DEVELOPMENT_TEAM = ABCDE12345
BUNDLE_ID = com.yourname.re2metal
```

## Controls

|                 | Controller     | iPhone, iPad                         | Mac                  |
|-----------------|----------------|--------------------------------------|----------------------|
| Move            | Stick or D-pad | Stick                                | Arrows or W A S D    |
| Action, confirm | A              | Action / OK                          | Space, Return, click |
| Run             | B or X         | Push the stick over its edge, or Run | Shift                |
| Cancel          | B or X         | Back                                 | Shift                |
| Raise weapon    | LT or RB       | Aim                                  | Option, right click  |
| Fire            | RT or A        | Fire                                 | Click, Space         |
| Next target¹    | –              | Target                               | –                    |
| Inventory       | Y              | Items                                | Tab                  |
| Map             | LB             | Map                                  | M                    |
| Game's options  | View / Create  | –                                    | O                    |
| Pause           | Menu           | Pause                                | Esc                  |

¹ While the game aims by itself, see below.

- **Controllers** work on every device through Apple's Game Controller framework: Xbox, PlayStation, Nintendo and
  MFi models. The button names above are those of an Xbox controller; *Options* shows the ones on yours. Shots and
  wounds make the controller vibrate. To swap buttons, use *Game Controllers* in the system settings.
- **Touch controls** change with the scene: *Action* turns into *Fire* when the weapon is up, and *Run* and *Action*
  into *Back* and *OK* in menus. Tap *Aim* to keep the weapon raised and tap again to lower it, or hold it and slide
  the thumb onto *Fire*. The stick stays beside the picture wherever the screen has room for it. The controls step
  aside as soon as a controller connects or is used, and return when it disconnects or you tap the screen.
- **Aiming** with touch is up to the game: it turns to the nearest enemy by itself in both modes, and *Target* switches
  to the next one. With a controller, and on the Mac, it does so only in its Arrange Mode, as in the original. This
  changes at once when you connect or disconnect a controller, even in the middle of a game.
- **The selection screen and the pause menu** take the same controls as the game: the stick or the arrows, then the
  action button. On the selection screen, up reaches the options, and so do *Pause*, *Menu* and Esc. On the Mac, the
  mouse points and a click confirms.
- **Options** can be set by touch or mouse, or with a controller: up and down choose, left and right change, A
  switches, B closes.
- **Keyboard and mouse** are for the Mac only. The original layout (C V X Z) works too, and so does the game's own
  key configuration.

## Saved games

The game's own code writes them, in its original format.

- Mac: `~/Library/Application Support/RE2Metal/Saves` (*File › Show Saved Games in Finder*)
- iPhone, iPad: the *Files* app, under *On My iPhone › RE2Metal › Saves*

## How it works

The game's two programs are 32-bit Windows code. `tools/recomp` translates every function in them to C, once, on
your Mac; the C compiler then makes ordinary arm64 code of it. `runtime/` stands in for Windows: files, timing,
sound and movies, and a Metal 4 renderer in place of DirectDraw and Direct3D. A few of the game's functions are
replaced or observed by address (`config/hooks.json`), for example the one that reads the gamepad.

| Folder     | Contents                                                             |
|------------|----------------------------------------------------------------------|
| `tools/`   | converter, art extractor, translator, build script                   |
| `runtime/` | the Windows stand-in, renderer, sound, movies, controllers (C++)     |
| `shaders/` | Metal shaders                                                        |
| `app/`     | the Mac and iPhone apps (SwiftUI), as an XcodeGen project            |
| `tests/`   | `re2cli`, which plays the game from a script, without a window       |

`tools/build.sh cli` builds the test runner (it needs `brew install cmake ninja`). Its options are at the top of
[tests/cli.mm](tests/cli.mm).

The start screen follows the game's own PLAYER SELECT and is put together from pictures in your copy
(`tools/art.py`). It is laid out on the game's 320 × 240 dots and shown where the game shows its picture, so it looks
the same on every screen. It shows where your latest save was made and what you carry in it. To make those pictures
again without converting everything, run `tools/convert.py --only-art`.

The iOS Simulator has no Metal 4, so the app runs there with a black picture. Everything else works, which is
enough to test touch controls and menus.

## Legal

*Resident Evil 2* is the property of Capcom. This project is not connected with, or endorsed by, Capcom or GOG.
Its own code is under the [MIT licence](LICENSE); that licence gives no rights to the game.

The folders `GameData/` and `generated/`, and **any app you build**, contain Capcom's work. They are for your own
use: do not publish or share them. Git ignores all of them.

The typewriter icon is not from the game. It was generated for this project with Google's Nano Banana from a
written description.

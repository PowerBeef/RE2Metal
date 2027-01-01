<p align="center">
  <picture>
    <source media="(max-width: 600px)" srcset="docs/images/hero-phone.webp">
    <img src="docs/images/hero.webp" width="900" alt="RE2Metal: the 1999 PC version of Resident Evil 2, native on Mac, iPhone and iPad. A dark study at night with a typewriter under a green lamp.">
  </picture>
</p>

<p align="center">
  <b>Both stories, running as native arm64 code and drawn with Metal.<br>No Windows, no Wine, no emulator. You bring the game.</b>
</p>

<p align="center">
  <a href="https://github.com/PowerBeef/RE2Metal/releases/latest/download/RE2Metal-Builder.zip"><img src="docs/images/button.webp" width="330" alt="Download RE2Metal Builder"></a>
</p>

<p align="center">
  <img src="docs/images/screen-iphone.webp" width="900" alt="Leon and a zombie in the burning street at the start of the game, on an iPhone. The stick is on the left, Aim, Run and Action are on the right, Items, Map and Pause at the top.">
</p>
<p align="center">
  <img src="docs/images/screen-leon.webp" width="49%" alt="The Mac app: Leon beside the statues in the police station.">
  <img src="docs/images/screen-claire.webp" width="49%" alt="The Mac app: Claire among the shelves of the police archive.">
</p>
<p align="center"><sub>RE2Metal on an iPhone and on a Mac. The game shown is © CAPCOM CO., LTD. 1998, 1999.</sub></p>

<p align="center">
  <a href="#three-steps">Three steps</a> ·
  <a href="#what-you-get">What you get</a> ·
  <a href="#controls">Controls</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#build-it-by-hand">Build it by hand</a>
</p>

> [!IMPORTANT]
> **This project contains no game files.** You need your own copy of *Resident Evil 2* from
> [GOG](https://www.gog.com/game/resident_evil_2). RE2Metal Builder turns it into the apps on your own Mac.

## Three steps

<p align="center">
  <img src="docs/images/builder.webp" width="900" alt="RE2Metal Builder at work: both installer files are dropped into two slots, the steps are ticked off on a typed page, and outside the window the night turns to morning.">
</p>

1. **Get your copy.** Download the offline installer from your GOG library. It is two files, one ending in `.exe` and
   one in `.bin`.
2. **Drop both files on [RE2Metal Builder](https://github.com/PowerBeef/RE2Metal/releases/latest)** and choose where the
   game goes: this Mac, an iPhone or iPad, or both.
3. **Press *Build and Install*.** About a minute later, on a recent Mac, it's morning and the game is ready.

The Builder looks at your Mac first, tells you what is missing and helps you get it.

| You need | |
|---|---|
| **The game** | *Resident Evil 2* from GOG, release 1.0 hotfix5 |
| **A Mac** | Apple silicon, macOS 27, about 4 GB of free space |
| **Xcode 27** | free from the App Store; open it once before you start |
| **[Homebrew](https://brew.sh)** | for three small tools, which the Builder installs for you |
| **For iPhone and iPad** | an A14 chip or later, iOS 27, and an Apple account in Xcode. A free one will do. |

<details>
<summary><b>Installing on an iPhone or iPad</b></summary>
<br>

- Connect the device with a cable once, unlock it and tap *Trust*.
- Turn on *Developer Mode* on the device, under *Settings › Privacy & Security*.
- Add your Apple account in Xcode, under *Settings › Apple Accounts*.

The Builder says which of these is still missing. With a free Apple account the app works for seven days. Then open the
Builder and press the button again: your saves stay, and it needs neither the installer nor much time.

</details>

<details>
<summary><b>What the Builder keeps on your Mac</b></summary>
<br>

The prepared game stays in `~/Library/Application Support/RE2Metal Builder`, about 2 GB, so that the next build is quick.
*File › Delete Prepared Game* frees the space. Installed apps and saves are not touched.

</details>

<p align="center"><img src="docs/images/heartbeat.svg" width="900" alt=""></p>

## What you get

<div align="center">
<table>
  <tr>
    <td width="50%" align="center" valign="top"><img src="docs/images/slot-native.svg" width="120" alt=""><br><b>Native code</b><br>The game’s own code, compiled for Apple silicon</td>
    <td width="50%" align="center" valign="top"><img src="docs/images/slot-metal.svg" width="120" alt=""><br><b>Metal 4.1</b><br>Far sharper than in 1999, with smooth edges</td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top"><img src="docs/images/slot-modern.svg" width="120" alt=""><br><b>Modern controls</b><br>Point where you want to go, as in the later remasters</td>
    <td width="50%" align="center" valign="top"><img src="docs/images/slot-tank.svg" width="120" alt=""><br><b>Tank controls</b><br>For purists: the original ones are one switch away</td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top"><img src="docs/images/slot-stories.svg" width="120" alt=""><br><b>Leon and Claire</b><br>Both stories in one app</td>
    <td width="50%" align="center" valign="top"><img src="docs/images/slot-controllers.svg" width="120" alt=""><br><b>Controllers</b><br>Xbox, PlayStation, Nintendo and MFi, with vibration</td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top"><img src="docs/images/slot-touch.svg" width="120" alt=""><br><b>Made for touch</b><br>Few buttons, and they change with the scene</td>
    <td width="50%" align="center" valign="top"><img src="docs/images/slot-saves.svg" width="120" alt=""><br><b>Your saves</b><br>In the original format, in Finder and Files</td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top"><img src="docs/images/slot-look.svg" width="120" alt=""><br><b>One look</b><br>A start screen made from the art in your copy</td>
    <td width="50%" align="center" valign="top"><img src="docs/images/slot-private.svg" width="120" alt=""><br><b>Private</b><br>Your game stays on your own devices</td>
  </tr>
</table>
</div>

## Controls

### Modern or tank controls

You move as in the later remasters of the series: the character goes where you point on the screen.

- **Push the stick where you want to go,** and the character turns that way and walks.
- **Push it all the way to run.** On the keyboard, hold <kbd>⇧ Shift</kbd>.
- **When the camera changes,** keep holding the stick and the character keeps going the same way. Point it somewhere else,
  and the new picture counts.
- **With the weapon up,** left and right turn and up and down aim, as in the original.
- **Purists get the tank controls of 1999 back** by switching off *Options › Modern controls*, at any time, even in the
  middle of a game. Left and right then turn the character, and up walks ahead. The D-pad of a controller always works
  this way.

### Touch

<p align="center">
  <img src="docs/images/screen-movie.webp" width="900" alt="A zombie looks over its shoulder in one of the game's movies, on an iPhone. The buttons on the right now read OK and Back.">
</p>
<p align="center"><sub>In movies and menus, <i>Action</i> and <i>Run</i> become <i>OK</i> and <i>Back</i>. Picture © CAPCOM CO., LTD.</sub></p>

- **The buttons change with the scene.** *Action* turns into *Fire* when the weapon is up, and into *OK* in movies and menus.
- **Run** by pushing the stick over its edge (with the original controls, only ahead), or with the button.
- **Aim** stays up after a tap; tap again to lower the weapon. Or hold it and slide your thumb onto *Fire*.
- **The game aims for you.** It turns to the nearest enemy by itself, and *Target* switches to the next one.
- **Connect a controller** and the buttons step aside, even in the middle of a game. Tap the screen to get them back.

<p align="center">
  <img src="docs/images/screen-select.webp" width="900" alt="The selection screen on an iPhone: Leon and Claire side by side, Leon chosen, with what he carries below. The stick, the OK button and the options lie beside it.">
</p>
<p align="center"><sub>The selection screen takes the same controls as the game. Picture © CAPCOM CO., LTD.</sub></p>

### Controller

<p align="center">
  <picture>
    <source media="(max-width: 600px)" srcset="docs/images/controller-phone.webp">
    <img src="docs/images/controller.webp" width="900" alt="A controller. LT or RB raise the weapon, RT or A fire, A is action and confirm, B or X run and cancel, Y opens the inventory, LB the map, Menu pauses, View opens the game's options. The stick and the D-pad move.">
  </picture>
</p>

The names are those of an Xbox controller; *Options* in the app shows the ones on yours. Shots and wounds make it
vibrate. To swap buttons, use *Game Controllers* in the system settings.

### Keyboard and mouse, on the Mac

| To | press |
|---|---|
| **Move** | arrows or <kbd>W A S D</kbd> |
| **Action, confirm** | <kbd>Space</kbd>, <kbd>Return</kbd> or click |
| **Run, cancel** | <kbd>⇧ Shift</kbd> |
| **Raise weapon** | <kbd>⌥ Option</kbd> or right click |
| **Fire** | click or <kbd>Space</kbd>, weapon raised |
| **Inventory** | <kbd>Tab</kbd> |
| **Map** | <kbd>M</kbd> |
| **Pause** | <kbd>Esc</kbd> |
| **Game’s options** | <kbd>O</kbd> |
| **Full screen on or off** | <kbd>⌃ ⌘ F</kbd> or <kbd>🌐︎ F</kbd> |

The original layout (<kbd>C V X Z</kbd>) works too, and so does the game's own key
configuration.

<details>
<summary><b>More about menus, aiming and options</b></summary>
<br>

- **The selection screen and the pause menu** take the same controls as the game: the stick or the arrows, then the
  action button. On the selection screen, up reaches the options, and so do *Pause*, *Menu* and <kbd>Esc</kbd>. On the
  Mac, the mouse points and a click confirms.
- **Options** can be set by touch or mouse, or with a controller: up and down choose, left and right change, A switches,
  B closes.
- **Full screen** is how the game opens on the Mac. To play in a window, switch it off in *Options*, in the *View* menu or
  with the green button; the next start follows your last choice. The picture keeps its 4:3 shape unless you turn on
  *Stretch the picture*.
- **Aiming** with a controller, and on the Mac, is up to you in the Original Mode; the game does it only in its Arrange
  Mode, as in 1999. With touch it does so in both. This changes at once when you connect or disconnect a controller.

</details>

### Saved games

The game's own code writes them, in its original format.

- **Mac:** `~/Library/Application Support/RE2Metal/Saves` (*File › Show Saved Games in Finder*)
- **iPhone, iPad:** the *Files* app, under *On My iPhone › RE2Metal › Saves*

<p align="center"><img src="docs/images/heartbeat.svg" width="900" alt=""></p>

## How it works

<p align="center">
  <picture>
    <source media="(max-width: 600px)" srcset="docs/images/pipeline-phone.webp">
    <img src="docs/images/pipeline.webp" width="900" alt="From your copy to the app: the two programs are translated from Windows code to C and then to arm64, 26 movies are converted to H.264, rooms, sound and menu pictures are copied. This project adds Metal, sound, input and saves.">
  </picture>
</p>

The game's two programs are 32-bit Windows code. `tools/recomp` translates every function in them to C, once, on your
Mac; the C compiler then makes ordinary arm64 code of it. `runtime/` stands in for Windows: files, timing, sound and
movies, and a Metal 4 renderer in place of DirectDraw and Direct3D. A few of the game's functions are replaced or
observed by address (`config/hooks.json`), for example the one that reads the gamepad.

| Folder     | Contents                                                                |
|------------|-------------------------------------------------------------------------|
| `builder/` | RE2Metal Builder, the Mac app that runs the tools in a window (SwiftUI) |
| `tools/`   | converter, art extractor, translator, build scripts                     |
| `runtime/` | the Windows stand-in, renderer, sound, movies, controllers (C++)        |
| `shaders/` | Metal shaders                                                           |
| `app/`     | the Mac and iPhone apps (SwiftUI), as an XcodeGen project               |
| `tests/`   | `re2cli`, which plays the game from a script, without a window          |
| `docs/`    | the pictures on this page                                               |

<details>
<summary><b>More for developers</b></summary>
<br>

`tools/build.sh cli` builds the test runner (it needs `brew install cmake ninja`). Its options are at the top of
[tests/cli.mm](tests/cli.mm). [CLAUDE.md](CLAUDE.md) describes the architecture and how to test.

The start screen follows the game's own PLAYER SELECT and is put together from pictures in your copy (`tools/art.py`).
It is laid out on the game's 320 × 240 dots and shown where the game shows its picture, so it looks the same on every
screen. It shows where your latest save was made and what you carry in it. To make those pictures again without
converting everything, run `tools/convert.py --only-art`.

The iOS Simulator has no Metal 4, so the app runs there with a black picture. Everything else works, which is enough to
test touch controls and menus.

</details>

## Build it by hand

Everything the Builder does, in the Terminal. Get this repository (*Code › Download ZIP*, or `git clone`), and the tools:

```bash
brew install innoextract ffmpeg xcodegen
```

Put both files of GOG's installer in the project folder and convert your copy (under a minute). If the game is
already installed somewhere, pass that folder instead: `tools/convert.py "/path/to/Resident Evil 2"`.

```bash
tools/convert.py
```

**For the Mac**, build the app and open it:

```bash
tools/build.sh mac
```

```bash
open build/RE2Metal.app
```

**For iPhone or iPad**, open the project in Xcode, choose the scheme *RE2Metal iPhone*, your device, and your team
under *Signing & Capabilities*, and press Run:

```bash
tools/build.sh iphone
```

To build and install without opening Xcode, name the device: `TEAM=ABCDE12345 tools/build.sh iphone <UDID>`. To keep your
signing settings, create `app/Local.xcconfig` (Git ignores it):

```
DEVELOPMENT_TEAM = ABCDE12345
BUNDLE_ID = com.yourname.re2metal
```

**The Builder itself** comes from `tools/build.sh builder`, or from `builder/RE2Metal Builder.xcodeproj` in Xcode.

## Legal

*Resident Evil 2* is the property of Capcom. This project is not connected with, or endorsed by, Capcom or GOG.
The five screenshots of the game on this page are © CAPCOM CO., LTD. They are here only to show the port at work, and
the licence below does not cover them.

Its own code is under the [MIT licence](LICENSE); that licence gives no rights to the game.

The folders `GameData/` and `generated/`, and **any game app you build**, contain Capcom's work. They are for your own
use: do not publish or share them. Git ignores all of them. RE2Metal Builder as you download it contains nothing from
the game.

The typewriter icon and the room are not from the game. They were generated for this project with Google's Nano Banana
from written descriptions. The other drawings on this page were made for it as well.

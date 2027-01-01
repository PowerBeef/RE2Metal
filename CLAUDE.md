# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

RE2Metal turns a player's own GOG copy of *Resident Evil 2* (1999, PC) into native arm64 apps for macOS 27 and iOS 27, drawn with Metal 4.1. The game's two 32-bit Windows programs are translated to C, and `runtime/` stands in for Windows. The [README](README.md) covers the player's side: requirements, building, controls, saved games.

## Rules

- **Nothing from the game may be committed, published or uploaded.** `GameData/`, `generated/`, `_local/`, the GOG installer and every built app contain Capcom's work. Git ignores them; check what is staged anyway. Pictures, text or code taken from the game do not belong in the source either: the start screen's art is extracted from the player's copy at conversion (`tools/art.py`). The one exception, decided by the owner, are the five screenshots in the README (`docs/images/screen-*.webp`): real pictures of the app, with Capcom's copyright beside them, and neither the title screen nor Capcom's logo. The iPhone ones are the owner's own screenshots from a real iPhone; never replace them with pictures from the simulator or with drawings.
- Work happens on `main` only: no feature branches, no pull requests.

## Commands

```bash
tools/convert.py               # everything, from the GOG installer in this folder (or pass an installed copy's folder)
tools/convert.py --only-code   # translate the programs again: after changing tools/recomp or config/hooks.json
tools/convert.py --only-art    # make the start screen's pictures again: after changing tools/art.py
tools/build.sh mac             # build/RE2Metal.app; the log is build/mac.log
tools/build.sh iphone          # generates the project and opens it in Xcode
tools/build.sh iphone <UDID>   # builds and installs on that device without opening Xcode (TEAM, APP_ID)
tools/build.sh cli             # build/re2cli, the test runner (needs cmake and ninja)
tools/build.sh builder         # build/RE2Metal Builder.app, which does all of this in a window
tools/release.sh               # the signed and notarized download, build/release/RE2Metal-Builder.zip (maintainer only)
```

The iPhone app from the command line, for the simulator (for a device: `generic/platform=iOS`, with the team in `app/Local.xcconfig`):

```bash
(cd app && xcodegen generate -q) && xcodebuild -project app/RE2Metal.xcodeproj -scheme "RE2Metal iPhone" \
  -configuration Release -derivedDataPath build/xcsim -destination "generic/platform=iOS Simulator" build
```

`open build/RE2Metal.app --args -play leon` (or `claire`) skips the start screen. The Mac app opens in full screen; `-fullScreen NO` keeps it in a window.

### Testing

There are no unit tests and no linter. `re2cli` plays the real game off screen from a script; a test is a script plus a look at the pictures and the log it leaves:

```bash
RE2_MUTE=1 RE2_SPEED=4 build/re2cli GameData leon 20 "6:RETURN,18:shot=/tmp/a.png"
```

Times are game seconds. The actions and environment variables are listed at the top of [tests/cli.mm](tests/cli.mm). The most useful are `RE2_CONTROL` (interactive: append lines to a file; the clock stands still between them), `RE2_WATCH` (prints guest memory when it changes), `RE2_FILM` (numbered frames) and `RE2_LOG=2` (every Windows call). `RE2_FAKE_PAD=1` connects a make-believe controller, explained further down in that file. Try changes with both `leon` and `claire`: they are separate programs with different addresses.

`re2cli` covers `runtime/` and the translator, not the apps. For those:

- Running the Mac app uses the player's real saves and settings. `CFFIXED_USER_HOME` moves the saves but not the settings; to separate those, run a copy with another bundle identifier.
- The Builder takes `-workspace <folder>` and `-applications <folder>` (also `-forMac`, `-forPhone`, `-phone`, `-team`, `-appID`) as arguments, so that a test touches neither the player's prepared game nor `/Applications`. The arguments do not separate its settings: for that, run a copy with another bundle identifier. `RE2_BUILDER_TOOLS` replaces the list of folders it looks for tools in. With a folder of make-believe `xcrun`, `xcodebuild` or `brew` scripts in front, missing tools, phones and failures can be played through without any.
- The iOS Simulator has no Metal 4, so the game's picture is black there; menus, touch and game logic work. It also reports a gamepad of its own, so the app starts in controller mode until the screen is tapped.

## Architecture

### Conversion: from .exe to C

`tools/recomp` finds the functions (`discover.py`) and writes one C function for each (`emit.py`) into `generated/<leon|claire>/`, with a table from guest address to function. The support macros are in `runtime/include/recomp.h`. x86 registers are C locals inside a function and are copied to the global `CPU` struct around calls, so hooks and API functions see correct registers and may change them. Flags cross a call only where the translator proved that somebody reads them.

`config/hooks.json` names functions of the original that the runtime replaces or watches, **by address and by the SHA-256 of the executable**. A hook is `extern "C" void hook_x(CPU *c, GuestFn original)` in `runtime/src/hooks.cpp` and needs an address for each of the two programs. The binding is made during translation, so a new or moved hook needs `--only-code` and a rebuild. Hooks carry everything the port adds inside the game: controller input, modern controls, auto-aim, vibration, saving settings early, and telling the app what is going on (`gamepad::Situation`).

Modern controls (`steer` in `hooks.cpp`) turn the character towards where the stick points in the current camera's picture and then tell the game "forward"; walking, collisions, stairs and pushing stay the game's own. The buttons are changed only while the game's control function runs and put back afterwards, because the game derives the next frame's presses from them. After a camera cut the old view counts until the stick moves on by 40°.

### Runtime: the stand-in for Windows

- **Memory** (`guest.h`): guest addresses are 32-bit offsets into one reserved block (`rt::mem`, `w32`, `ptr`, `str`). Guest pointers are `u32`; never store a host pointer in guest memory.
- **Windows functions** are written `API(DLL, Name, argument count) { ... a[0] ... }` and register themselves. The count must be right, because it decides how much of the guest stack is popped. Calling one that is missing ends the game with `call to unimplemented API` in the log. COM objects are method tables passed to `rt::expose`.
- **Several games in one process**: the app can start Leon, end it and start Claire. The game is left with `longjmp`, so destructors do not run. State in static variables must be cleared in an `rt::on_reset` handler.
- **Threads**: the game runs on a thread of its own. The app talks to it only through `plat::`, `gamepad::`, `renderer::` and `audio::`, whose headers say what may be called from where. Callbacks such as `on_situation` arrive on the game's thread.
- **Time** comes from `plat::milliseconds()` only. Pausing and the test runner's speed work by changing that clock.
- **Files**: the game believes it lives in `C:\RE2`; `files.cpp` maps that to the read-only game data, with the save folder mounted inside it. Movies are re-encoded to `.mp4` at conversion and the originals emptied, because the game only checks that they exist. The registry becomes `settings.txt` beside the saves.

### Drawing

`ddraw.cpp` and `d3d.cpp` implement DirectDraw and Direct3D 5 on top of the small interface in `gfx.h`; `renderer.mm` implements that with Metal 4. A `Surface` has its pixels in guest memory and, if Direct3D draws into it, a larger multisampled copy on the GPU. `cpu_newer` and `gpu_newer` say which one is current. Reading a target back (`gfx::read_back`) makes the game wait for the GPU, so it must not happen every frame. A function added to `gfx::`, `movie::` or `renderer::` also needs an empty version in `renderer_simulator.mm`, or the simulator build stops linking. `shaders/shared.h` holds the layouts both sides use.

### Apps

`app/project.yml` (XcodeGen) is the source; the Xcode project is generated and ignored. Both the project and `CMakeLists.txt` pick up everything in `runtime/src`, so new files need no listing, but a new system framework must be added to both. Swift reaches the runtime only through `app/Bridge/RE2Runtime.h`.

- `GameSession` owns the state: which game runs, paused or not, saves, settings.
- `InputHub` turns controllers, touch, keyboard and mouse into either menu moves or the game's gamepad word, and decides whether touch or a controller is in use. In the game, controllers are read directly on the game's thread (`gamepad::read`), not through the app.
- `FullScreen` (Mac) keeps the window and `GameSettings.fullScreen` in step, whichever of the switch in the options, the View menu, the shortcuts or the green button changed it. AppKit ignores a request while a sheet is attached or an animation runs, so it looks again afterwards.
- `GameLook` draws the menus from the player's own art, on the game's 320 × 240 dots and in the same rectangle as the game's 4:3 picture.

### RE2Metal Builder

`builder/` is a Mac app for players who do not want the Terminal. It has no build logic of its own: it runs `tools/convert.py` and `tools/build.sh` in a folder in Application Support, on the copy of this project that travels inside it (`builder/embed.sh` puts it there at build time).

- **It reads what the tools print.** The `==> …` lines, `7 of 26 movies` and `… functions` of the converter, the `CompileC` lines in Xcode's log and the `error: …` texts drive the progress (`Builder.follow`, `Builder.build`) and the explanations (`Trouble` in `Step.swift`). Whoever changes such a line in `tools/` has to look there too.
- `Builder` is the only model; the views only show it. `Tool` runs programs in a process group of their own, so that *Stop* ends everything they started. Work that follows a stopped build must not run in the cancelled task, or its tools are stopped as well.
- `conversion.json` records that a conversion is complete and which version of the converter made it. If `tools/` or `config/` has changed since, the next build translates again.
- Its Xcode project is committed, unlike the one of the apps, because players open it before they have XcodeGen. It takes in every file under `Sources` and `Resources` by itself.

### README and releases

- The README's pictures are in `docs/images`. `docs/artwork/render.sh` makes most of them from `artwork.html` with Google Chrome and `cwebp`; the slots and the heartbeat are hand-written SVG, and `builder.webp` is a film of a real run of the Builder. The film leaves out the states in which the Builder shows pictures from the player's copy. `render.sh device|window <picture> <name>` frames a screenshot.
- It is read on phones as well, in GitHub's app with large text. Tables have two columns at most, and drawings with lettering have a second version for narrow screens (`-phone.webp`, chosen by `<picture>` below 600 points). Look at changes at 320, 390, 440 and 830 points, light and dark.
- Both controller drawings repeat `gamepad.mm`. Change them together.
- A release: commit and push, run `tools/release.sh`, then `gh release create vX.Y build/release/RE2Metal-Builder.zip`. The README links to the latest release by that file name. Versions: `MARKETING_VERSION` in the Builder's project and in `app/project.yml`.

## Settled decisions

- The Mac app opens in full screen by default. The choice can be changed in Options and is remembered.
- iPhone and iPad: landscape only. Keyboard and mouse: Mac only. Controllers: native (GameController) on both.
- The selection screen and the pause menu take the game's own controls (stick or arrows, action, cancel); on iPhone their rows and pictures do not react to taps. Options is an ordinary list for touch and mouse that can also be set with a controller.
- The touch stick must not cover the picture. The buttons form a fan around the thumb, and their labels follow `Situation`.
- Modern controls are the default, on Mac and iPhone alike. *Modern controls* in Options switches to the original tank controls and applies at once. The D-pad always keeps the original controls.
- While touch is in use, the game aims by itself in both modes. A controller restores the original behaviour, switching live when it is connected or disconnected. The Mac never forces auto-aim.
- The Builder looks like the quiet room with the typewriter: one picture, night that turns to morning with the progress, Liquid Glass panels on it, and only the main button tinted. Pictures from the game appear in it only after the player's copy was converted.
- The app icon is the typewriter, generated for this project. No icon, and no picture in the source of the apps, may come from the game.

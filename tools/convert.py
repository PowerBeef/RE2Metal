#!/usr/bin/env python3
"""Turns your own GOG copy of Resident Evil 2 into what this project needs to build.

    tools/convert.py [setup_resident_evil_2_*.exe | installed folder]

Without an argument it looks for the GOG installer in the project folder. It
  1. unpacks the installer (or reads an installed copy),
  2. checks that both programs are the supported release,
  3. copies the game data to GameData/,
  4. re-encodes the movies, whose Indeo 5 format Apple systems cannot play,
  5. takes the art for the start screen out of the game data, to GameData/Launcher/,
  6. translates LeonU.exe and ClaireU.exe to C in generated/.

Everything stays on this computer. Those folders contain Capcom's work and are
ignored by Git: do not publish them, or an app built from them.
"""
import argparse, hashlib, json, os, shutil, struct, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import art

ROOT = Path(__file__).resolve().parent.parent
FOLDERS = ["Common", "Pl0", "Pl1", "Zmovie", "Gallery"]
PROGRAMS = {"LeonU.exe": "leon", "ClaireU.exe": "claire"}


def fail(message):
    sys.exit(f"error: {message}")


def step(message):
    print(f"==> {message}", flush=True)


def count(done, total, what):
    """How far a long step is: one line that changes in a terminal, a line each time for a program that reads along."""
    print(f"    {done} of {total} {what}", end="\r" if sys.stdout.isatty() and done < total else "\n", flush=True)


def child(folder, name):
    """Case-insensitive lookup; copies made on other systems vary in case."""
    return next((p for p in folder.iterdir() if p.name.lower() == name.lower()), None) if folder.is_dir() else None


def need(tool, package=None):
    if not shutil.which(tool):
        fail(f"{tool} is not installed. Install it with: brew install {package or tool}")


def use_private_python():
    """Restarts inside .venv, which holds the disassembler library."""
    try:
        import capstone  # noqa: F401
        return
    except ImportError:
        pass
    python = ROOT / ".venv/bin/python3"
    if Path(sys.prefix).resolve() == (ROOT / ".venv").resolve():
        fail("capstone is missing from .venv; delete that folder and run this again")
    step("Setting up a private Python environment in .venv")
    subprocess.run([sys.executable, "-m", "venv", ROOT / ".venv"], check=True)
    subprocess.run([python, "-m", "pip", "install", "--quiet", "--disable-pip-version-check", "-r", ROOT / "tools/requirements.txt"], check=True)
    os.execv(python, [str(python), __file__, *sys.argv[1:]])


def find_source(given):
    if given:
        p = Path(given).expanduser().absolute()  # not resolve(): the .bin lies next to the link
        if not p.exists():
            fail(f"{p} does not exist")
        return p
    found = sorted(ROOT.glob("setup_resident_evil_2*.exe"))
    if not found:
        fail("no installer found. Put GOG's setup_resident_evil_2_*.exe and its .bin file in the project folder, or pass the path of an installed copy")
    return found[-1]


def check_programs(game):
    known = json.loads((ROOT / "config/hooks.json").read_text())
    for name, prefix in PROGRAMS.items():
        exe = child(game, name)
        if not exe:
            fail(f"{name} not found in {game}. This project supports the GOG release of Resident Evil 2")
        entry = known.get(hashlib.sha256(exe.read_bytes()).hexdigest())
        if not isinstance(entry, dict) or entry["game"] != prefix:
            fail(f"{exe.name} is not the supported release (GOG 1.0 hotfix5). Patched or older copies will not work")
        print(f"    {exe.name}: {entry['release']}")


def copy_data(game, out):
    out.mkdir(parents=True, exist_ok=True)
    for name in [*PROGRAMS, *FOLDERS]:
        src, dst = child(game, name), out / name
        if not src:
            fail(f"{name} is missing from {game}")
        if dst.is_dir():
            shutil.rmtree(dst)
        elif dst.exists():
            dst.unlink()
        # -c makes instant copy-on-write clones where the disk supports them.
        subprocess.run(["cp", "-cR", src, dst], check=True)


def movie_length(path):
    r = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path], capture_output=True, text=True)
    return float(r.stdout) if r.returncode == 0 and r.stdout.strip() else 0.0


def convert_movie(src):
    dst = src.with_suffix(".mp4")
    video = ["-c:v", "libx264", "-preset", "slow", "-crf", "14"] if HAS_X264 else ["-c:v", "h264_videotoolbox", "-b:v", "4M"]
    r = subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", src, *video, "-pix_fmt", "yuv420p", "-g", "15",
                        "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart", dst], capture_output=True, text=True)
    if r.returncode:
        return f"{src.name}: {r.stderr.strip()}"
    before, after = movie_length(src), movie_length(dst)
    if abs(before - after) > 0.5:
        return f"{src.name}: converted movie lasts {after:.1f} s instead of {before:.1f} s"
    # The game only checks that the original exists, so an empty file will do.
    src.write_bytes(b"")
    return None


def convert_movies(out):
    movies = sorted(p for d in ("Zmovie", "Pl0/Zmovie", "Pl1/Zmovie") for p in (out / d).iterdir() if p.suffix.lower() == ".bin")
    if not movies:
        fail(f"no movies found in {out}")
    # Each encoder is itself multithreaded, so a few at a time keeps the computer usable.
    with ThreadPoolExecutor(max(2, (os.cpu_count() or 4) // 4)) as pool:
        problems = []
        for i, problem in enumerate(pool.map(convert_movie, movies), 1):
            count(i, len(movies), "movies")
            if problem:
                problems.append(problem)
    if problems:
        fail("some movies could not be converted:\n  " + "\n  ".join(problems))


def prepare_art(out):
    try:
        art.launcher(out, out / "Launcher")
    except (OSError, ValueError, struct.error) as e:
        fail(f"the game's pictures could not be read: {e}")


def recompile(out):
    jobs = [subprocess.Popen([sys.executable, ROOT / "tools/recomp/recomp.py", out / exe, prefix, ROOT / "generated" / prefix],
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) for exe, prefix in PROGRAMS.items()]
    for job, name in zip(jobs, PROGRAMS):
        text = job.communicate()[0]
        if job.returncode:
            fail(f"translating {name} failed:\n{text}")
        print(f"    {name}: " + next((l.strip() for l in text.splitlines() if "instructions," in l), "done"))


def main():
    global HAS_X264
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("source", nargs="?", help="GOG installer (.exe) or the folder of an installed copy")
    ap.add_argument("--out", type=Path, default=ROOT / "GameData", help="where to put the game data")
    only = ap.add_mutually_exclusive_group()
    only.add_argument("--only-code", action="store_true", help="keep the existing game data and only translate the programs again")
    only.add_argument("--only-art", action="store_true", help="keep the existing game data and only make the start screen's pictures again")
    a = ap.parse_args()
    if a.only_art:
        step("Preparing the start screen")
        return prepare_art(a.out)
    use_private_python()
    start = time.time()
    if a.only_code:
        check_programs(a.out)
    else:
        source = find_source(a.source)
        need("ffmpeg")
        HAS_X264 = " libx264 " in subprocess.run(["ffmpeg", "-hide_banner", "-encoders"], capture_output=True, text=True).stdout
        with tempfile.TemporaryDirectory(prefix=".convert-", dir=ROOT) as tmp:
            game = source
            if source.is_file():
                need("innoextract")
                step(f"Unpacking {source.name}")
                r = subprocess.run(["innoextract", "--extract", "--silent", "--gog", "--output-dir", tmp, source], capture_output=True, text=True)
                if r.returncode:
                    fail(f"innoextract failed. Is the .bin file next to the installer?\n{r.stdout}{r.stderr}")
                game = Path(tmp)
                if not child(game, "LeonU.exe"):
                    game = child(game, "app") or game
            step("Checking the programs")
            check_programs(game)
            step(f"Copying the game data to {a.out}")
            copy_data(game, a.out)
        step("Converting the movies")
        convert_movies(a.out)
        step("Preparing the start screen")
        prepare_art(a.out)
    step("Translating the programs to C")
    recompile(a.out)
    print(f"Done in {time.time() - start:.0f} seconds. Next: tools/build.sh mac, or see README.md for the iPhone.")


if __name__ == "__main__":
    main()

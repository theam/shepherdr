"""Draft a Slopcore Mode storyboard from a brief or local filenames. Never run project code."""

import argparse
import hashlib
import json
import os
import re
import stat
import sys
import unicodedata
import uuid


VIDEO = set("mov mp4 m4v webm mkv avi mpg mpeg mxf 3gp".split())
STILL = set("jpg jpeg png heic heif tiff tif webp gif bmp avif exr".split())
SUPPORT = set("wav wave aiff aif mp3 m4a aac caf flac ogg opus blend py sh md txt srt json svg psd".split())
SUPPORTED = VIDEO | STILL | SUPPORT
SCENE = re.compile(r"(?<![a-z0-9])(?:s|scene|shot)[. _-]*(\d+)([a-z]{0,2})(?=v\d|[^a-z0-9]|$)", re.I | re.ASCII)
REVISION = re.compile(r"(?:[. _-]+(?:v|rev|version|take)[. _-]*\d+)+$", re.I)
REFERENCE = re.compile(r"(?:^|[/._ -])(?:refs?|references?|referencias?|referentes?|plates?|placas?|"
                       r"concepts?|conceptos?|arte[._ -]conceptual|thumbnails?|miniaturas?)(?:[/._ -]|$)", re.I)
INSPIRATION = re.compile(r"(?:^|[/._ -])(?:inspirations?|inspo|inspiraci[oó]n|inspiraciones|"
                         r"mood[._ -]?boards?)(?:[/._ -]|$)", re.I)
FRAME = re.compile(r"(?:^|[. _-])(?:frame[. _-]*\d+|(?:img|image|render)?\d{4,})$", re.I)
BOARD = "storyboard.json"
EXISTING = f"{BOARD} already exists. Use Slopcore Mode in this local session."


def scene(number, title):
    return dict(id="scene-" + number, number=number, title=title.strip() or number.upper(), notes="",
                duration=dict(value=4, timescale=1), takes=[])


def is_pointer(fd, name):
    # Match MediaCatalog's bounded probe without following a swapped file.
    source = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    try:
        if not stat.S_ISREG(os.fstat(source).st_mode):
            raise ValueError("A file changed during discovery. Try again.")
        return os.read(source, 1024).startswith(b"version https://git-lfs.github.com/spec/v1")
    finally:
        os.close(source)


def files():
    def safe(name):
        return (not name.startswith(".") and name.isprintable()
                and ":" not in name and "\\" not in name)

    def failed(error):
        raise error

    count = 0
    for folder, dirs, names, fd in os.fwalk(".", onerror=failed, follow_symlinks=False):
        prefix = "" if folder == "." else folder[2:] + "/"
        dirs[:] = [d for d in dirs if safe(d)
                   and d.lower() not in ("frames", "node_modules", "__pycache__", "deriveddata", "venv")
                   and not d.lower().endswith((".app", ".bundle", ".photoslibrary", ".fcpbundle"))
                   and (prefix + d).lower() not in ("storyboard/inbox", "storyboard/frames")]
        count += len(dirs) + len(names)
        if count > 50000:
            raise ValueError("Too many files to draft safely. Use a smaller production folder.")
        for name in names:
            stem, _, ext = name.rpartition(".")
            ext = ext.lower()
            if not safe(name) or ext not in SUPPORTED:
                continue
            if ext in STILL and FRAME.search(stem):
                continue
            info = os.stat(name, dir_fd=fd, follow_symlinks=False)
            if stat.S_ISREG(info.st_mode):
                pointer = ext not in SUPPORT and 0 < info.st_size <= 1024 and is_pointer(fd, name)
                yield prefix + name, ext, pointer


def natural(text):
    return [int(s) if i % 2 else s for i, s in enumerate(re.split(r"([0-9]+)", text.lower()))]


def discover():
    numbered, loose = {}, {}
    for path, ext, pointer in sorted(files(), key=lambda entry: (natural(entry[0]), entry[0])):
        stem = unicodedata.normalize("NFC", path.rsplit(".", 1)[0])
        codes = SCENE.findall(stem)
        reference = ext in SUPPORT or REFERENCE.search(stem) or INSPIRATION.search(os.path.dirname(stem))
        if codes:
            digits, suffix = codes[-1]
            key = "s" + str(int(digits)).zfill(2) + suffix.lower()
            group = numbered.setdefault(key, [])
        elif not reference:
            group = loose.setdefault(REVISION.sub("", stem), [])
        else:
            continue
        group.append((path, "asset" if reference else "video" if ext in VIDEO else "still", pointer))

    scenes = []
    last = 0
    for number in sorted(numbered, key=natural):
        last = int(number[1:].rstrip("abcdefghijklmnopqrstuvwxyz"))
        scenes.append(materialize(number, number.upper(), numbered[number]))
    for name in sorted(loose, key=natural):
        last += 1
        scenes.append(materialize(f"s{last:02d}", os.path.basename(name), loose[name]))
    return scenes


def materialize(number, title, group):
    item = scene(number, title)
    preferred = "video" if any(kind == "video" for _, kind, _ in group) else "still"
    for path, kind, pointer in group:
        identity = hashlib.sha256(path.encode("utf-8")).hexdigest()[:20]
        asset = dict(id=identity, path=path, label=os.path.basename(path))
        if kind == preferred:
            if pointer:
                asset["warning"] = "Only a Git LFS pointer is available. The original is missing."
            item["takes"].append(dict(asset, inPoint=dict(value=0, timescale=1)))
        else:
            item.setdefault("assets", []).append(asset)
    if len(item["takes"]) == 1 and "warning" not in item["takes"][0]:
        item["selectedID"] = item["takes"][0]["id"]
    return item


def publish(data):
    # Link a complete file exclusively. A concurrent writer's board always survives.
    temp = ".storyboard-" + uuid.uuid4().hex
    out = os.open(temp, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    try:
        with os.fdopen(out, "wb") as stream:
            stream.write(data)
        os.link(temp, BOARD)
    except FileExistsError:
        raise ValueError(EXISTING)
    finally:
        os.unlink(temp)


def main():
    parser = argparse.ArgumentParser(prog="shepherdr storyboard", description=__doc__, allow_abbrev=False)
    parser.add_argument("action", choices=("new", "import"))
    parser.add_argument("--title", help="Production title (defaults to the current folder's name)")
    parser.add_argument("--presentation", action="store_true", help="Wait for manual advances between scenes")
    parser.add_argument("--scene", action="append", default=[], help="Repeat in order. Use --scene='-Plano' for a leading hyphen")
    parser.add_argument("--write", action="store_true", help=f"Create {BOARD} once")
    args = parser.parse_args()
    if os.path.lexists(BOARD):
        raise ValueError(EXISTING)
    title = (args.title or "").strip() or os.path.basename(os.getcwd()).strip() or "Untitled"
    if not title.isprintable() or len(title.encode("utf-8")) > 512:
        parser.error("Use a printable title of at most 512 UTF-8 bytes")
    if args.action == "import":
        if args.scene:
            parser.error("--scene is for new storyboards only")
        scenes = discover()
        if not scenes:
            parser.error("No scene codes or visual files found. Use new --scene TITLE.")
    else:
        if any(not s.strip() or not s.isprintable() for s in args.scene):
            parser.error("Scene titles must be nonempty and printable")
        scenes = [scene(f"s{i:02d}", s.strip()) for i, s in enumerate(args.scene, 1)]
    settings = dict(title=title, durationPolicy="longest", lyricPosition="bottom")
    if args.presentation:
        settings["playback"] = "presentation"
    project = dict(schema="shepherdr.storyboard/1", settings=settings, scenes=scenes, lyrics=[], reviews=[])
    # Drafts are repeatable. Allocate a permanent project identity only on publication.
    project["id"] = str(uuid.uuid4() if args.write else uuid.uuid5(uuid.NAMESPACE_URL, json.dumps(project)))
    data = (json.dumps(project, indent=2, ensure_ascii=False) + "\n").encode("utf-8")
    if len(scenes) > 21600 or len(data) > 16 * 1024 * 1024:
        parser.error("Draft exceeds Shepherdr's 24-hour or 16 MiB limit. Narrow the selection.")
    if args.write:
        publish(data)
        print(f"Created {BOARD}")
    else:
        sys.stdout.buffer.write(data)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as error:
        sys.exit(f"shepherdr storyboard: {error}")

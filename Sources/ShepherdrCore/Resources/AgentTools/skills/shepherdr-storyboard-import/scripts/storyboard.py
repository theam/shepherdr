"""Draft a Slopcore Mode storyboard, and work through its reviews. Never run project code."""

import argparse
import datetime
import fcntl
import hashlib
import json
import os
import re
import stat
import struct
import sys
import time
import unicodedata
import uuid
from fractions import Fraction


VIDEO = set("mov mp4 m4v webm mkv avi mpg mpeg mxf 3gp".split())
STILL = set("jpg jpeg png heic heif tiff tif webp gif bmp avif exr".split())
SUPPORT = set("wav wave aiff aif mp3 m4a aac caf flac ogg opus blend py sh md txt srt json svg psd".split())
AUDIO = set("wav wave aiff aif mp3 m4a aac caf flac ogg opus".split())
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


LIMIT = 16 * 1024 * 1024
PROVIDERS = "storyboard/providers.json"
BATCHES = "storyboard/batches"
ROLES = ("concept", "frame", "reference", "source")


def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def load():
    try:
        source = os.open(BOARD, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        raise ValueError(f"There is no {BOARD} here. Run this from the production folder.")
    with os.fdopen(source, "rb") as stream:
        if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
            raise ValueError(f"{BOARD} is not an ordinary file.")
        data = stream.read(LIMIT + 1)
    if len(data) > LIMIT:
        raise ValueError(f"{BOARD} exceeds 16 MiB.")
    board = json.loads(data)
    if not isinstance(board, dict) or board.get("schema") != "shepherdr.storyboard/1":
        raise ValueError(f"{BOARD} is not a shepherdr.storyboard/1 document.")
    return board, data


def replace(name, data, check=None):
    temp = os.path.join(os.path.dirname(name), ".storyboard-" + uuid.uuid4().hex)
    out = os.open(temp, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
    try:
        with os.fdopen(out, "wb") as stream:
            stream.write(data)
        if check:
            check()
        os.replace(temp, name)
    except BaseException:
        os.unlink(temp)
        raise


def update(edit):
    """Change the board under the same folder lock as Shepherdr, so neither loses an edit."""
    folder = os.open(".", os.O_RDONLY | os.O_DIRECTORY)
    try:
        limit = time.monotonic() + 5
        while True:
            try:
                fcntl.flock(folder, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() > limit:
                    raise ValueError("Another writer is saving this storyboard. Try again.")
                time.sleep(0.02)
        board, before = load()
        result = edit(board)
        data = (json.dumps(board, indent=2, ensure_ascii=False) + "\n").encode("utf-8")
        if len(data) > LIMIT:
            raise ValueError("The storyboard would exceed 16 MiB.")

        def unchanged():
            if load()[1] != before:
                raise ValueError(f"{BOARD} changed while saving. Try again.")

        replace(BOARD, data, unchanged)
        return result
    finally:
        os.close(folder)


def media_path(path, kinds=None):
    """A project-relative path to an ordinary file that Shepherdr can open."""
    root = os.path.realpath(".")
    full = path if os.path.isabs(path) else os.path.join(root, path)
    clean = os.path.relpath(os.path.join(os.path.realpath(os.path.dirname(full)), os.path.basename(full)), root)
    if any(part.startswith(".") for part in clean.split("/")) or not clean.isprintable() or ":" in clean or "\\" in clean:
        raise ValueError(f"Use an ordinary file inside this folder: {path}")
    if not stat.S_ISREG(os.stat(clean, follow_symlinks=False).st_mode):
        raise ValueError(f"Not an ordinary file: {path}")
    if kinds and clean.rpartition(".")[2].lower() not in kinds:
        raise ValueError(f"Shepherdr can't play this file type: {path}")
    return clean


def digest(path):
    total = hashlib.sha256()
    with open(path, "rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            total.update(block)
    return total.hexdigest()


def code(shot):
    return shot.get("number") or shot["id"]


def find_scene(board, name):
    scenes = board.get("scenes", [])
    found = [s for s in scenes if s["id"] == name] or [s for s in scenes if code(s).lower() == name.lower()]
    if len(found) != 1:
        raise ValueError(f"No scene with the ID or number {name}.")
    return found[0]


def find_review(board, name):
    for note in board.get("reviews", []):
        if note["id"] == name:
            return note
    raise ValueError(f"No review with the ID {name}.")


def stage(note):
    for key, name in (("resolved", "accepted"), ("done", "done"), ("blocked", "blocked"), ("sent", "sent")):
        if note.get(key) is not None:
            return name
    return "done" if note.get("replies") and not note.get("comments") else "pending"


def seconds(value):
    return None if value is None else round(value["value"] / value["timescale"], 6)


def exact(value):
    return Fraction(value["value"], value["timescale"])


def stored(value):
    if value.denominator > 2147483647 or abs(value) > 86400:
        raise ValueError("Use a time of up to 24 hours, such as 42.5, 1013/24 or 1013f.")
    return dict(value=value.numerator, timescale=value.denominator)


def frame_length(board):
    """How long one frame of the film lasts. The draft plays at 30 unless the storyboard says otherwise."""
    value = (board.get("settings") or {}).get("frameDuration")
    return exact(value) if value else Fraction(1, 30)


def clock(board, text):
    """42.5 or 1013/24 seconds, or 1013f for a frame of the film. Exact, never rounded."""
    text = text.strip()
    try:
        result = int(text[:-1]) * frame_length(board) if text.endswith("f") else Fraction(text)
    except (ValueError, ZeroDivisionError):
        raise ValueError(f"Write {text} as seconds (42.5 or 1013/24) or as a frame of the film (1013f).")
    if not 0 <= result <= 86400:
        raise ValueError(f"{text} is outside the 24 hours of a film.")
    return result


def span(board, text):
    first, mark, last = text.partition("-")
    if not mark:
        raise ValueError(f"Write {text} as START-END. The end is exclusive.")
    start, end = clock(board, first), clock(board, last)
    if start >= end:
        raise ValueError(f"{text} ends before it starts.")
    return start, end


def compact(items):
    return {key: value for key, value in items.items() if value not in (None, [], "", {})}


def brief(shot):
    """What someone needs to know about a scene to change it."""
    assets = {role: [] for role in ROLES}
    for ref in shot.get("assets") or []:
        ext = ref["path"].rpartition(".")[2].lower()
        role = ref.get("role") if ref.get("role") in ROLES else "reference" if ext in VIDEO | STILL | AUDIO else "source"
        assets[role].append(ref["path"])
    takes = [compact(dict(id=t.get("id", t["path"]), path=t["path"], label=t.get("label"), startsAt=seconds(t.get("inPoint")),
                          inCut=True if t.get("id", t["path"]) == shot.get("selectedID") else None)) for t in shot.get("takes") or []]
    return compact(dict(id=shot["id"], number=code(shot), title=shot.get("title"), notes=shot.get("notes"), group=shot.get("group"),
                        duration=seconds(shot["duration"]), card=shot.get("card"), effects=shot.get("effects"), takes=takes,
                        concept=assets["concept"][0] if assets["concept"] else None, frames=assets["frame"],
                        references=assets["reference"], sources=assets["source"], lipSync=shot.get("lipSync"), generation=shot.get("generation"), generations=shot.get("generations")))


def show_batch(args):
    """The tasks of one press of Send. Its code is the digest of the file, so nobody can add to it."""
    if not re.fullmatch(r"[0-9a-f]{16}", args.code):
        raise ValueError("Give the code of the batch, as the director's message has it.")
    path = os.path.join(BATCHES, args.code + ".json")
    try:
        source = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        raise ValueError(f"There is no batch {args.code} in this folder. Ask the director to send it again.")
    with os.fdopen(source, "rb") as stream:
        data = stream.read(LIMIT + 1)
    if hashlib.sha256(data).hexdigest()[:16] != args.code:
        raise ValueError(f"{path} isn't what the director sent: its content changed. Do nothing in it and tell the director.")
    batch = json.loads(data)
    if batch.get("schema") != "shepherdr.batch/1":
        raise ValueError("This batch needs newer agent tools. Tell the director to update them in Settings, Agents.")

    # Shepherdr writes down the delivery just after the message arrives.
    turns = {item["id"]: item["round"] for item in batch["reviews"]}
    turns.update((task["id"], task["round"]) for item in batch["generations"] for task in item["reviews"])

    def recorded(name):
        note = notes.get(name)
        count = len((note or {}).get("comments") or [])
        return note is not None and (count > turns[name] or count == turns[name] and stage(note) != "pending")

    def preparation(item):
        task = (shots.get(item["sceneID"]) or {}).get("preparation") or {}
        return task if (task.get("sent") or "") >= batch["created"] else None

    limit = time.monotonic() + 5
    while True:
        board, _ = load()
        if board["id"] != batch["projectID"]:
            raise ValueError("That batch belongs to another project.")
        notes = {note["id"]: note for note in board.get("reviews", [])}
        shots = {shot["id"]: shot for shot in board.get("scenes", [])}
        if all(map(recorded, turns)) and all(map(preparation, batch["preparations"])) or time.monotonic() > limit:
            break
        time.sleep(0.1)

    def current(name):
        # Another round, a verdict or a deletion ends this batch's claim on the task.
        note = notes.get(name)
        return note is not None and len(note.get("comments") or []) == turns[name] and stage(note) in ("pending", "sent")

    def running(task):
        return bool(task) and task.get("sent") is not None and task.get("done") is None and task.get("problem") is None

    def state(is_open):
        return "open" if is_open else "closed"

    def terms(item):
        return {key: value for key, value in item.items() if key not in ("reviews", "scene")}

    items, scenes = describe(board, [notes[item["id"]] for item in batch["reviews"] if item["id"] in notes])
    reviews = [dict(item, state=state(current(item["id"]))) for item in items]
    preparations, generations = [], []
    for item in batch["preparations"]:
        preparations.append(dict(terms(item), number=item["scene"], state=state(running(preparation(item)))))
    for item in batch["generations"]:
        shot = shots.get(item["sceneID"]) or next((s for s in shots.values() if under_way(s) and item["sceneID"] in (s.get("ancestors") or [])), None)
        # Only a run that is certainly unfinished is open: repeating one costs money.
        answers = [task["id"] for task in item["reviews"]]
        ready = shot is not None and running(shot.get("generation")) and any(current(name) and stage(notes[name]) == "sent" for name in answers)
        generations.append(dict(terms(item), number=item["scene"], answers=answers, state=state(ready)))
    for item in batch["preparations"] + batch["generations"]:
        # A scene divided meanwhile is all of its parts.
        for shot in shots.values():
            if item["sceneID"] == shot["id"] or item["sceneID"] in (shot.get("ancestors") or []):
                scenes.setdefault(shot["id"], brief(shot))
    tasks = reviews + preparations + generations
    print(json.dumps(dict(batch=args.code, project=board["id"], instructions=batch["instructions"], open=sum(t["state"] == "open" for t in tasks),
                          reviews=reviews, preparations=preparations, generations=generations, scenes=list(scenes.values())),
                     indent=2, ensure_ascii=False))


def show_reviews(args):
    board, _ = load()
    if args.ids:
        notes = [find_review(board, name) for name in args.ids]
    else:
        wanted = ("sent", "blocked", "done") if args.all else ("sent",)
        notes = [note for note in board.get("reviews", []) if stage(note) in wanted]
        # Drafts stay out of sight, so nobody works on them early.
        drafts = sum(stage(note) == "pending" for note in board.get("reviews", []))
        if drafts:
            print(f"{drafts} not sent yet and left out. Leave them until the director sends them.", file=sys.stderr)
    items, scenes = describe(board, notes)
    print(json.dumps(dict(project=board["id"], reviews=items, scenes=list(scenes.values())), indent=2, ensure_ascii=False))


def describe(board, notes):
    scenes, items = {}, []
    for note in notes:
        target = note.get("shotID")
        now_in = [s for s in board.get("scenes", []) if target and (s["id"] == target or target in (s.get("ancestors") or []))]
        for shot in now_in:
            scenes.setdefault(shot["id"], brief(shot))
        source = note.get("source") or {}
        frame = note.get("frameSHA256")
        items.append(compact(dict(
            id=note["id"], stage=stage(note), request=note["text"], generation=note.get("generation"),
            comments=[c["text"] for c in note.get("comments") or []],
            replies=[compact(dict(message=r["message"], path=r.get("path"))) for r in note.get("replies") or []],
            scenes=[s["id"] for s in now_in], about="the whole scene" if note.get("wholeScene") else None,
            sceneTime=seconds(note.get("sceneTime")), cutTime=seconds(note.get("cutTime")),
            source=source.get("path"), sourceTime=seconds(note["time"]) if source else None,
            sourceEnd=seconds(note.get("end")), region=note.get("region"), overlay=note.get("overlay"),
            frame=f"storyboard/frames/{frame}.png" if frame else None)))
    return items, scenes


def generation_tasks(board, shot):
    """The reviews this scene's run answers. One sent by an older Shepherdr has none."""
    owners = [shot["id"]] + (shot.get("ancestors") or [])
    return [note for note in board.get("reviews", []) if note.get("generation") and stage(note) == "sent" and note.get("shotID") in owners]


def under_way(shot):
    run = shot.get("generation") or {}
    return run.get("sent") is not None and run.get("done") is None and run.get("problem") is None


def hand_back(board, note, outcome, text, path=None, sha=None):
    reply = compact(dict(projectID=board["id"], reviewID=note["id"], message=text, path=path, sha256=sha))
    replies = note.setdefault("replies", [])
    if reply not in replies:
        replies.append(reply)
    note.setdefault("sent", now())
    note.pop("done", None)
    note.pop("blocked", None)
    note[outcome] = now()


def answer(args):
    text = (sys.stdin.read() if args.message == "-" else args.message).strip()
    if not text or len(text.encode("utf-8")) > 16384:
        raise ValueError("Write a message of at most 16 KiB.")
    path = media_path(args.file, VIDEO | STILL | AUDIO) if getattr(args, "file", None) else None
    sha = digest(path) if path else None

    def edit(board):
        for name in args.ids:
            note = find_review(board, name)
            if note.get("resolved") is not None:
                raise ValueError(f"The director already accepted {name}.")
            if stage(note) == "pending" and not args.requested:
                raise ValueError(f"The director hasn't sent {name} yet, so leave it. Repeat with --requested only if a batch "
                                 "lists that ID or the director asked you for it in this conversation.")
            running = next((s for s in board.get("scenes", []) if under_way(s) and note in generation_tasks(board, s)), None)
            if running:
                raise ValueError(f"{name} is an approved run. Report it with: storyboard generated {code(running)} FILE, or --failed WHY.")
            hand_back(board, note, args.action, text, path, sha)

    update(edit)
    print(f"{len(args.ids)} {args.action}. The director validates the result in Shepherdr.")


def keep_version(shot):
    """The same record Shepherdr keeps before a cut edit."""
    take = next((t for t in shot.get("takes") or [] if t.get("id", t["path"]) == shot.get("selectedID")), None)
    old = dict(id=str(uuid.uuid4()).upper(), created=now(), shotID=shot["id"], number=code(shot), title=shot.get("title") or code(shot), duration=shot["duration"])
    old.update({key: shot[key] for key in ("effects", "clipAudio", "advance", "card") if shot.get(key) is not None})
    if take:
        old["take"] = take
    shot["versions"] = [old] + (shot.get("versions") or [])


def put_take(shot, path, label, start, select=True):
    takes = shot.setdefault("takes", [])
    take = dict(id=str(uuid.uuid4()).upper(), path=path, label=label or "",
                inPoint=dict(value=round(start * 1000), timescale=1000))
    if select:
        keep_version(shot)
        shot["selectedID"] = take["id"]
    takes.append(take)
    return take


def finish_run(shot):
    """Keep the clip of a finished run made before clips had their own record, so another run
    doesn't erase how it was made."""
    run = shot.get("generation") or {}
    clips = shot.get("generations") or []
    if run.get("sent") is None or run.get("done") is None or any(clip["generation"].get("sent") == run["sent"] for clip in clips):
        return
    known = {clip["path"] for clip in clips}
    takes = [take for take in shot.get("takes") or [] if take["path"] not in known]
    named = [take for take in takes if take.get("label") and take["label"] in (run.get("model"), run["provider"])]
    chosen = [take for take in takes if take.get("id", take["path"]) == shot.get("selectedID")]
    take = (named[-1:] or chosen or [None])[0]
    if take:
        made = dict(id=str(uuid.uuid4()).upper(), path=take["path"], generation=run)
        if shot.get("lipSync") is not None:
            made["lipSync"] = shot["lipSync"]
        shot["generations"] = [made] + clips


def sharing(board, shot):
    """The scenes that wait for the same clip: one run, one charge, even after dividing the scene."""
    process = (shot.get("generation") or {}).get("process")
    return [other for other in board.get("scenes", []) if other is shot or process and under_way(other) and other["generation"].get("process") == process]


def find_run(board, name):
    try:
        shot = find_scene(board, name)
    except ValueError:
        # The scene was divided, or the agent names the process.
        low = name.lower()
        parts = [s for s in board.get("scenes", []) if under_way(s) and (
            s["generation"].get("process") == name or name in (s.get("ancestors") or []) or (s.get("splitBase") or "").lower() == low)]
        if not parts or len({s["generation"].get("process") for s in parts}) != 1:
            raise
        shot = parts[0]
    return shot


def add_take(args):
    path = media_path(args.path, VIDEO | STILL | AUDIO)
    if not 0 <= args.start <= 86400:
        raise ValueError("--start is in seconds, from 0.")

    def edit(board):
        shot = find_scene(board, args.scene)
        put_take(shot, path, args.label, args.start, not args.keep_current)
        return code(shot)

    print("Added to " + update(edit))


def add_asset(args):
    path = media_path(args.path, STILL if args.role in ("concept", "frame") else None)

    def edit(board):
        shot = find_scene(board, args.scene)
        assets = shot.setdefault("assets", [])
        item = next((a for a in assets if a["path"] == path), None)
        if item is None:
            item = dict(id=str(uuid.uuid4()).upper(), path=path, label=args.label or "")
            assets.append(item)
        if args.role == "concept":
            for other in assets:
                if other.get("role") == "concept":
                    other["role"] = "reference"
        item["role"] = args.role
        return code(shot)

    print(f"{args.role.capitalize()} of " + update(edit))


def generated(args):
    if (args.path is None) == (args.failed is None):
        raise ValueError("Give the new file, or --failed with the reason.")
    path = media_path(args.path, VIDEO | STILL | AUDIO) if args.path else None
    text = (args.message or "").strip() or f"The clip is in the cut: {path}"
    if args.failed is not None:
        text = args.failed.strip() or "Failed"
    if len(text.encode("utf-8")) > 16384:
        raise ValueError("Write a message of at most 16 KiB.")

    def edit(board):
        shot = find_run(board, args.scene)
        if not under_way(shot):
            raise ValueError(f"No approved run is waiting for {code(shot)}.")
        scenes, when, clip = sharing(board, shot), now(), str(uuid.uuid4()).upper()
        for part in scenes:
            run = part["generation"]
            if not path:
                run["problem"] = text
                continue
            take = put_take(part, path, args.label or run.get("model") or run["provider"], 0)
            if run.get("offset") and path.rpartition(".")[2].lower() not in STILL:
                take["inPoint"] = run["offset"]
            run["done"] = when
            made = dict(id=clip, path=path, generation=dict(run))
            if part.get("lipSync") is not None:
                made["lipSync"] = part["lipSync"]
            if args.lip_sync:
                made["lipSyncApplied"] = args.lip_sync == "applied"
            part["generations"] = [made] + (part.get("generations") or [])
        tasks = []
        for part in scenes:
            tasks += [task for task in generation_tasks(board, part) if task not in tasks]
        for task in tasks:
            hand_back(board, task, "done" if path else "blocked", text)
        return " and ".join(code(part) for part in scenes), len(scenes) > 1

    names, several = update(edit)
    print(names + ((" have" if several else " has") + " a new take in the cut. The director accepts or returns it in Shepherdr." if path
                   else " marked as failed. Don't retry without a new approval."))


def plain(value):
    """Option values are text in the storyboard: on, off, 24, 1080p."""
    if isinstance(value, bool):
        return "on" if value else "off"
    if not isinstance(value, (str, int, float)):
        raise ValueError("Option values are short texts, such as 1080p.")
    text = str(value).strip()
    if not text or not text.isprintable() or len(text.encode("utf-8")) > 256:
        raise ValueError("Option values are short texts, such as 1080p.")
    return text


def set_method(args):
    chosen = {}
    for item in args.option:
        key, mark, value = item.partition("=")
        if not mark or not key.strip():
            raise ValueError("Write each option as --option ID=VALUE. An empty value removes it.")
        chosen[plain(key)] = plain(value) if value.strip() else None

    inputs = {}
    for name, kinds in (("base", VIDEO | STILL), ("voice", AUDIO | VIDEO)):
        file, start = getattr(args, name), getattr(args, name + "_start")
        if file is None:
            if start is not None:
                raise ValueError(f"Give --{name} together with --{name}-start.")
        elif not file:
            inputs[name] = None
        else:
            file = media_path(file, kinds)
            inputs[name] = (dict(path=file, sha256=digest(file)), start or "0")

    reason = (args.message or "").strip()
    if bool(args.review) != bool(reason):
        raise ValueError("Give --review and --message together: the review this run answers, and why it needs one.")
    if len(reason.encode("utf-8")) > 16384:
        raise ValueError("Write a message of at most 16 KiB.")

    def edit(board):
        shot = find_scene(board, args.scene)
        run = shot.get("generation") or {}
        if under_way(shot):
            raise ValueError(f"A run for {code(shot)} is already under way.")
        if run.get("sent") is not None:
            # That one is over and its clip stays in generations. This is another proposal.
            finish_run(shot)
            run = {key: value for key, value in run.items() if key not in ("sent", "done", "problem", "process", "offset")}
        fields = {key: getattr(args, key) for key in ("provider", "model", "prompt", "estimate") if getattr(args, key) is not None}
        if fields.get("provider") not in (None, run.get("provider")):
            run = {key: run[key] for key in ("prompt", "base", "voice") if key in run}
        elif fields.get("model") not in (None, run.get("model")):
            run.pop("estimate", None)
            run.pop("options", None)
        before = (dict(run.get("options") or {}), bool(shot.get("lipSync")))
        options = {key: value for key, value in dict(before[0], **chosen).items() if value is not None}
        if args.lip_sync:
            shot["lipSync"] = args.lip_sync == "on"
        if before != (options, bool(shot.get("lipSync"))):
            # That price was for other choices.
            run.pop("estimate", None)
        run.pop("options", None)
        if options:
            run["options"] = options
        run.update(fields)
        for name, given in inputs.items():
            run.pop(name, None)
            if given:
                run[name] = dict(given[0], inPoint=stored(clock(board, given[1])))
        if not run and args.lip_sync:
            return code(shot)
        if not run.get("provider"):
            raise ValueError("Give --provider first, --provider Blender for a local render, or --provider Agent for an edit you make.")
        shot["generation"] = run
        for name in args.review:
            note = find_review(board, name)
            if note.get("shotID") not in [shot["id"]] + (shot.get("ancestors") or []):
                raise ValueError(f"{name} isn't about {code(shot)}.")
            if stage(note) not in ("sent", "blocked", "done"):
                raise ValueError(f"The director isn't waiting for an answer to {name}.")
            note["generation"] = True
            hand_back(board, note, "blocked", reason)
        return code(shot)

    print("Proposed for " + update(edit) + ". Only the director can approve the run, in Shepherdr.")


def split_scene(args):
    """The same record as Split in Shepherdr, and each part can also leave out some of the scene."""
    def edit(board):
        shot = find_scene(board, args.scene)
        length = exact(shot["duration"])
        parts = [span(board, text) for text in args.ranges]
        if len(parts) < 2 or any(a[1] > b[0] for a, b in zip(parts, parts[1:])) or parts[-1][1] > length:
            raise ValueError(f"Give two or more ranges in order, inside the {float(length):g} seconds of {code(shot)}.")
        scenes = board["scenes"]
        place = scenes.index(shot)
        if not shot.get("number") and re.fullmatch(r"[0-9a-fA-F-]{36}", shot["id"]):
            raise ValueError("Give this scene a number first, such as s02.")
        base = shot.get("splitBase") or code(shot).lower()
        lineage = (shot.get("ancestors") or []) + [shot["id"]]
        keep_version(shot)
        run = shot.get("generation")
        if under_way(shot):
            # Still one run and one charge: every part waits for the same clip.
            run.setdefault("process", str(uuid.uuid4()).upper())
        made = []
        for start, end in parts:
            part = json.loads(json.dumps(shot))
            part.update(id=str(uuid.uuid4()).upper(), ancestors=lineage, splitBase=base, duration=stored(end - start))
            part.pop("preparation", None)
            effects = [e for e in part.get("effects") or [] if not (e == "fadeIn" and start > 0) and not (e == "fadeOut" and end < length)]
            if part.get("effects") is not None:
                part["effects"] = effects
            if end < length:
                part["advance"] = "auto"
            for take in part.get("takes") or []:
                if take["path"].rpartition(".")[2].lower() not in STILL:
                    take["inPoint"] = stored((exact(take["inPoint"]) if take.get("inPoint") else 0) + start)
            if under_way(part):
                old = part["generation"].get("offset")
                part["generation"]["offset"] = stored((exact(old) if old else 0) + start)
            elif made and run and run.get("sent") is None:
                # Approving a copy of the same proposal would pay for it twice.
                part.pop("generation", None)
            made.append(part)
        scenes[place:place + 1] = made
        # Siblings take new letters in order. Other scenes keep their numbers.
        family = [s for s in scenes if (s.get("ancestors") or [None])[0] == lineage[0]]
        taken = {code(s).lower() for s in scenes if s not in family}
        n = 0
        for part in family:
            while True:
                n, rest, name = n + 1, n + 1, ""
                while rest:
                    rest, letter = divmod(rest - 1, 26)
                    name = chr(97 + letter) + name
                if (base + name).lower() not in taken:
                    break
            part["number"] = base + name
        return code(shot), ", ".join(code(part) for part in made)

    print("%s is now %s." % update(edit))


RATES = {"23.976": (1001, 24000), "24": (1, 24), "25": (1, 25), "29.97": (1001, 30000), "30": (1, 30), "50": (1, 50), "60": (1, 60)}


def set_rate(args):
    def edit(board):
        value, scale = RATES[args.rate]
        board.setdefault("settings", {})["frameDuration"] = dict(value=value, timescale=scale)

    update(edit)
    print(f"The film plays and exports at {args.rate} frames per second.")


def atoms(data, start=0, end=None):
    end = len(data) if end is None else end
    while end - start >= 8:
        size, kind = struct.unpack_from(">I4s", data, start)
        head = 8
        if size == 1 and end - start >= 16:
            size, head = struct.unpack_from(">Q", data, start + 8)[0], 16
        size = size or end - start
        if size < head or size > end - start:
            raise ValueError("damaged")
        yield kind, start + head, start + size
        start += size


def inside(data, area, *names):
    for name in names:
        area = next(((a, b) for kind, a, b in atoms(data, *area) if kind == name), None)
        if area is None:
            raise ValueError("incomplete")
    return area


def inspect_movie(path):
    """What a QuickTime movie says about itself. Reads its header only and runs nothing."""
    with open(path, "rb") as stream:
        size = os.fstat(stream.fileno()).st_size
        place, data = 0, None
        while data is None and size - place >= 8:
            stream.seek(place)
            head = stream.read(16)
            length, kind = struct.unpack_from(">I4s", head)
            if length == 1 and len(head) == 16:
                length = struct.unpack_from(">Q", head, 8)[0]
            length = length or size - place
            if length < 8 or place + length > size:
                raise ValueError("damaged")
            if kind == b"moov":
                if length > 64 * 1024 * 1024:
                    raise ValueError("too large")
                stream.seek(place)
                data = stream.read(length)
            place += length
    if data is None:
        raise ValueError("incomplete")
    pictures, sounds = [], 0
    for kind, start, end in list(atoms(data, *inside(data, (0, len(data)), b"moov"))):
        if kind != b"trak":
            continue
        media = inside(data, (start, end), b"mdia")
        handler = inside(data, media, b"hdlr")[0]
        track = data[handler + 8:handler + 12]
        sounds += track == b"soun"
        if track != b"vide":
            continue
        header = inside(data, media, b"mdhd")[0]
        scale, length = struct.unpack_from(">IQ", data, header + 20) if data[header] == 1 else struct.unpack_from(">II", data, header + 12)
        table = inside(data, media, b"minf", b"stbl")
        entry = inside(data, table, b"stsd")[0] + 8
        times = inside(data, table, b"stts")[0]
        count = struct.unpack_from(">I", data, times + 4)[0]
        runs = [struct.unpack_from(">II", data, times + 8 + 8 * i) for i in range(count)]
        width, height = struct.unpack_from(">HH", data, entry + 32)
        pictures.append(dict(codec=data[entry + 4:entry + 8].decode("latin-1"), width=width, height=height,
                             depth=struct.unpack_from(">H", data, entry + 82)[0], length=Fraction(length, scale),
                             frames=sum(n for n, _ in runs), even=len({d for _, d in runs[:-1]} | {d for n, d in runs[-1:] if n > 1}) <= 1,
                             frame=Fraction(runs[0][1], scale) if runs else None))
    return pictures, sounds


def check_movie(path):
    """A graphic is a local ProRes 4444 movie with transparency and no sound."""
    try:
        pictures, sounds = inspect_movie(path)
    except (ValueError, struct.error, ZeroDivisionError):
        raise ValueError(f"{path} isn't a complete QuickTime movie.")
    if len(pictures) != 1 or pictures[0]["codec"] not in ("ap4h", "ap4x"):
        raise ValueError(f"{path} isn't one ProRes 4444 track. Render it as ProRes 4444 with straight alpha.")
    movie = pictures[0]
    if movie["depth"] != 32:
        raise ValueError(f"{path} has no transparency. Render ProRes 4444 with alpha, such as pixel format yuva444p10le.")
    if sounds:
        raise ValueError(f"{path} has sound. Render the graphic without audio.")
    if movie["length"] <= 0 or not movie["frames"]:
        raise ValueError(f"{path} has no frames.")
    return movie


def about_movie(board, movie):
    frame, notes = frame_length(board), []
    if not movie["even"] or movie["frame"] != frame:
        notes.append(f"Its frames don't match the {float(1 / frame):.5g} of the film, so some repeat or drop.")
    if movie["width"] * 9 != movie["height"] * 16:
        notes.append("It isn't 16:9. It keeps its proportions, centered.")
    return compact(dict(codec=movie["codec"], width=movie["width"], height=movie["height"], frames=movie["frames"],
                        framesPerSecond=round(float(1 / movie["frame"]), 3) if movie["frame"] else None,
                        seconds=round(float(movie["length"]), 6), notes=notes))


def check_graphic(args):
    board, _ = load()
    path = media_path(args.path, {"mov"})
    print(json.dumps(dict(path=path, sha256=digest(path), **about_movie(board, check_movie(path))), indent=2, ensure_ascii=False))


def origin(board, anchor):
    if anchor["kind"] == "lyric":
        return next((exact(line["start"]) for line in board.get("lyrics") or [] if line["id"] == anchor["id"]), None)
    start, part = Fraction(0), None
    for shot in board.get("scenes", []):
        if shot["id"] == anchor["id"]:
            return start
        if part is None and anchor["id"] in (shot.get("ancestors") or []):
            part = start
        start += exact(shot["duration"])
    return part


def placed(board, item):
    anchor = item.get("anchor")
    start = origin(board, anchor) if anchor else None
    return exact(item["start"]) if start is None else start + exact(anchor["offset"])


def show_graphics(args):
    board, _ = load()
    frame, settings = frame_length(board), board.get("settings") or {}
    film = sum((exact(s["duration"]) for s in board.get("scenes", [])), Fraction(0))
    items = []
    for item in sorted(board.get("graphics") or [], key=lambda g: g.get("layer") or 0):
        start, notes, movie = placed(board, item), [], None
        end = start + exact(item["duration"])
        try:
            path = media_path(item["path"], VIDEO)
            if item.get("sha256") and digest(path) != item["sha256"]:
                raise ValueError(f"{path} changed after it was registered.")
            movie = check_movie(path)
        except FileNotFoundError:
            notes.append("Its file is missing, so the film leaves it out.")
        except (OSError, ValueError) as error:
            notes.append(str(error))
        if movie:
            notes += about_movie(board, movie).get("notes", [])
            if exact(item["inPoint"]) + exact(item["duration"]) > movie["length"] if item.get("inPoint") else exact(item["duration"]) > movie["length"]:
                notes.append("Its movie ends earlier.")
        anchor = item.get("anchor")
        if anchor and origin(board, anchor) is None:
            notes.append(f"The {'line' if anchor['kind'] == 'lyric' else 'scene'} it followed is gone. It stays where it was.")
        if end > film:
            notes.append("It goes on after the last scene.")
        items.append(compact(dict(
            id=item["id"], label=item.get("label"), path=item["path"], startFrame=round(float(start / frame), 3), endFrame=round(float(end / frame), 3),
            start=round(float(start), 6), end=round(float(end), 6), inPoint=seconds(item.get("inPoint")), layer=item.get("layer") or None,
            opacity=item.get("opacity"), hidden=item.get("hidden") or None, anchor=f"{anchor['kind']}:{anchor['id']}" if anchor else None,
            keyframes=len(item.get("keyframes") or []) or None, versions=[v["path"] for v in item.get("versions") or []], notes=notes)))
    print(json.dumps(dict(framesPerSecond=round(float(1 / frame), 3), showsGraphics=settings.get("showsGraphics") is not False,
                          showsLyrics=settings.get("showsLyrics") is not False, graphics=items), indent=2, ensure_ascii=False))


def read_keyframes(board, text):
    items = json.loads(sys.stdin.read(1024 * 1024) if text == "-" else text)
    limits = dict(opacity=(0, 1), x=(-2, 2), y=(-2, 2), scale=(0, 10))
    result = []
    if not isinstance(items, list) or len(items) > 1000:
        raise ValueError('Give keyframes as [{"at":"0","opacity":0},{"at":"6f","opacity":1}].')
    for item in items:
        if not isinstance(item, dict) or "at" not in item or set(item) - set(limits) - {"at"}:
            raise ValueError("A keyframe has at, and any of opacity, x, y and scale.")
        mark = dict(at=stored(clock(board, str(item["at"]))))
        for key, (low, high) in limits.items():
            if key in item:
                if isinstance(item[key], bool) or not isinstance(item[key], (int, float)) or not low <= item[key] <= high:
                    raise ValueError(f"{key} goes from {low} to {high}.")
                mark[key] = item[key]
        result.append(mark)
    return result


def set_graphic(args):
    path = media_path(args.path, {"mov"}) if args.path else None
    movie, sha = (check_movie(path), digest(path)) if path else (None, None)
    if not args.id.isprintable() or not args.id.strip() or len(args.id.encode("utf-8")) > 256:
        raise ValueError("Give the graphic a short ID. Use the same one to replace its movie.")
    if args.opacity is not None and not 0 <= args.opacity <= 1:
        raise ValueError("--opacity goes from 0 to 1.")
    if args.layer is not None and not -1000 <= args.layer <= 1000:
        raise ValueError("--layer goes from -1000 to 1000.")
    if args.end and args.duration:
        raise ValueError("Give --end or --duration, not both.")

    def edit(board):
        items = board.setdefault("graphics", [])
        item = next((g for g in items if g["id"] == args.id), None)
        if args.remove:
            if item is None:
                raise ValueError(f"No graphic with the ID {args.id}.")
            items.remove(item)
            if not items:
                board.pop("graphics")
            return "Removed " + args.id + ". Its files are still there."
        fresh = item is None
        if fresh:
            if not path:
                raise ValueError(f"No graphic with the ID {args.id}. Give its movie to register it.")
            item = dict(id=args.id, label="", path=path, inPoint=stored(Fraction(0)), layer=0, opacity=1)
            items.append(item)
        elif path and (path != item["path"] or sha != item.get("sha256")):
            if path == item["path"] and item.get("sha256"):
                raise ValueError(f"{path} replaced the version in use. Render each version to a new file, so the director can go back.")
            old = compact(dict(id=str(uuid.uuid4()).upper(), path=item["path"], sha256=item.get("sha256"), inPoint=item.get("inPoint"), created=now()))
            if path != item["path"]:
                item["versions"] = [old] + (item.get("versions") or [])
        if path:
            item.update(path=path, sha256=sha)

        start = Fraction(0) if fresh else placed(board, item)
        if args.anchor == "none":
            item.pop("anchor", None)
        elif args.anchor:
            kind, _, target = args.anchor.partition(":")
            if kind not in ("lyric", "scene") or not target:
                raise ValueError("Write the anchor as lyric:ID, scene:ID or none.")
            if kind == "scene":
                target = find_scene(board, target)["id"]
            item["anchor"] = dict(kind=kind, id=target, offset=stored(Fraction(0)))
            first = origin(board, item["anchor"])
            if first is None:
                raise ValueError(f"No lyric with the ID {target}.")
            if fresh:
                start = first
        if args.start:
            start = clock(board, args.start)
        if args.start_in_file:
            item["inPoint"] = stored(clock(board, args.start_in_file))
        skipped = exact(item["inPoint"]) if item.get("inPoint") else Fraction(0)
        if args.end:
            item["duration"] = stored(clock(board, args.end) - start)
        elif args.duration:
            item["duration"] = stored(clock(board, args.duration))
        elif fresh:
            item["duration"] = stored(movie["length"] - skipped)
        if exact(item["duration"]) <= 0:
            raise ValueError("It ends before it starts. The end is exclusive.")
        used = movie or (check_movie(media_path(item["path"], {"mov"})) if args.end or args.duration or args.start_in_file else None)
        if used and skipped + exact(item["duration"]) > used["length"]:
            raise ValueError(f"{item['path']} lasts {float(used['length']):g} seconds and this needs {float(skipped + exact(item['duration'])):g}.")
        if item.get("anchor"):
            first = origin(board, item["anchor"])
            if first is not None:
                item["anchor"]["offset"] = stored(start - first)
        item["start"] = stored(max(start, Fraction(0)))
        for key in ("label", "layer", "opacity"):
            if getattr(args, key) is not None:
                item[key] = getattr(args, key)
        if args.hide or args.show:
            item["hidden"] = args.hide
        if args.keyframes is not None:
            marks = read_keyframes(board, args.keyframes)
            item.pop("keyframes", None)
            if marks:
                item["keyframes"] = marks
        frame = frame_length(board)
        return (f"{args.id} goes from frame {float(start / frame):g} up to {float((start + exact(item['duration'])) / frame):g}, exclusive. "
                "It changes no take, approval or run, and spends nothing.")

    print(update(edit))


def set_words(args):
    def edit(board):
        line = next((item for item in board.get("lyrics") or [] if item["id"] == args.line), None)
        if line is None:
            raise ValueError(f"No lyric with the ID {args.line}.")
        start, length = exact(line["start"]), exact(line["duration"])
        words = []
        for item in args.words:
            text, _, times = item.rpartition("=")
            if not text.strip():
                raise ValueError("Write each word as WORD=START-END, on the clock of the film.")
            first, last = span(board, times)
            if first < start or last > start + length:
                raise ValueError(f"{text} lights up outside its line.")
            words.append(dict(text=text.strip(), start=stored(first - start), duration=stored(last - first)))

        def plain(word):
            return re.sub(r"^\W+|\W+$", "", word).lower()

        tokens, place = [plain(word) for word in line["text"].split()], 0
        for word in words:
            if plain(word["text"]) not in tokens[place:]:
                raise ValueError(f"{word['text']} isn't in the line, or comes earlier. Give the words in order: {line['text']}")
            place = tokens.index(plain(word["text"]), place) + 1
        if words or args.clear:
            line.pop("words", None)
            if words:
                line["words"] = words
        if args.position:
            line.pop("position", None)
            if args.position != "default":
                line["position"] = args.position
        return line["text"]

    if not args.words and not args.clear and not args.position:
        raise ValueError("Give words, --clear or --position.")
    print("Saved: " + update(edit))


def prepared(args):
    if (args.message is None) == (args.failed is None):
        raise ValueError("Say what is ready with --message, or why not with --failed.")
    text = (args.message if args.failed is None else args.failed).strip()
    if not text or len(text.encode("utf-8")) > 16384:
        raise ValueError("Write a message of at most 16 KiB.")

    def edit(board):
        shot = find_scene(board, args.scene)
        task = shot.get("preparation")
        if not task or task.get("sent") is None or task.get("done") is not None or task.get("problem") is not None:
            raise ValueError(f"The director isn't waiting for a preparation of {code(shot)}.")
        if args.failed is None:
            if not (shot.get("generation") or {}).get("prompt"):
                raise ValueError(f"Save the provider and prompt of {code(shot)} with method first.")
            task.update(done=now(), message=text)
        else:
            task["problem"] = text
        return code(shot)

    print(update(edit) + (" is ready for the director to check and approve." if args.failed is None else " reported as not ready."))


def clean_model(model):
    result = compact({key: str(model[key]) for key in ("id", "name", "estimate") if model.get(key) is not None})
    if model.get("lipSync") is not None:
        if not isinstance(model["lipSync"], bool):
            raise ValueError("lipSync is true or false. Leave it out if the provider doesn't say.")
        result["lipSync"] = model["lipSync"]
    options = []
    for option in model.get("options") or []:
        entry = dict(id=plain(option["id"]), values=[plain(value) for value in option["values"]])
        if option.get("name") is not None:
            entry["name"] = plain(option["name"])
        if option.get("default") is not None:
            entry["default"] = plain(option["default"])
        if entry["id"] == "lipSync":
            raise ValueError("Report lip sync with the model's lipSync field, not as an option.")
        if not entry["values"] or entry.get("default", entry["values"][0]) not in entry["values"]:
            raise ValueError(f"Option {entry['id']} needs its values, with the default among them.")
        options.append(entry)
    if len({option["id"] for option in options}) != len(options):
        raise ValueError("Option IDs must be distinct in each model.")
    allowed = {option["id"]: option["values"] for option in options}
    allowed["lipSync"] = ["on", "off"]
    prices = []
    for price in model.get("prices") or []:
        terms = {key: plain(value) for key, value in price["options"].items()}
        for key, value in terms.items():
            if value not in allowed.get(key, []):
                raise ValueError(f"A price names {key} {value}, which isn't among the model's options.")
        prices.append(dict(options=terms, estimate=plain(price["estimate"])))
    if options:
        result["options"] = options
    if prices:
        result["prices"] = prices
    return result


def set_providers(args):
    if sys.stdin.isatty():
        raise ValueError('Pass the list on standard input: {"providers":[{"name":"…","models":[{"id":"…","name":"…","estimate":"…"}]}]}')
    data = json.loads(sys.stdin.read(1024 * 1024))
    items = data.get("providers") if isinstance(data, dict) else None
    if not isinstance(items, list):
        raise ValueError('Expected {"providers":[…]}.')
    clean = []
    for item in items:
        models = [clean_model(m) for m in item.get("models") or []]
        if not isinstance(item.get("name"), str) or not item["name"].strip() or any("id" not in m for m in models):
            raise ValueError("Every provider needs a name and every model an id.")
        clean.append(dict(name=item["name"].strip(), models=models))
    if len({p["name"] for p in clean}) != len(clean):
        raise ValueError("Provider names must be distinct.")
    load()
    os.makedirs("storyboard", exist_ok=True)
    if os.path.islink("storyboard"):
        raise ValueError("Expected an ordinary storyboard folder.")
    replace(PROVIDERS, (json.dumps(dict(updated=now(), providers=clean), indent=2, ensure_ascii=False) + "\n").encode("utf-8"))
    print(f"Saved {len(clean)} providers.")


def work():
    parser = argparse.ArgumentParser(prog="shepherdr storyboard", description=__doc__, allow_abbrev=False)
    actions = parser.add_subparsers(dest="action", required=True)

    def action(name, run, text):
        sub = actions.add_parser(name, help=text, description=text, allow_abbrev=False)
        sub.set_defaults(run=run)
        return sub

    sub = action("batch", show_batch, "Print the tasks of a batch the director sent, as JSON, and which are still open.")
    sub.add_argument("code", metavar="CODE", help="The code in the director's message")
    sub = action("reviews", show_reviews, "Print reviews and their scenes as JSON. Without IDs, those the director sent.")
    sub.add_argument("ids", nargs="*", metavar="ID")
    sub.add_argument("--all", action="store_true", help="Also those already handed back")
    for name, text in (("done", "Hand a review to the director to validate."), ("blocked", "Say why a review can't be done.")):
        sub = action(name, answer, text)
        sub.add_argument("ids", nargs="+", metavar="ID")
        sub.add_argument("--message", required=True, help="What changed, or why not. - reads standard input")
        sub.add_argument("--requested", action="store_true", help="A batch lists it, or the director asked for it in this conversation")
        if name == "done":
            sub.add_argument("--file", help="A result to compare with the original")
    sub = action("take", add_take, "Add a take to a scene and put it in the cut. The previous one stays.")
    sub.add_argument("scene")
    sub.add_argument("path")
    sub.add_argument("--label")
    sub.add_argument("--start", type=float, default=0, help="Where the clip starts, in seconds")
    sub.add_argument("--keep-current", action="store_true", help="Add it as an alternative only")
    sub = action("asset", add_asset, "Link a file to a scene.")
    sub.add_argument("scene")
    sub.add_argument("path")
    sub.add_argument("--role", choices=ROLES, required=True)
    sub.add_argument("--label")
    sub = action("generated", generated, "Report the approved run of a scene.")
    sub.add_argument("scene")
    sub.add_argument("path", nargs="?")
    sub.add_argument("--label")
    sub.add_argument("--message", metavar="TEXT", help="What the director should know about the clip")
    sub.add_argument("--failed", metavar="WHY")
    sub.add_argument("--lip-sync", choices=("applied", "not-applied"), help="Whether the lips of this clip already follow the voice")
    sub = action("method", set_method, "Propose how to generate a scene. It never approves spending.")
    sub.add_argument("scene")
    for name in ("provider", "model", "prompt", "estimate"):
        sub.add_argument("--" + name)
    sub.add_argument("--option", action="append", default=[], metavar="ID=VALUE", help="A choice of the model, such as resolution=1080p. Repeat it")
    sub.add_argument("--review", action="append", default=[], metavar="ID", help="A review that needs this new run. Hands it back for approval. Repeat it")
    sub.add_argument("--message", metavar="TEXT", help="With --review: why it needs a new run and what changes")
    sub.add_argument("--lip-sync", choices=("on", "off"), help="Whether lips must follow a voice in this scene")
    for name, text in (("base", "The clip or picture it starts from"), ("voice", "The voice the lips follow")):
        sub.add_argument("--" + name, metavar="FILE", help=text + ". An empty value removes it")
        sub.add_argument(f"--{name}-start", metavar="TIME", help=f"Where that file starts being used, such as 9f or 0.375")
    sub = action("split", split_scene, "Divide a scene. A run under way stays one: its clip fills every part.")
    sub.add_argument("scene")
    sub.add_argument("ranges", nargs="+", metavar="START-END", help="Inside the scene, end exclusive: 9f-74f 74f-159f")
    sub = action("fps", set_rate, "Set the frame rate of the film.")
    sub.add_argument("rate", choices=list(RATES))
    action("graphics", show_graphics, "Print the graphics over the film as JSON, with what is wrong in each.")
    sub = action("check-graphic", check_graphic, "Check that a movie can go over the film. Changes nothing.")
    sub.add_argument("path")
    sub = action("graphic", set_graphic, "Register or change a graphic over the film. It never touches takes, approvals or runs.")
    sub.add_argument("id", metavar="ID", help="A name that stays the same in every version")
    sub.add_argument("path", nargs="?", metavar="FILE", help="A ProRes 4444 movie with straight alpha and no sound")
    sub.add_argument("--start", metavar="TIME", help="On the film: 42.5, 1013/24 or 1013f")
    sub.add_argument("--end", metavar="TIME", help="On the film, exclusive")
    sub.add_argument("--duration", metavar="TIME")
    sub.add_argument("--start-in-file", metavar="TIME", help="Where the movie starts being used")
    sub.add_argument("--layer", type=int, help="Higher goes on top")
    sub.add_argument("--opacity", type=float)
    sub.add_argument("--anchor", metavar="lyric:ID|scene:ID|none", help="Follow a line or a scene when the cut changes")
    sub.add_argument("--keyframes", metavar="JSON", help='[{"at":"0","opacity":0},{"at":"6f","opacity":1}], from the start of the graphic. - reads standard input')
    sub.add_argument("--label")
    group = sub.add_mutually_exclusive_group()
    group.add_argument("--hide", action="store_true")
    group.add_argument("--show", action="store_true")
    group.add_argument("--remove", action="store_true", help="Take it off the film. The files stay")
    sub = action("words", set_words, "Light up words of a lyric at their moment, without moving the line.")
    sub.add_argument("line", metavar="LINE-ID")
    sub.add_argument("words", nargs="*", metavar="WORD=START-END", help="On the clock of the film")
    sub.add_argument("--clear", action="store_true")
    sub.add_argument("--position", choices=("top", "center", "bottom", "default"), help="Where this line goes, such as away from a mouth")
    sub = action("prepared", prepared, "Report that a scene is ready to approve. Generates nothing.")
    sub.add_argument("scene")
    sub.add_argument("--message", metavar="TEXT")
    sub.add_argument("--failed", metavar="WHY")
    action("providers", set_providers, "Save the generation tools of this session from JSON on standard input.")
    args = parser.parse_args()
    args.run(args)


def main():
    if len(sys.argv) > 1 and sys.argv[1] not in ("new", "import", "-h", "--help") and not sys.argv[1].startswith("-"):
        return work()
    parser = argparse.ArgumentParser(prog="shepherdr storyboard", description=__doc__, allow_abbrev=False,
                                     epilog="Also: batch, reviews, done, blocked, take, asset, generated, method, prepared, providers, split, fps, graphics, check-graphic, graphic, words. Each has --help.")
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
    except (KeyError, TypeError, AttributeError):
        sys.exit(f"shepherdr storyboard: {BOARD} has an incomplete or invalid record. Check its format.")
    except (OSError, ValueError) as error:
        sys.exit(f"shepherdr storyboard: {error}")

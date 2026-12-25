#!/bin/sh
# Tests the agent tools' command line against a fake herdr. The command runs with sh, or with
# TEST_SHELL: try dash, bash, busybox sh and zsh's sh, the shells agents meet, and a locale such
# as en_US.UTF-8.
#   sh Tests/AgentTools/test.sh
#   LC_ALL=en_US.UTF-8 TEST_SHELL=bash sh Tests/AgentTools/test.sh
# Python 3, when present, also checks letters and exercises the optional storyboard commands.

set -u
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
repo=$(CDPATH='' cd -- "$here/../.." && pwd -P)
cli="$repo/Sources/ShepherdrCore/Resources/AgentTools/bin/shepherdr"
shell=${TEST_SHELL:-sh}
failures=0
passed=0
scratch=$(mktemp -d "${TMPDIR:-/tmp}/shepherdr-tests.XXXXXX") && scratch=$(cd "$scratch" && pwd -P)
trap 'rm -rf "$scratch"' EXIT
cp "$here/fake-herdr" "$scratch/herdr"
chmod +x "$scratch/herdr"

# MARK: Harness

# A fresh home inside a Herdr pane, with a machine list as Shepherdr writes it on the Mac.
setup() {
    test_name=$1
    home="$scratch/$1"
    mkdir -p "$home/.shepherdr" "$home/work dir"
    log="$home/herdr.log"
    : >"$log"
    {
        printf '# shepherdr machines 1 rev 3f2a9c1b7e04 2026-10-15T10:15:02Z\n'
        printf 'Studio\there\t-\n'
        printf 'Homelab\tdirect\t7b2d55f04e1a9c36\n'
        printf 'buildbox\tshepherdr\t-\n'
    } >"$home/.shepherdr/machines"
}

# Runs the CLI as an agent in pane w1:p1 would. Leaves $output and $status.
run() {
    output=$(cd "$home/work dir" && env HOME="$home" HERDR_BIN_PATH="$scratch/herdr" HERDR_ENV=1 HERDR_PANE_ID=w1:p1 \
        FAKE_HERDR_LOG="$log" TMPDIR="$scratch" "$shell" "$cli" "$@" 2>&1)
    status=$?
}

# Runs it outside Herdr.
run_outside() {
    output=$(cd "$home/work dir" && env -u HERDR_ENV -u HERDR_PANE_ID HOME="$home" HERDR_BIN_PATH="$scratch/herdr" \
        FAKE_HERDR_LOG="$log" TMPDIR="$scratch" "$shell" "$cli" "$@" 2>&1)
    status=$?
}

problem() {
    printf 'FAIL %s: %s\n' "$test_name" "$1"
    failures=$((failures + 1))
}

expect_status() { [ "$status" -eq "$1" ] || problem "exit status $status, expected $1. Output: $output"; }
expect_output() { case $output in *"$1"*) ;; *) problem "output lacks \"$1\": $output" ;; esac; }
expect_logged() { grep -Fqx -- "$1" "$log" || problem "herdr was never passed \"$1\""; }
expect_not_logged() { ! grep -Fqx -- "$1" "$log" || problem "herdr was passed \"$1\""; }

# The only letter in the outbox: its folder in $letter and its JSON in $json.
the_letter() {
    letter=
    count=0
    for entry in "$home/.shepherdr/outbox"/*; do
        [ -d "$entry" ] || continue
        letter=$entry
        count=$((count + 1))
    done
    [ "$count" -eq 1 ] || { problem "expected one letter, found $count"; json=; return; }
    for entry in "$home/.shepherdr/outbox"/.tmp-*; do
        [ -e "$entry" ] && problem "a letter was left half written: $entry"
    done
    json=$(cat "$letter/letter.json")
    if command -v python3 >/dev/null 2>&1; then
        printf '%s' "$json" | python3 -c 'import json, sys; json.load(sys.stdin)' 2>/dev/null || problem "invalid JSON: $json"
    fi
    id=$(basename "$letter")
    expect_json "\"id\":\"$id\""
    case $id in [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
    *) problem "unexpected letter id $id" ;;
    esac
}

expect_json() { case $json in *"$1"*) ;; *) problem "letter lacks $1: $json" ;; esac; }
expect_no_letter() {
    for entry in "$home/.shepherdr/outbox"/* "$home/.shepherdr/outbox"/.tmp-*; do
        [ -e "$entry" ] && problem "unexpected letter $entry"
    done
}
expect_doorbell() { expect_logged "shepherdr-mail=$id"; }

done_test() { passed=$((passed + 1)); }

# MARK: Tests

setup version
run version
expect_status 0
expect_output "shepherdr 16 (protocol 1)"
run help
expect_output "shepherdr spawn [options]"
expect_output "shepherdr storyboard new [--title NAME]"
expect_output "shepherdr storyboard import [--title NAME]"
run skill
expect_output "name: shepherdr"
for skill in shepherdr-storyboard-new shepherdr-storyboard-import; do
    run skill "$skill"
    expect_status 0
    expect_output "name: $skill"
    expect_output "shepherdr.storyboard/1"
    expect_output "storyboard.json"
    expect_output "--presentation"
done
run skill shepherdr-storyboard-review
expect_status 0
expect_output "name: shepherdr-storyboard-review"
expect_output "storyboard done ID"
expect_output "storyboard batch CODE"
expect_output "storyboard prepared s03"
run skill ../not-a-skill
expect_status 2
run frobnicate
expect_status 2
done_test

if command -v python3 >/dev/null 2>&1; then
    setup storyboard
    project="$home/work dir"
    board="$project/storyboard.json"
    run_outside storyboard new --w
    expect_status 2
    run_outside storyboard new --title '  Night Flight  ' --scene 'Opening' --scene='-Plano'
    expect_status 0
    expect_output '"schema": "shepherdr.storyboard/1"'
    expect_output '"title": "Night Flight"'
    expect_output '"number": "s02"'
    expect_output '"title": "-Plano"'
    if [ -e "$board" ] || [ -e "$project/storyboard" ]; then problem "dry run wrote a file or directory"; fi
    run_outside storyboard new --title "$(printf '%0513d' 1)" --write
    expect_status 2
    [ ! -e "$board" ] || problem "saved an invalid production title"
    run_outside storyboard import
    expect_status 2
    mkdir -p "$project/S02a/frames" "$project/.hidden" "$project/storyboard/inbox" "$project/storyboard/frames"
    touch "$project/S02a/take10.mov" "$project/S02a/take2.mov" "$project/S02a/ref.png" \
        "$project/S02a/frame_0001.jpg" "$project/S02a/frames/video.mov" "$project/S02a_0002.exr" \
        "$project/S02a.py" "$project/.hidden/S07.mov" "$project/S100.png" "$project/S03.wav" \
        "$project/S09:bad.mp4" "$project/Loose_v2.mp4" "$project/Loose_v3.mp4" \
        "$project/storyboard/inbox/S04.mov" "$project/storyboard/frames/S05.png" "$home/S05.mov"
    ln -s "$home/S05.mov" "$project/S06.mov"
    ln -s "$home" "$project/symlink"
    printf 'raise RuntimeError("loaded from project")\n' >"$project/json.py"
    run_outside storyboard import --w
    expect_status 2
    run_outside storyboard import --title 'Luz y sombra'
    expect_status 0
    [ ! -e "$board" ] || problem "import preview created a file"
    printf '%s\n' "$output" >"$home/draft"
    run_outside storyboard import --title 'Luz y sombra' --write
    expect_status 0
    expect_output "Created storyboard.json"
    python3 -I -S -B - "$home/draft" "$board" <<'PY' || problem "unexpected storyboard"
import json, sys, uuid
with open(sys.argv[1]) as draft, open(sys.argv[2]) as board:
    preview, result = json.load(draft), json.load(board)
assert uuid.UUID(preview.pop("id")) != uuid.UUID(result.pop("id")) and result == preview
assert set(result) == {"schema", "settings", "scenes", "lyrics", "reviews"}
assert result["schema"] == "shepherdr.storyboard/1" and result["lyrics"] == result["reviews"] == []
assert result["settings"] == {"title":"Luz y sombra", "durationPolicy":"longest", "lyricPosition":"bottom"}
assert [s["number"] for s in result["scenes"]] == ["s02a", "s03", "s100", "s101"]
a, b, c, d = result["scenes"]
assert [t["label"] for t in a["takes"]] == ["take2.mov", "take10.mov"]
assert {t["label"] for t in a["assets"]} == {"ref.png", "S02a.py"}
assert not b["takes"] and b["assets"][0]["path"] == "S03.wav"
assert c["selectedID"] == c["takes"][0]["id"]
assert len(d["takes"]) == 2 and all("selectedID" not in s for s in (a, b, d))
PY
    cp "$board" "$home/original"
    run_outside storyboard new --write
    expect_status 1
    cmp -s "$home/original" "$board" || problem "replaced an existing board"
    [ -f "$project/storyboard/inbox/S04.mov" ] || problem "removed pending proposal"
    [ -f "$project/storyboard/frames/S05.png" ] || problem "removed review evidence"
    [ ! -s "$log" ] || problem "storyboard contacted Herdr"
    expect_no_letter
    done_test

    setup storyboard_references
    project="$home/work dir"
    mkdir "$project/referencias" "$project/References" "$project/inspiración" "$project/Inspiration" "$project/clips"
    touch "$project/S01.mov" "$project/referencias/S01.mov" "$project/References/S01_ref.png" \
        "$project/referencias/inspiración.png" "$project/inspiración/S01.png" "$project/Inspiration/style.png" \
        "$project/S02a_v01.mov" "$project/S02a_v02.mov" "$project/S02a_referencia.jpg" \
        "$project/clips/inspiración.mov"
    printf 'version https://git-lfs.github.com/spec/v1\noid sha256:%064d\nsize 10000000\n' 0 >"$project/S03_regreso.mov"
    cp "$project/S03_regreso.mov" "$home/pointer"
    run_outside storyboard import --write
    expect_status 0
    python3 -I -S -B - "$project/storyboard.json" <<'PY' || problem "mishandled references or LFS"
import json, sys
with open(sys.argv[1]) as board:
    scenes = json.load(board)["scenes"]
assert [s["number"] for s in scenes] == ["s01", "s02a", "s03", "s04"]
a, b, c, d = scenes
assert len(a["takes"]) == 1 and a["takes"][0]["path"] == "S01.mov" and len(a["assets"]) == 3
assert len(b["takes"]) == 2 and b["assets"][0]["path"] == "S02a_referencia.jpg" and "selectedID" not in b
assert "selectedID" not in c and "Git LFS" in c["takes"][0]["warning"]
assert c["takes"][0]["path"] == "S03_regreso.mov" and d["takes"][0]["path"].startswith("clips/")
PY
    cmp -s "$home/pointer" "$project/S03_regreso.mov" || problem "modified a Git LFS pointer"
    done_test

    setup storyboard_sources
    project="$home/work dir"
    touch "$project/S02.blend" "$project/S02.md" "$project/S100.py"
    run_outside storyboard import --write
    expect_status 0
    python3 -I -S -B - "$project/storyboard.json" <<'PY' || problem "could not start before the first render"
import json, sys
with open(sys.argv[1]) as board:
    project = json.load(board)
assert project["settings"]["title"] == "work dir"
scenes = project["scenes"]
assert [s["number"] for s in scenes] == ["s02", "s100"]
assert all(not s["takes"] and "selectedID" not in s for s in scenes)
assert [a["path"] for s in scenes for a in s["assets"]] == ["S02.blend", "S02.md", "S100.py"]
PY
    done_test

    setup storyboard_reviews
    project="$home/work dir"
    board="$project/storyboard.json"
    mkdir -p "$project/renders" "$project/.hidden"
    touch "$project/renders/new.mp4" "$project/renders/run.mp4" "$project/plate.png" "$project/.hidden/x.mp4" "$home/outside.mp4"
    ln -s "$home/outside.mp4" "$project/link.mp4"
    cat >"$board" <<'JSON'
{"schema":"shepherdr.storyboard/1","id":"film","custom":{"kept":true},"lyrics":[],
 "scenes":[{"id":"one","number":"s01","title":"Opening","notes":"","duration":{"value":4,"timescale":1},"takes":[{"id":"old","path":"old.mp4","label":"","inPoint":{"value":0,"timescale":1}}],"selectedID":"old","ancestors":["zero"]},
  {"id":"two","number":"s02","title":"Más luz","notes":"","duration":{"value":2,"timescale":1},"takes":[],"generation":{"provider":"Acme","model":"v2","estimate":"3 credits"}}],
 "reviews":[{"id":"r1","created":"","author":"Director","text":"Warmer","shotID":"zero","sceneNumber":"s01","sceneTime":{"value":0,"timescale":1},"time":{"value":0,"timescale":1},"cutTime":{"value":0,"timescale":1},"cutID":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","view":"scene","replies":[],"sent":"2026-01-01T00:00:00Z","comments":[{"created":"","author":"Director","text":"Still cold"}]},
  {"id":"r2","created":"","author":"Director","text":"Later","shotID":"two","sceneNumber":"s02","sceneTime":{"value":0,"timescale":1},"time":{"value":0,"timescale":1},"cutTime":{"value":0,"timescale":1},"cutID":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","view":"scene","replies":[]}]}
JSON
    run_outside storyboard reviews
    expect_status 0
    expect_output '"request": "Warmer"'
    expect_output '"Still cold"'
    expect_output '"one"'
    case $output in *Later*) problem "listed a review that wasn't sent" ;; esac
    cp "$board" "$home/original"
    for bad in .hidden/x.mp4 link.mp4 ../../outside.mp4 missing.mp4 renders; do
        run_outside storyboard take s01 "$bad"
        [ "$status" -ne 0 ] || problem "accepted $bad"
    done
    run_outside storyboard generated s02 renders/run.mp4
    [ "$status" -ne 0 ] || problem "reported a run nobody approved"
    run_outside storyboard 'done' nobody --message x
    [ "$status" -ne 0 ] || problem "answered an unknown review"
    # A review still in the director's queue isn't work yet.
    run_outside storyboard reviews --all
    case $output in *Later*) problem "listed a draft review with --all" ;; esac
    expect_output '1 not sent yet'
    run_outside storyboard 'done' r2 --message x
    [ "$status" -ne 0 ] || problem "handed back a review that wasn't sent"
    run_outside storyboard blocked r1 r2 --message x
    [ "$status" -ne 0 ] || problem "handed back a batch with a review that wasn't sent"
    expect_output "hasn't sent r2"
    cmp -s "$home/original" "$board" || problem "a refused command changed the board"
    run_outside storyboard take S01 renders/new.mp4 --label 'Warm' --start 0.5
    expect_status 0
    run_outside storyboard asset two plate.png --role concept
    expect_status 0
    run_outside storyboard method s02 --prompt 'Lluvia'
    expect_status 0
    run_outside storyboard 'done' r1 --message 'Más cálido' --file renders/new.mp4
    expect_status 0
    run_outside storyboard blocked r2 --message 'No plate' --requested
    expect_status 0
    output=$(cd "$home/work dir" && printf '%s' '{"providers":[{"name":"Acme","models":[{"id":"v2","estimate":"3 credits"}]}]}' |
        HOME="$home" "$shell" "$cli" storyboard providers 2>&1)
    status=$?
    expect_status 0
    python3 -I -S -B - "$project" <<'PY' || problem "unexpected review results"
import json, sys
board = json.load(open(sys.argv[1] + "/storyboard.json"))
assert board["custom"] == {"kept": True}
one, two = board["scenes"]
assert [t["path"] for t in one["takes"]] == ["old.mp4", "renders/new.mp4"] and one["selectedID"] == one["takes"][1]["id"]
assert one["versions"][0]["take"]["id"] == "old" and one["takes"][1]["inPoint"] == {"value": 500, "timescale": 1000}
assert two["assets"][0]["role"] == "concept" and two["generation"] == {"provider": "Acme", "model": "v2", "estimate": "3 credits", "prompt": "Lluvia"}
a, b = board["reviews"]
assert a["done"] and a["replies"][0]["message"] == "Más cálido" and len(a["replies"][0]["sha256"]) == 64 and "resolved" not in a
assert b["blocked"] and "done" not in b
tools = json.load(open(sys.argv[1] + "/storyboard/providers.json"))
assert tools["providers"] == [{"name": "Acme", "models": [{"id": "v2", "estimate": "3 credits"}]}]
PY
    # A batch is exactly the file its code names. Its tasks close as they are handed back.
    cp "$board" "$home/before-batch"
    code=$(python3 -I -S -B - "$project" <<'PY'
import hashlib, json, os, sys
root = sys.argv[1]
board = json.load(open(root + "/storyboard.json"))
two = board["scenes"][1]
two["generation"].update(sent="2026-01-02T00:00:00Z")
run = {key: board["reviews"][1][key] for key in ("created", "author", "shotID", "sceneNumber", "sceneTime", "time", "cutTime", "cutID", "view")}
board["reviews"] = [
    {**board["reviews"][0], "id": "r3", "replies": [], "comments": [], "done": None},
    {**run, "id": "g1", "text": "Generate the clip", "generation": True, "replies": [], "sent": "2026-01-02T00:00:00Z"}]
board["reviews"][0].pop("done")
json.dump(board, open(root + "/storyboard.json", "w"))
batch = {"schema": "shepherdr.batch/1", "projectID": "film", "created": "2026-01-02T00:00:00Z", "instructions": "Follow the skill",
         "reviews": [{"id": "r3", "round": 0}], "preparations": [],
         "generations": [{"reviews": [{"id": "g1", "round": 0}], "sceneID": "two", "scene": "s02", "provider": "Acme", "estimate": "3 credits"}]}
data = json.dumps(batch).encode()
name = hashlib.sha256(data).hexdigest()[:16]
os.makedirs(root + "/storyboard/batches")
open(f"{root}/storyboard/batches/{name}.json", "wb").write(data)
open(f"{root}/storyboard/batches/{'0' * 16}.json", "wb").write(data)
print(name)
PY
)
    run_outside storyboard batch 0000000000000000
    [ "$status" -ne 0 ] || problem "read a batch whose content doesn't match its code"
    run_outside storyboard batch ../batches/x
    [ "$status" -ne 0 ] || problem "read a batch outside its folder"
    run_outside storyboard batch "$code"
    expect_status 0
    expect_output '"open": 2'
    expect_output '"estimate": "3 credits"'
    run_outside storyboard 'done' g1 --message 'Made it'
    [ "$status" -ne 0 ] || problem "closed an approved run without its clip"
    run_outside storyboard generated s02 renders/run.mp4 --message 'Light rain'
    expect_status 0
    run_outside storyboard batch "$code"
    expect_output '"open": 1'
    # The review needs another picture: the finished clip stays listed and the proposal waits.
    run_outside storyboard method s02 --prompt 'Slower' --review g1
    [ "$status" -ne 0 ] || problem "proposed a run for a review without saying why"
    run_outside storyboard method s01 --provider Acme --review g1 --message 'x'
    [ "$status" -ne 0 ] || problem "answered a review of another scene"
    run_outside storyboard method s02 --prompt 'Slower' --estimate '4 credits' --review g1 --message 'It has to move slower'
    expect_status 0
    run_outside storyboard batch "$code"
    expect_output '"open": 1'
    python3 -I -S -B - "$board" <<'PY' || problem "unexpected generation results"
import json, sys
board = json.load(open(sys.argv[1]))
two, note = board["scenes"][1], board["reviews"][1]
assert [t["path"] for t in two["takes"]] == ["renders/run.mp4"] and two["selectedID"] == two["takes"][0]["id"]
made, = two["generations"]
assert made["path"] == "renders/run.mp4" and made["generation"]["prompt"] == "Lluvia" and made["generation"]["done"]
assert two["generation"] == {"provider": "Acme", "model": "v2", "prompt": "Slower", "estimate": "4 credits"}
assert [r["message"] for r in note["replies"]] == ["Light rain", "It has to move slower"] and note["blocked"] and "done" not in note
PY
    cp "$home/before-batch" "$board"
    # A preparation is reported once, and only when the director asked for it.
    run_outside storyboard prepared s02 --message 'Ready'
    [ "$status" -ne 0 ] || problem "reported a preparation nobody asked for"
    python3 -I -S -B - "$board" <<'PY'
import json, sys
board = json.load(open(sys.argv[1]))
for scene in board["scenes"]:
    scene["preparation"] = {"sent": "2026-01-01T00:00:00Z"}
json.dump(board, open(sys.argv[1], "w"))
PY
    run_outside storyboard prepared s01 --message 'Ready'
    [ "$status" -ne 0 ] || problem "reported a scene without a prompt as ready"
    run_outside storyboard prepared s01 --failed 'No picture of the character'
    expect_status 0
    run_outside storyboard prepared s02 --message 'Prompt and first frame'
    expect_status 0
    run_outside storyboard prepared s02 --message 'Again'
    [ "$status" -ne 0 ] || problem "reported the same preparation twice"
    python3 -I -S -B - "$board" <<'PY' || problem "unexpected preparations"
import json, sys
one, two = (s["preparation"] for s in json.load(open(sys.argv[1]))["scenes"])
assert one["problem"] == "No picture of the character" and "done" not in one
assert two["done"] and two["message"] == "Prompt and first frame"
PY
    # A price belongs to its exact choices.
    run_outside storyboard method s02 --option resolution=1080p --lip-sync on --estimate '9 credits'
    expect_status 0
    run_outside storyboard method s01 --lip-sync off
    expect_status 0
    for bad in resolution =1080p "resolution=$(printf '%0300d' 1)"; do
        run_outside storyboard method s02 --option "$bad"
        [ "$status" -ne 0 ] || problem "accepted the option $bad"
    done
    python3 -I -S -B - "$board" <<'PY' || problem "unexpected generation options"
import json, sys
one, two = json.load(open(sys.argv[1]))["scenes"]
assert two["lipSync"] is True and two["generation"]["options"] == {"resolution": "1080p"} and two["generation"]["estimate"] == "9 credits"
assert one["lipSync"] is False and "generation" not in one
PY
    run_outside storyboard method s02 --option resolution=720p
    expect_status 0
    run_outside storyboard reviews r1 r2
    case $output in *'9 credits'*) problem "kept the price of other options" ;; esac
    run_outside storyboard method s02 --option resolution= --lip-sync off --estimate '3 credits'
    expect_status 0
    output=$(cd "$home/work dir" && printf '%s' '{"providers":[{"name":"Acme","models":[{"id":"v2","lipSync":true,"options":[{"id":"fps","values":[24,30],"default":24}],"prices":[{"options":{"fps":30,"lipSync":true},"estimate":"5 credits"}]}]}]}' |
        HOME="$home" "$shell" "$cli" storyboard providers 2>&1)
    status=$?
    expect_status 0
    python3 -I -S -B - "$project" <<'PY' || problem "unexpected model options"
import json, sys
assert json.load(open(sys.argv[1] + "/storyboard/providers.json"))["providers"][0]["models"] == [
    {"id": "v2", "lipSync": True, "options": [{"id": "fps", "values": ["24", "30"], "default": "24"}],
     "prices": [{"options": {"fps": "30", "lipSync": "on"}, "estimate": "5 credits"}]}]
PY
    output=$(cd "$home/work dir" && printf '%s' '{"providers":[{"name":"Acme","models":[{"id":"v2","prices":[{"options":{"fps":30},"estimate":"5"}]}]}]}' |
        HOME="$home" "$shell" "$cli" storyboard providers 2>&1)
    status=$?
    [ "$status" -ne 0 ] || problem "accepted a price for an option the model lacks"
    # A batch that was sent can be reported once.
    python3 -I -S -B - "$board" <<'PY'
import json, sys
board = json.load(open(sys.argv[1]))
board["scenes"][1]["generation"]["sent"] = "2026-01-01T00:00:00Z"
json.dump(board, open(sys.argv[1], "w"))
PY
    run_outside storyboard method s02 --model v3
    [ "$status" -ne 0 ] || problem "changed a run under way"
    run_outside storyboard generated s02 renders/run.mp4
    expect_status 0
    run_outside storyboard generated s02 renders/run.mp4
    [ "$status" -ne 0 ] || problem "reported the same run twice"
    # Another run keeps the record of one made before clips had their own.
    python3 -I -S -B - "$board" <<'PY'
import json, sys
board = json.load(open(sys.argv[1]))
two = board["scenes"][1]
two.pop("generations")
two["duration"] = {"value": 168, "timescale": 24}
json.dump(board, open(sys.argv[1], "w"))
PY
    run_outside storyboard method s02 --prompt 'Dance' --lip-sync on --base renders/run.mp4 --base-start 9f
    expect_status 0
    run_outside storyboard fps 24
    expect_status 0
    # One run for a scene divided meanwhile: one report fills both parts.
    python3 -I -S -B - "$board" <<'PY'
import json, sys
board = json.load(open(sys.argv[1]))
two = board["scenes"][1]
assert two["generations"][0]["path"] == "renders/run.mp4" and two["generation"]["prompt"] == "Dance", two
assert two["generation"]["base"]["inPoint"] == {"value": 3, "timescale": 10}
two["generation"].update(sent="2026-01-03T00:00:00Z", process="P1")
json.dump(board, open(sys.argv[1], "w"))
PY
    run_outside storyboard split s02 74f-159f 9f-74f
    [ "$status" -ne 0 ] || problem "split a scene out of order"
    run_outside storyboard split s02 9f-74f 74f-159f
    expect_status 0
    expect_output "s02a, s02b"
    run_outside storyboard generated s02 renders/run.mp4 --lip-sync applied
    expect_status 0
    run_outside storyboard generated s02b renders/run.mp4
    [ "$status" -ne 0 ] || problem "reported a shared run twice"
    python3 -I -S -B - "$board" <<'PY'
import json, sys
a, b = [s for s in json.load(open(sys.argv[1]))["scenes"] if (s.get("generation") or {}).get("process") == "P1"]
for part, start, length in ((a, 9, 65), (b, 74, 85)):
    clip, take = part["generations"][0], part["takes"][-1]
    assert part["selectedID"] == take["id"]
    assert take["inPoint"]["value"] * 24 == start * take["inPoint"]["timescale"], take
    assert part["duration"]["value"] * 24 == length * part["duration"]["timescale"]
    assert clip["generation"]["process"] == "P1" and clip["lipSyncApplied"] is True and len(part["generations"]) == 2
assert a["generations"][0]["id"] == b["generations"][0]["id"]
PY
    # Graphics: a real header is enough, since nothing here decodes a frame.
    python3 -I -S -B - "$project" <<'PY'
import struct, sys
def atom(kind, *parts):
    data = b"".join(parts)
    return struct.pack(">I4s", len(data) + 8, kind) + data
def track(kind, entry, frames):
    return atom(b"trak", atom(b"mdia", atom(b"mdhd", struct.pack(">IIIIII", 0, 0, 0, 24, frames, 0)), atom(b"hdlr", struct.pack(">II4s", 0, 0, kind)),
        atom(b"minf", atom(b"stbl", atom(b"stsd", struct.pack(">II", 0, 1), entry), atom(b"stts", struct.pack(">IIII", 0, 1, frames, 1))))))
def picture(codec, depth):
    return struct.pack(">I4s", 86, codec) + b"\0" * 24 + struct.pack(">HH", 1280, 720) + b"\0" * 46 + struct.pack(">Hh", depth, -1)
def movie(name, *tracks):
    open(f"{sys.argv[1]}/{name}.mov", "wb").write(atom(b"ftyp", b"qt  ") + atom(b"mdat", b"12345678") + atom(b"moov", *tracks))
movie("phrase1", track(b"vide", picture(b"ap4h", 32), 93))
movie("phrase2", track(b"vide", picture(b"ap4h", 32), 100))
movie("opaque", track(b"vide", picture(b"ap4h", 24), 93))
movie("plain", track(b"vide", picture(b"apcn", 24), 93))
movie("loud", track(b"vide", picture(b"ap4h", 32), 93), track(b"soun", b"\0" * 90, 93))
open(sys.argv[1] + "/broken.mov", "wb").write(b"\0\0\0\7moov")
PY
    cp "$board" "$home/before-graphic"
    for bad in opaque plain loud broken missing; do
        run_outside storyboard graphic phrase "$bad.mov"
        [ "$status" -ne 0 ] || problem "registered $bad.mov"
    done
    run_outside storyboard check-graphic phrase1.mov
    expect_status 0
    expect_output '"frames": 93'
    cmp -s "$board" "$home/before-graphic" || problem "a rejected graphic changed the storyboard"
    run_outside storyboard graphic phrase phrase1.mov --start 1013f --end 1200f
    [ "$status" -ne 0 ] || problem "registered a graphic longer than its movie"
    run_outside storyboard graphic phrase phrase1.mov --start 1013f --end 1106f --keyframes '[{"at":"0","opacity":0},{"at":"6f","opacity":1}]'
    expect_status 0
    expect_output "from frame 1013 up to 1106"
    run_outside storyboard graphic phrase phrase2.mov --opacity 0.5 --anchor scene:s02b
    expect_status 0
    run_outside storyboard graphic phrase --keyframes '[{"at":"0","run":"rm"}]'
    [ "$status" -ne 0 ] || problem "accepted an unknown keyframe field"
    run_outside storyboard graphics
    expect_status 0
    expect_output '"startFrame": 1013.0'
    expect_output 'phrase1.mov'
    python3 -I -S -B - "$board" "$home/before-graphic" <<'PY'
import json, sys
after, before = (json.load(open(name)) for name in sys.argv[1:])
item = after.pop("graphics")[0]
# Not a take, a selection, an approval or a run.
assert after == before
assert item["path"] == "phrase2.mov" and [v["path"] for v in item["versions"]] == ["phrase1.mov"] and item["anchor"]["kind"] == "scene"
after["lyrics"] = [{"id": "l", "start": {"value": 1013, "timescale": 24}, "duration": {"value": 93, "timescale": 24}, "text": "Here comes the light"}]
after["graphics"] = [item]
json.dump(after, open(sys.argv[1], "w"))
PY
    run_outside storyboard words l moon=1040f-1050f
    [ "$status" -ne 0 ] || problem "marked a word the line lacks"
    run_outside storyboard words l light=1040f-1200f
    [ "$status" -ne 0 ] || problem "lit a word after its line"
    run_outside storyboard words l light=1040f-1050f --position top
    expect_status 0
    grep -q '"position": "top"' "$board" || problem "didn't move the line"
    run_outside storyboard graphic phrase --remove
    expect_status 0
    ! grep -q '"graphics"' "$board" || problem "left the graphic"
    [ ! -s "$log" ] || problem "storyboard contacted Herdr"
    expect_no_letter
    done_test

    setup storyboard_existing
    project="$home/work dir"
    run_outside storyboard new --scene 'Unfilmed' --write
    expect_status 0
    [ -f "$project/storyboard.json" ] || problem "missing root storyboard"
    [ ! -e "$project/storyboard" ] || problem "created unused sidecars"
    run_outside storyboard import
    expect_status 1
    expect_output "storyboard.json already exists"
    run_outside storyboard import --write
    expect_status 1
    expect_output "storyboard.json already exists"
    done_test

    setup storyboard_safety
    project="$home/work dir"
    ln -s "$home/external" "$project/storyboard.json"
    run_outside storyboard new --write
    expect_status 1
    expect_output "storyboard.json already exists"
    [ ! -e "$home/external" ] || problem "followed a dangling storyboard symlink"
    [ -L "$project/storyboard.json" ] || problem "replaced a symlink"
    done_test

    setup storyboard_titles
    project="$home/work dir"
    mkdir "$project/   "
    touch "$project/   /-v1.mov"
    output=$(cd "$project/   " && env HOME="$home" HERDR_BIN_PATH="$scratch/herdr" "$shell" "$cli" storyboard import)
    status=$?
    expect_status 0
    expect_output '"title": "Untitled"'
    expect_output '"title": "S01"'
    done_test

    setup storyboard_presentation
    project="$home/work dir"
    run_outside storyboard new --presentation --scene 'Opening' --scene 'Questions'
    expect_status 0
    expect_output '"playback": "presentation"'
    [ ! -e "$project/storyboard.json" ] || problem "presentation preview wrote a file"
    touch "$project/S01.png" "$project/S02.png"
    run_outside storyboard import --title 'Talk' --presentation --write
    expect_status 0
    python3 -I -S -B - "$project" <<'PY' || problem "unexpected presentation"
import json, os, sys
root = sys.argv[1]
assert sorted(os.listdir(root)) == ["S01.png", "S02.png", "storyboard.json"]
with open(os.path.join(root, "storyboard.json")) as board:
    project = json.load(board)
assert project["settings"]["title"] == "Talk" and project["settings"]["playback"] == "presentation"
assert [s.get("advance", "manual") for s in project["scenes"]] == ["manual", "manual"]
PY
    done_test
fi

setup machines
run machines
expect_status 0
expect_output "You are on Studio"
expect_output "Homelab                  direct     starts it there right away"
expect_output "buildbox                 shepherdr  asks the user to approve it in Shepherdr"
rm "$home/.shepherdr/machines"
run machines
expect_status 0
expect_output "hasn't written its machine list"
run spawn --machine Homelab
expect_status 1
expect_output "only this machine is known"
done_test

setup lists
# Two Shepherdrs keep this machine, each with its own list; an older one writes the single list.
mkdir -p "$home/.shepherdr/lists"
{
    printf '# shepherdr machines 1 rev aaaaaaaaaaaa 2026-11-01T10:00:00Z\n'
    printf 'Micro\there\t-\n'
    printf 'Laptop\tshepherdr\t-\n'
    printf 'Homelab\tshepherdr\t-\n'
} >"$home/.shepherdr/lists/0123456789ab"
{
    printf '# shepherdr machines 1 rev bbbbbbbbbbbb 2026-11-01T11:00:00Z\n'
    printf 'Micro\there\t-\n'
    printf 'buildbox\tshepherdr\t-\n'
} >"$home/.shepherdr/lists/ba9876543210"
# A Shepherdr that hasn't checked this machine in years.
{
    printf '# shepherdr machines 1 rev cccccccccccc 2020-01-01T00:00:00Z\n'
    printf 'Ghost\tshepherdr\t-\n'
} >"$home/.shepherdr/lists/cccccccccccc"
touch -t 202001010000 "$home/.shepherdr/lists/cccccccccccc"
run machines
expect_status 0
expect_output "You are on Micro"
expect_output "written 2026-11-01T11:00:00Z"
expect_output "Laptop                   shepherdr  asks the user to approve it in Shepherdr"
# A route through this machine's Herdr beats asking a Shepherdr.
expect_output "Homelab                  direct     starts it there right away"
case $output in *Ghost*) problem "a list nobody checks was read: $output" ;; esac
[ "$(printf '%s\n' "$output" | grep -c buildbox)" -eq 1 ] || problem "buildbox listed more than once: $output"
run spawn --machine laptop --name lap-fix
expect_status 0
expect_output "Asked Shepherdr to start lap-fix on Laptop."
the_letter
expect_json '"kind":"spawn-request"'
expect_json '"machine":"Laptop"'
run spawn --machine Ghost
expect_status 1
expect_output "No machine named \"Ghost\""
done_test

setup spawn_here
run spawn --name api-fix --prompt "Fix the test, then hand back."
expect_status 0
expect_output "Started api-fix (claude) on Studio, in $home/work dir, and sent it your prompt."
expect_output "keeps this session on hold"
expect_logged "workspace"
expect_logged "$home/work dir"
expect_logged "api-fix"
expect_logged "Fix the test, then hand back."
expect_not_logged "--machine"
the_letter
expect_json '"kind":"spawned"'
expect_json '"from":{"pane":"w1:p1","terminal":"term_caller1"}'
expect_json '"child":{"machine":"here","pane":"w9:p1","terminal":"term_child","workspace":"w9"}'
expect_json '"name":"api-fix","agent":"claude","placement":"workspace","wait":true,"prompt":"sent"'
[ -e "$letter/message.md" ] && problem "a sent prompt was kept"
expect_doorbell
done_test

setup spawn_direct
# A ~ the caller quoted, so that the other machine expands it.
# shellcheck disable=SC2088
run spawn --machine homelab --cwd "~/src/api" --kind codex --no-wait
expect_status 0
expect_output "Started "
expect_output "(codex) on Homelab, in ~/src/api."
expect_output "without putting this session on hold"
expect_output 'herdr --machine 7b2d55f04e1a9c36'
expect_logged "7b2d55f04e1a9c36"
# shellcheck disable=SC2088
expect_logged "~/src/api"
the_letter
expect_json '"child":{"machine":"profile:7b2d55f04e1a9c36","pane":"w9:p1","terminal":"term_childremote","workspace":"w9"}'
expect_json '"agent":"codex"'
expect_json '"wait":false,"prompt":"none"'
case $json in *'"name":"api-'????'"'*) ;; *) problem "the name wasn't made from the folder: $json" ;; esac
done_test

setup spawn_request
FAKE_CALLER_AGENT=codex
export FAKE_CALLER_AGENT
run spawn --machine BUILDBOX --cwd /srv/api --prompt "Look at the logs"
expect_status 0
expect_output "Asked Shepherdr to start a session on buildbox"
expect_not_logged "create"
the_letter
expect_json '"kind":"spawn-request","from":{"pane":"w1:p1","terminal":"term_caller1"},"machine":"buildbox","cwd":"/srv/api","agent":"codex","name":null,"wait":true,"prompt":"message.md"'
[ "$(cat "$letter/message.md")" = "Look at the logs" ] || problem "the prompt wasn't kept for the request"
unset FAKE_CALLER_AGENT
rm -rf "$home/.shepherdr/outbox"
run spawn --machine buildbox --cwd src/web --shell
the_letter
expect_json '"cwd":"~/src/web","agent":null'
done_test

setup spawn_unknown
run spawn --machine nowhere
expect_status 1
expect_output 'No machine named "nowhere". Machines Shepherdr knows: Studio, Homelab, buildbox.'
expect_no_letter
done_test

setup spawn_waiting
output=$(cd "$home/work dir" && env HOME="$home" HERDR_BIN_PATH="$scratch/herdr" HERDR_ENV=1 HERDR_PANE_ID=w1:p1 \
    FAKE_HERDR_LOG="$log" FAKE_AGENT_START=not_ready TMPDIR="$scratch" "$shell" "$cli" spawn --name slow --prompt "Later, please" 2>&1)
status=$?
expect_status 0
expect_output "stopped at a startup question"
expect_output "Shepherdr sends it your prompt once it is ready."
expect_not_logged "prompt"
the_letter
expect_json '"prompt":"pending"'
[ "$(cat "$letter/message.md")" = "Later, please" ] || problem "the pending prompt wasn't kept"
done_test

setup spawn_split
run spawn --split right --shell
expect_status 0
expect_output "Started a shell"
expect_logged "split"
expect_logged "right"
expect_not_logged "start"
the_letter
expect_json '"child":{"machine":"here","pane":"w1:p2","terminal":"term_split1","workspace":"w1"}'
expect_json '"agent":null,"placement":"split"'
run spawn --split down --machine homelab
expect_status 2
done_test

setup spawn_failures
run spawn --cwd "$home/missing"
expect_status 1
expect_output "No folder at"
run spawn --name Bad
expect_status 2
run spawn --name "café"
expect_status 2
run spawn --name zed --kind Claude
expect_status 2
run spawn --shell --prompt hi
expect_status 2
# A prompt longer than a letter takes would never arrive: nothing starts.
dd if=/dev/zero bs=1024 count=300 2>/dev/null | tr '\0' a >"$home/long.md"
: >"$log"
run spawn --prompt-file "$home/long.md"
expect_status 1
expect_output "The prompt is over 256 KB"
expect_not_logged "workspace"
expect_no_letter
output=$(cd "$home/work dir" && env HOME="$home" HERDR_BIN_PATH="$scratch/herdr" HERDR_ENV=1 HERDR_PANE_ID=w1:p1 \
    FAKE_HERDR_LOG="$log" FAKE_FAIL="workspace create" TMPDIR="$scratch" "$shell" "$cli" spawn 2>&1)
status=$?
expect_status 1
expect_output "Herdr could not create a workspace on Studio: fake failure of workspace create"
expect_no_letter
done_test

setup spawn_outside
run_outside spawn --name lone
expect_status 0
expect_output "You're not in a Herdr pane"
the_letter
expect_json '"from":{}'
done_test

setup handoff
printf '# Report\nAll green.\n' >"$home/work dir/REPORT final.md"
run handoff --file "REPORT final.md" "PR opened:" "theam/api#41" --file "$home/work dir/REPORT final.md"
expect_status 0
expect_output "Handed off to the session waiting for you"
the_letter
expect_json '"kind":"handoff","from":{"pane":"w1:p1","terminal":"term_caller1"},"to":null,"body":"message.md","files":["files/REPORT_final.md","files/2-REPORT_final.md"]'
[ "$(cat "$letter/message.md")" = "PR opened: theam/api#41" ] || problem "wrong message: $(cat "$letter/message.md")"
cmp -s "$letter/files/REPORT_final.md" "$home/work dir/REPORT final.md" || problem "the attachment wasn't copied"
expect_doorbell
done_test

setup handoff_to
run handoff --to 'The "planner"@Mac' "Done"
expect_status 0
the_letter
expect_json '"to":"The \"planner\"@Mac","body":"message.md","files":[]'
done_test

setup handoff_stdin
output=$(printf 'From standard input\n' | (cd "$home/work dir" && env HOME="$home" HERDR_BIN_PATH="$scratch/herdr" HERDR_ENV=1 \
    HERDR_PANE_ID=w1:p1 FAKE_HERDR_LOG="$log" TMPDIR="$scratch" "$shell" "$cli" handoff -) 2>&1)
status=$?
expect_status 0
the_letter
[ "$(cat "$letter/message.md")" = "From standard input" ] || problem "standard input wasn't the message"
done_test

setup handoff_failures
run_outside handoff "Who am I?"
expect_status 1
expect_output "name the recipient with --to"
run handoff
expect_status 2
run handoff --file "$home/nothing.md"
expect_status 1
expect_no_letter
dd if=/dev/zero of="$home/big.bin" bs=1024 count=5200 2>/dev/null
run handoff --file "$home/big.bin" "Too big"
expect_status 1
expect_output "over 5 MB"
expect_no_letter
run_outside handoff --to planner "Outside works with a recipient"
expect_status 0
done_test

setup wait_resume
run wait-for reviewer "test runner"
expect_status 0
the_letter
expect_json '"kind":"wait","from":{"pane":"w1:p1","terminal":"term_caller1"},"sessions":["reviewer","test runner"]'
rm -rf "$home/.shepherdr/outbox"
run resume
expect_status 0
the_letter
expect_json '"kind":"resume","from":{"pane":"w1:p1","terminal":"term_caller1"},"sessions":[]'
run_outside wait-for reviewer
expect_status 1
done_test

setup close
run close
expect_status 0
expect_output "once the user presses CLOSE there, after you finish this turn"
the_letter
expect_json '"kind":"close","from":{"pane":"w1:p1","terminal":"term_caller1"},"sessions":[],"force":false'
expect_doorbell
rm -rf "$home/.shepherdr/outbox"
run close --force reviewer -- "test runner@buildbox"
expect_status 0
expect_output "Asked Shepherdr to close reviewer test runner@buildbox"
the_letter
expect_json '"sessions":["reviewer","test runner@buildbox"],"force":true'
rm -rf "$home/.shepherdr/outbox"
run close --everything
expect_status 2
run_outside close reviewer
expect_status 1
expect_no_letter
done_test

setup links
run pin "https://github.com/theam/api/pull/41" --title 'Cache "race" fix'
expect_status 0
the_letter
expect_json '"kind":"pin","from":{"pane":"w1:p1","terminal":"term_caller1"},"url":"https://github.com/theam/api/pull/41","title":"Cache \"race\" fix"'
rm -rf "$home/.shepherdr/outbox"
run open "http://localhost:3000/a?b=c"
expect_status 0
the_letter
expect_json '"kind":"open","from":{"pane":"w1:p1","terminal":"term_caller1"},"url":"http://localhost:3000/a?b=c"'
rm -rf "$home/.shepherdr/outbox"
run pin "file:///etc/passwd"
expect_status 2
run open "javascript:alert(1)"
expect_status 2
run open "https://example.com/a b"
expect_status 2
run open "missing.html"
expect_status 2
expect_output "No file at missing.html"
run open .
expect_status 2
expect_no_letter
mkdir -p "$home/work dir/out"
printf '<h1>Report</h1>\n' >"$home/work dir/out/report v2.html"
run open "out/report v2.html"
expect_status 0
expect_output "opens a copy"
the_letter
expect_json "\"kind\":\"open\",\"from\":{\"pane\":\"w1:p1\",\"terminal\":\"term_caller1\"},\"path\":\"$home/work dir/out/report v2.html\",\"files\":[\"files/report_v2.html\"]"
cmp -s "$letter/files/report_v2.html" "$home/work dir/out/report v2.html" || problem "the file wasn't copied"
expect_doorbell
rm -rf "$home/.shepherdr/outbox"
run_outside open "out/report v2.html"
expect_status 1
expect_no_letter
done_test

setup notify
run notify "Migration" "finished"
expect_status 0
the_letter
expect_json '"kind":"notify","from":{"pane":"w1:p1","terminal":"term_caller1"},"body":"message.md"'
[ "$(cat "$letter/message.md")" = "Migration finished" ] || problem "wrong notification text"
done_test

setup folders
run folders --machine homelab
expect_status 0
expect_output "Folders with sessions on Homelab, the busiest first:
/srv/api
/srv/web"
run folders --machine buildbox
expect_status 1
expect_output "can't reach buildbox"
done_test

setup status
run notify "one"
run status
expect_status 0
expect_output "Machine: Studio"
expect_output "Herdr pane: w1:p1 (terminal term_caller1)"
expect_output "Letters waiting for Shepherdr: 1"
done_test

printf '%s passed, %s failed (%s)\n' "$passed" "$failures" "$shell"
[ "$failures" -eq 0 ]

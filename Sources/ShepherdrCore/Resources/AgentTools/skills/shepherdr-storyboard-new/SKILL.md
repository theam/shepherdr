---
name: shepherdr-storyboard-new
description: Create a storyboard for Shepherdr’s Slopcore Mode from a brief, presentation outline, script, song or scene list. Use when asked to start an empty storyboard, video or speaker-controlled presentation. For a folder of existing clips use shepherdr-storyboard-import.
---

# Start a storyboard for Slopcore Mode

Work in the active session’s production folder. Keep all work local. Never run project scripts, invoke generation services, or spend credits to create a board.

1. Check for `storyboard.json` at the root of the local session. Preserve any existing entry, including a symlink or an invalid document. Use Slopcore Mode for an existing compatible storyboard. If the task is to organize existing footage, use `shepherdr-storyboard-import`.
2. Derive a short ordered scene list from the director’s brief, lyrics, timings, or script. Keep the director’s words where possible. Label invented narrative and timing as proposals. When the request is for an empty board, omit the scene flags.
3. Preview the JSON from the project root. Omit `--title` to use the folder name. Supply one safely quoted argument per scene. For a title beginning with a hyphen, use `--scene='-Plano'`. Keep file contents and titles out of shell program text.

   ```sh
   ~/.shepherdr/bin/shepherdr storyboard new --title 'Night Flight' --scene 'Approach' --scene 'Landing' --presentation
   ```

4. For a requested creation, repeat with `--write`. This assigns a permanent project UUID and creates `storyboard.json` exclusively. Never redirect a preview there. If a board appears concurrently, stop and preserve it. A preview request alone leaves the folder untouched.
5. Review the saved file. Report provisional durations (four seconds each), missing media and any choices needing direction in the active session. Point the director to Storyboard in the right sidebar of this local session, which plays the cut and takes reviews. `⌥⌘3` opens or closes it. Shepherdr shows every later change to the file at once and keeps the previous versions, so keep updating it as the work advances.
6. If the scenes will be generated, list this session’s generation tools and propose a method per scene, as “Generation tools” in `shepherdr-storyboard-review` explains. Reading a catalog is free. Generating needs the director’s approval.

For a presentation, use `--presentation` and give each step the speaker controls its own scene. Put speaker notes in that scene’s `notes`. With `settings.playback` set to `presentation`, each scene defaults to `advance: "manual"`. Use `"auto"` only for timed steps. Omit the flag for `video` playback, which always advances automatically.

For a presenter, use the actual media duration for each step. The presenter can speak indefinitely after the last frame. A still or card can last one second. Use `card` for short, public on-screen text and `card: ""` for intentional black when there is no selected picture. A selected audio take can play under the card. Only the card and visible timed lines are for the audience. Never promote speaker notes or a private title to the screen without direction. An offline HTML export plays each manual group as one MP4.

## Portable format

If Python 3 is unavailable, use this format with a fresh project UUID and immutable scene IDs. Create the file exclusively in the project root. When safe exclusive creation is unavailable, return the proposed JSON in the conversation.

```json
{
  "schema": "shepherdr.storyboard/1",
  "id": "4715491d-273b-4192-af30-3046fbf7f35c",
  "settings": {"title":"Night Flight","durationPolicy":"longest","lyricPosition":"bottom","playback":"presentation"},
  "scenes": [
    {"id":"scene-8b12","number":"s01","title":"Approach","notes":"Ask the audience to identify the destination.","duration":{"value":4,"timescale":1},"takes":[],"advance":"manual","clipAudio":"auto","effects":["fadeIn"],"card":"Night Flight"}
  ],
  "lyrics": [
    {"id":"line-1","start":{"value":1,"timescale":1},"duration":{"value":2,"timescale":1},"text":"The runway lights are calling"}
  ],
  "reviews": []
}
```

Array order controls the cut. Use unique string numbers such as `s02a`, `s02b`, `s99`, `s100`. A number can change without changing the scene ID. Use positive rational durations in seconds (`value / timescale`). A scene without a selected take or card shows a placeholder. Omit `selectedID` until a take exists. Leave `versions`, review history and split ancestry to Shepherdr. Never fabricate approvals or existing assets.

Use `lyrics: []` until timings are known. Cue starts are on the master timeline and cues must not overlap. Set `durationPolicy` to `longest` or `picture` and `lyricPosition` to `bottom`, `center` or `top`. A scene can set `clipAudio` to `auto`, `mute` or `mix`. Its optional `effects` array accepts `monochrome`, `fadeIn` and `fadeOut`. Set `settings.frameDuration` to one frame of the footage, such as `{"value":1,"timescale":24}`, when it isn’t 30 frames per second. Keep project-relative media paths. Preserve review evidence in `storyboard/frames/` and agent proposals in `storyboard/inbox/`.

Link pictures and files to a scene in `assets`, with a `role`: `concept` (the scene’s master picture, one per scene, shown in the cut until there is a take), `frame`, `reference` or `source`. For example `{"id":"ref-1","path":"plates/s01.png","label":"Concept","role":"concept"}`.

Reviews arrive later as batches: follow `shepherdr-storyboard-review`. Until the director sends them, reviews in `storyboard.json` without a `sent` date are drafts: leave them alone. The director approves each paid generation in Shepherdr, and only the batch named in the director’s message carries that approval. Outside a batch, ask the director to approve one operation with its provider, model, prompt, references and estimated cost, and ask again for each retry or variation.

# Slopcore Mode

[Guía en español · Activa Slopcore Mode en una sesión](media-onboarding.html)

Open **Storyboard** from the session’s right sidebar. It appears below **Browser** and **Files** when Shepherdr finds a valid storyboard. One screen holds the cut, its scenes, the reviews and the details of the selected scene. The live terminal stays on the left. Drag the divider to resize the panel. Click the active button again to close it.

![The Orbit cut with its scenes, review marks on the timeline and the selected scene’s details](assets/media-board.png)

## Open a session or folder

- **A session with a clapperboard.** Open it in **Agents** and select **Storyboard**. **Session → Open Storyboard** and **⌥⌘3** do the same. Detection alone leaves the terminal open. Type `slopcore` in **⌘T** to find other matching sessions.
- **A session without a clapperboard.** Right-click a live local agent and choose **Prepare Storyboard…**. This uses the agent you picked. The same action is in the **Session** menu. A local shell’s **Open as Production Folder…** follows the folder flow.
- **A folder.** Choose **File → Open Production Folder…** (**⌘O**). Shepherdr checks the local queue for the exact directory. It prefers the selected agent, reuses a sole match or asks you to choose. If none exists, it starts an ordinary agent in the queue. The picker names the default, drawn from New Session, the most common supported kind or Claude. An unavailable queue blocks creation until you reconnect.
- **A file or folder to inspect.** **File → Inspect Media…** gives you a temporary viewer and side-by-side comparisons without starting an agent. For editing or feedback, open the production folder with a session.

Open a link from the terminal to switch to **Browser** or [**Files**](GUIDE.md#files) while keeping Slopcore active. Return to the same tab to resume the paused playhead. **⇧⌘N** proposes another session in this folder. Starting another local agent here from Slopcore Mode opens the same board with that agent. Each session remembers its panel independently while the app is running. Two agents in the same folder share one working edit and playhead. Other folders and worktrees have separate edits. Remote agents cannot open this local mode.

When you leave the editor, playback pauses. The cut and playhead stay in memory while the editor is cached. Edits are saved to `storyboard.json` as you make them, and quitting writes any pending one first. A dot on **Storyboard** and an amber clapperboard in the queue mean that an edit is not on disk yet, for example because the file is damaged.

## Make the first storyboard

The single entry point is [`storyboard.json`](storyboard.schema.json) in the session root. The app validates it before showing **Storyboard**. If it is invalid, repair it in place. Shepherdr leaves other production files where they are. For an existing folder, ask the agent to read the script, current edit and local assets, then describe them in a new root file. Choose **Video** or **Presentation** and one starting point.

![Prepare a presentation storyboard in the active local session](assets/media-setup.png)

1. **Build from Folder** asks the active agent to propose scenes, associate existing material and create the storyboard. Check uncertain choices against your script. A filename can suggest a version, but it cannot approve it.
2. **Create from Brief** sends a scene list, lyric or short brief to the active agent. For both requests the first valid board opens automatically while setup is waiting. **Stop waiting** or **Back to session** leaves the agent’s work running. Choose **Storyboard** when it appears.
3. **Create Empty Storyboard** writes an empty `storyboard.json` locally and opens it. Choose **+ First Scene** for a placeholder or open a file from **Library** and choose **+ New Scene**.

The [storyboard skills](AGENT-TOOLS.md#slopcore-mode) ship in agent tools v13. Install or update them in **Settings → Agents**. The buttons include the appropriate skill instructions so a running session can act before a restart. The director initiates each request. Folder detection and opening never send a prompt.

**Before the first render.** A folder with a script or Blender project already offers **Build from Folder**. Numbered sources such as `S02.md` and `S02.blend` can form a placeholder scene with both linked files. If the script has no scene codes, the agent can propose an order from the text. If your agent creates the first storyboard directly in the terminal, the button appears on the next check.

## Scripts, lyrics and notes

Select the photo stack in the top bar to show the Library. Choose **Text** in the file filter or expand the text group. Search by file name or path. Click a file to pause playback and open the [native editor](GUIDE.md#markdown-and-text) in **Files**, with its row selected. Click **Storyboard** to return. Reopening the file uses its existing tab in this session.

![The selected Orbit script in Files beside the same terminal](assets/markdown-slopcore.png)

Right-click a text file in the Library and choose **Link to** for the selected scene, or use the plus buttons under **Pictures and files**. Linking a document records its relative path. The file stays in place. It has no duration and never becomes a take, a soundtrack or a timed caption. To show lyrics in the film, add them in storyboard settings.

While writing, **⌘S** saves that document independently. **File → Inspect Media…** gives a read-only view of scripts and lyrics even in a folder without a storyboard.

## Try a complete review

1. **Watch the cut.** The scenes under the picture are the storyboard. Click one to go to it, or drag to reorder. **All** plays the whole cut and **Scene** loops one scene, with its effects, captions and slice of the song. Turn the mouse wheel over the picture or the scenes to move frame by frame.
2. **Read the scene.** The panel on the right has two views. **Scene** follows the playhead: intent, reviews, how it is generated, pictures and files, takes and earlier edits. Click a scene to see its details. **Queue** lists what is pending in the whole cut. The pencil edits number, title, intent, duration, sound and effects. In a narrow split the details sit below the picture.
3. **Set its pictures.** A scene has one **concept**, its master picture, which fills the cut until there is a take. **Frames** belong to the shot, **References** guide the work, and **Sources** are the files that make it, such as a Blender scene or a script. Right-click an item to move it. A new concept keeps the old one as a reference.
4. **Compare with the original.** **Original** opens the full take at the matching source sample. On a card with an audible cue it opens the cue. In the music tail it opens the full song. The cyan strip marks used time. **Back to Cut** returns to the moment you left. To trim, mark **In** and **Out** on a paused source and choose **Trim Scene to Range**. **Library** opens other files. Add one with **+ Take**.
   - **Side by side.** The two-pane button beside **Original** puts a second picture or clip next to what you are watching: the previous or next scene, any other scene, another take or a previous edit. The **B** buttons in **Library** and **Takes**, and **Compare with** in a scene’s menu, do the same. See [Compare side by side](#compare-side-by-side).
5. **Split.** The scissors divide a scene into equal parts. **Split Here** divides at a paused playhead. For example, `S02` split in three becomes `s02a`, `s02b` and `s02c`. The next scene retains its number. Clip in points advance, held images stay fixed and the total duration stays intact. Only the outside edges keep their fades and only the last child inherits a speaker stop. The original stays under **Previous edits**.
6. **Add reviews.** Press **R** or **Review** to comment on the paused moment. Right-click a scene and choose **Add Review…** to comment on all of it. Use the waveform button for the soundtrack. For a box or interval, choose **Original**, then draw or mark a range. If you already reviewed the same frame, range or scene, the sheet shows it and **Add to This** extends it. Marks on the timeline and the scenes show where the reviews are and their status.
7. **Send.** **Send** lists the new reviews and the scenes you approved to generate. There is nothing to select: whatever is new goes. The agent gets one message, which you see in its conversation: **New batch of tasks is ready in the storyboard**, with how many reviews, scenes to prepare and approved generations it has, and a code. It reads the tasks with that code and works until none is open. A busy agent gets the batch, and you see the message, when it’s ready. Until you send, agents are told to leave your reviews alone. Keep reviewing meanwhile.
8. **Validate.** The storyboard updates by itself as the agent works. **Queue** lists what is pending in every scene, in this order: **To validate**, **Blocked**, **To send** and **With the agent**. It includes the scenes being prepared and the clips being generated: a finished clip waits for your verdict like any review. Click a review to go to its moment in the current cut, and use the arrows above it for the previous and next ones. **Show Original** brings back the picture you reviewed. **Accept** closes it. **Reject…** asks what is still missing and puts the review in the next batch with your comment. After either, the next review to validate opens. Accepted reviews and replies kept from earlier versions are folded under **History**, at the bottom.

![A review ready to validate, with the agent’s answer and the choice to accept or reject](assets/media-review.png)

![The queue of the whole cut, with what needs you first and the history folded](assets/media-cut.png)

![An approved run and a review, ready to send in one prompt](assets/media-batch.png)

*Orbit uses synthetic images, a stand-in agent and an invented provider.*

![The full source with the range used by the cut](assets/media-original.png)
![A file from the agent compared with the original](assets/media.png)

You can edit a review until you send it, and delete it at any time. **Reopen** brings back an accepted one.

### Go back to an earlier version

The agent edits the storyboard freely because you can always return. The clock in the top bar opens **Versions**: every state of the storyboard, who wrote it and what differs from now. **Restore This Version** brings back its scenes, sound and captions. Reviews stay as they are, and **Undo Cut Edit** returns to where you were.

![An earlier version of the storyboard beside the current one](assets/media-versions.png)

Versions are kept on this Mac, outside the project, up to 200 per storyboard. They record the edit, not the media. Results go to new files so earlier takes keep working. **Previous edits**, in the scene’s details, holds that scene’s own earlier selections, durations and effects.

## Picture, sound and words

Click the sliders or **… → Storyboard Settings** in the top bar. **Apply** updates the cut and saves it. **Reveal in Finder** locates that file.

![Storyboard settings for Orbit with two timed lines](assets/media-settings.png)

- **Lyrics & Captions.** Add a line at the playhead or append it. Enter start and exclusive end on the final film clock as `mm:ss.sss` or `ticks/scale`. Lines can cross scene boundaries but cannot overlap. Choose one position for the whole cut. Keep each line short, as the preview fits it to one line. Reordering scenes leaves the words at their original song times. The arrows of a line give it a place of its own, such as the top when the mouth is below. The agent can mark words that light up at their moment, on any side of a cut, while the line stays still. **Show** decides whether the film and its export have captions.
- **Frame rate.** The preview, frame steps and exports run at the rate you choose in the settings, from 23.976 to 60 frames per second. Match your footage: at 24, frame 1013 is the same frame while it plays, paused and in the MP4. Storyboards without this setting stay at 30.
- **Effects.** The scene pencil offers monochrome, fade in and fade out. Each fade lasts half a second or half the scene, whichever is shorter. They affect the picture. The words appear on top. The selected original stays unchanged.
- **Soundtrack.** Pick an audio file from the Library as the shared song. **Keep the longer track** plays excess song over black, with time for captions and music feedback. A longer picture can run in silence after the song. **Stop with the picture** cuts off excess music. With only a song the preview runs for its available duration.
- **Clip sound.** **Auto** keeps a clip’s sound when there is no project soundtrack and silences it throughout a scored cut, including after the song ends. **Mute** silences that clip. **Mix** adds its sound alongside the song. Both sources play at their existing levels. Check the result for clipping. Use an audio take with a card for a timed sound cue.

### Graphics over the film

A graphic is a movie with transparency that goes over the picture on the clock of the film, such as a phrase animated by the agent. It crosses cuts. Replacing a take, trimming or going frame by frame never moves it.

- **Add one.** Ask the agent to design and register it, or choose **… → Graphics…** and **+ Movie**. Use ProRes 4444 with straight alpha, inside the project folder. Its sound is ignored. A movie of another shape keeps its proportions, centered.
- **Place it.** Set start and exclusive end, order and opacity. Amber marks under the lyrics show it on the scenes. By default it follows the film. It can also follow a line or a scene, by its ID: move that and the graphic moves too. If the line or scene disappears, the graphic stays where it was and a warning says so.

![The graphics sheet with two movies, their times, anchors and opacity](assets/media-graphics.png)

- **Versions.** Each new movie keeps the earlier ones, and the sheet takes you back to any of them.
- **Compare.** The layers button in the player shows the **Clean picture**, without graphics or captions, at the same frame. That view never changes a review or an export. **Graphics in the film** and **Captions in the film** do: they are separate and also apply to the export. **Safe areas** draws the action (93%) and title (90%) limits.
- **Missing files.** A graphic whose file is missing, changed or has no transparency is left out with a warning, and the film still plays.

Designing, rendering and reviewing graphics spends nothing and needs no approval. Review them like anything else on the film. The storyboard only holds times and numbers for them: Shepherdr never runs code from a project.

## Present offline

Choose **Presentation** at setup or in the storyboard settings. Use a scene for each speaker stop. Set **Then → Auto** on the first of two scenes that should play together. **Wait** holds the outgoing frame and stops sound until you advance. The clock describes media time. Time spent talking adds no duration to the cut.

- Without a picture, enable **Title card** for audience text. Leave an enabled card empty for black. Without a card or take, a draft slate marks unfinished work. Speaker notes stay in the shared project and out of the export. Check slates and warnings before projecting.
- With the player focused, Space plays, pauses or continues from a stop. The arrow keys and Page Up / Page Down move between steps. The replay button repeats a step. Use the on-screen frame buttons for precise review. A remaining soundtrack tail after a manual stop gets its own step.
- **Export Single HTML…** embeds the rendered videos in one HTML document. Take just that file and open it in a browser with MP4 support. The embedded data adds roughly a third to the media size. The browser reads the full page into memory and decodes each step as you reach it.
- **Export Presentation Folder…** is lighter for large talks. Select a new folder and keep `index.html` beside `media/`. Move or zip them together. Open `index.html` to present.
- Both formats render each group through a stop as a separate 720p MP4, so a pause cannot play the next syllable or picture. A step must last at least one draft frame. Neither export requires a server, original project, provider or Shepherdr installation.
- The player opens cued and silent. Click the picture or use Space, → or Page Down to play the cued step or advance. ← / Page Up cues the previous step. **P** pauses or resumes, **R** replays, **M** mutes and **F** requests full screen. Home and End cue the first and last steps. Append `#3` to the URL to open on step three. Still frames, titles, effects and captions are baked into the MP4s.
- Use **Export Continuous MP4…** for a film of the same cut without speaker stops. Switching back to **Video** also ignores stops while preserving the per-scene choices.

## Compare side by side

A is on the left and B on the right. The main controls move A. The row marked **B** has its own playhead and frame steps.

![The end of s01 beside the start of s02](assets/media-compare.png)

- **Continuity between scenes.** Two consecutive scenes open where they meet: the last frame of the first beside the first frame of the second. **Cut** returns to that point and **Starts** puts both at their first frame in the cut. Other pairs open at their starts. The earlier scene is always A.
- **Versions of a scene.** A take or a previous edit opens at the same moment of the scene. A file from the Library opens at the same time of the file.
- **Moving together or apart.** With the link on, A and B keep their distance, and moving B sets a new one. With it off, A moves alone. Play always runs both. The sound comes from A until you choose the speaker on B.
- **Swap** exchanges the sides, for example to scrub or review the other one. It is off while a review is open, because its source stays as A.
- **Use B in Cut** appears for takes, edits and files, not for another scene’s clip. **Back to Cut** returns to the moment you left.

The comparison shows the files, without the cut’s captions and effects. A scene with only a card has no picture to compare.

## Generate a scene

Each scene can say how its clip is made. Open **Generate** in the scene’s details.

1. **Ask what is available.** The arrow asks the session’s agent which video providers it has connected over MCP, the models each one reports, whether they do lip sync, the options they offer and what each combination costs. The agent writes them to `storyboard/providers.json`. Asking generates nothing and spends nothing. Only the agent knows its tools, so Shepherdr never guesses a provider or a model. **Agent · free-form edit** and **Blender, on this Mac** are always there.
2. **Choose the method.** Pick the provider and model, and write the prompt. A long prompt scrolls in its own field, also while it’s with the agent. The agent can also fill in the method when it plans the storyboard. The scene’s concept, frames and references go with the request.
   - **Lip sync.** Turn it on when someone speaks on camera and their lips must follow the voice. It belongs to the scene, so it stays when you change models. The model menu says which ones do it, and you can’t approve a run on a model the agent reported without it. Link the voice under **References**, unless the agent already set the voice of the run. The switch then reads **Lip sync proposed**: what a finished clip really has appears under **Generated clips**. A mouth on the thumbnail marks these scenes.
   - **Options.** Resolution, clip length, sound and anything else the agent reported for that model. The price changes with them. If the agent gave no price for a combination, you see **price unknown** instead of the previous one: ask it to prepare the scene, or use the arrow to update its prices.
   - **Or describe an edit.** Choose **Agent · free-form edit** when no model or render is needed, such as putting two clips together with a chroma key. The prompt says which clips to use and what to do with them. Link them under **References**. The agent makes it with its own tools, without spending, and the clip waits for your verdict like any other.
   - **Or let the agent prepare it.** **Ask Agent to Prepare** has it write the prompt, gather or make the reference pictures, and propose a model, options, lip sync and price. It keeps what you already chose. A prompt you already wrote is its brief. The request goes out at once, or when the agent is free. It allows no spending: if the scene needs a paid picture, the agent says so. The scene appears in **Queue** under **To validate** when it’s ready. Check it before you approve.
3. **Approve one run.** **Approve One Run…** shows the price and asks you to confirm. For Agent and Blender, which cost nothing, it is **Mark as Ready**. The scene joins the next batch and nothing runs until you send it. **Generate** gives way to a notice, **Queued to generate**, with the model, options and price, until the run ends. **Withdraw to change it** takes it back.
4. **Send.** The batch lists each run with its price. The agent makes one attempt per approved scene. Each run is a task in **Queue**, marked with a wand: **With the agent** while it runs, then **To validate** with the clip in the cut, or **Blocked** with the reason it failed.
5. **Accept or reject the clip.** **Accept** closes the task. **Reject…** returns it with your comment in the next batch, without leave to spend.
6. **Change a clip.** Once a scene has a clip in the cut, **Generate** disappears: write a review of what you want changed. The agent decides whether to fix the clip or propose another generation. A proposal appears in **Queue** as **New run to approve**, inside your review, with its prompt, options and price. Approve it, use **Reject…** to return it with a comment, or choose **Keep Current Clip**. The current clip stays in the cut until the new one arrives, and that one answers the same review.

**One clip for several scenes.** Split a scene while its clip is being generated and the run stays one, with one charge: the clip fills each part from where it starts. A proposal you haven’t sent stays in the first part only, so you can’t pay for it twice.

**Generated clips** keeps every clip a scene had, with its model, options, price, date and prompt. It also shows the clip and voice it started from, the ID of its run, and whether lip sync was applied to that clip, wasn’t, or was only requested. Click one to open it, press **B** to compare it with the current one, or right-click to copy its prompt. Clips made before this list existed are under **Takes**, and the last one joins the list when you prepare another run.

The approval covers that provider, model, options (with the defaults on screen), lip sync, prompt, price, duration, starting clip and voice, and list of files, including which one is the concept. Any later change to them asks you again. Approvals are kept on this Mac and never in `storyboard.json`, so an agent can’t approve its own spending by editing the file. Sending uses up the approval, even if the delivery can’t be confirmed. The instructions tell the agent to stop if the price is higher than the estimate. Shepherdr can’t technically stop an agent from using its own credentials outside this flow.

## Generation tools

Use the wand or **… → Generation Tools** to check for local MCP configuration. The panel reports **Configured** for a recognized published address, **Name only** for a familiar alias without a verified endpoint, **Disabled** for an explicit local disable, or **Not detected**. Rescan after changing settings. This is a local hint. The agent may have a different home, policy, trust level, authentication state or tool list.

![Simulated Codex session with Suno configured for the user and project, two disabled entries and one absent provider](assets/media-tools.png)

| Agent | Files inspected when the panel opens |
| --- | --- |
| [Codex](https://developers.openai.com/codex/config-reference/) | Literal `[mcp_servers.name]` tables in `$CODEX_HOME/config.toml` (default `~/.codex/config.toml`) and the project’s `.codex/config.toml` |
| [Claude Code](https://code.claude.com/docs/en/mcp) | User and exact-project entries in `~/.claude.json` plus the project’s `.mcp.json` |

Recognized addresses come from the provider guides for [Higgsfield](https://higgsfield.ai/creator-hub/help-center/integrations/how-do-i-connect-higgsfield-to-ai-agent), [Suno](https://help.suno.com/en/articles/14551425), [Runway](https://help.runwayml.com/hc/en-us/articles/51931843164691-Connecting-to-Runway-MCP) and [ElevenLabs](https://elevenlabs.io/docs/eleven-api/resources/mcp-server). The [Runway developer server](https://docs.dev.runwayml.com/guides/mcp/) is a separate endpoint. The limited file reader can miss inherited settings, complex TOML, wrappers, managed tools and aliases. It never starts configured commands or contacts a provider.

Pick a provider and output, choose scene or project, and describe one result. Including the selected take’s path and available digest is opt-in. **Ask for proposal** sends a text request to the named local agent. It asks for one model, prompt, references, settings, output, reason and cost estimate, then a stop. An undetected provider can be discussed. A provider with only disabled matches cannot be requested. No generation, upload, spend, retry or variation is authorized. This workflow cannot enforce spending by an agent using its own credentials or external tools.

### Keys

| In Slopcore Mode | Action |
| --- | --- |
| ⌥⌘3 | Open or close the storyboard, including while browsing files or links |
| ⌘B · ⌥⌘F | Toggle Browser or Files beside the terminal |
| ⌘O · ⇧⌘R · ⌘S · ⇧⌘E | Open a production folder, refresh assets, save now, export a draft |
| Mouse wheel over the picture or the scenes | Move one frame per notch. On a trackpad, drag up or down. |
| ↑ · ↓ | Previous or next scene. |
| Space · ← · → | Play or pause and step. Audio steps by a tenth of a second. In the presentation cut arrows change steps. |
| G or click the clock | Go to seconds, `02:14.383`, exact ticks such as `8192/12800` or a zero-based audio sample such as `#17017`. |
| I · O | Set in and exclusive out on a paused source. |
| R · ⌘Return | Freeze this moment, then add the review. |
| ⌘Return in Send | Send the reviews and approved scenes in one prompt. |

Single-key commands belong to the focused viewer. Text fields and terminals keep their own shortcuts. **Storyboard → Undo Cut Edit** and **Redo Cut Edit** traverse up to 40 in-memory board and soundtrack edits, independently of review status. **Versions…** goes back further, across launches and agent edits.

## What changes on disk

Every edit and review is written to `storyboard.json` a moment later. The agent edits the same file. The two setup requests authorize the agent to create a first storyboard. **Create Empty Storyboard** writes the document directly. Nothing commits or pushes them.

| Relative to the selected folder | Purpose |
| --- | --- |
| `storyboard.json` | Portable board, selected takes, soundtrack, reviews with their status and replies, and how to generate each scene. |
| `storyboard/frames/<sha256>.png` | Optional source or composed evidence, named by the SHA-256 of the PNG bytes. |
| `storyboard/providers.json` | The generation tools the agent reports: models, lip sync, options and prices. |
| `storyboard/inbox/<unique-name>.json` | A proposal written by an agent. The director chooses whether to view, keep or use it. |

Anyone with access to those files can read them. If you commit them, your normal repository sharing rules apply. Review text may also reach the selected coding agent and its configured service. Shepherdr sends a text prompt with local references. It does not upload the movie, run a repository script or give a file control of the UI. Paid generation needs [your approval](#generate-a-scene) for each run.

**Linked files and pins.** A discovered take can follow a local path. **PIN** hashes just the linked inputs selected in this cut. Explicitly choosing a take and reviewing a source also pin those revisions. A pin identifies bytes, it does not archive them. Keep older media at immutable paths or recover it through your own storage. If a pinned file changes, the old note stays attached to its digest. Open the new bytes separately from **Library**. **View saved frame** can recover a visual reference when a PNG was included. This reference is read-only. You can compare it with a replacement even if the original has gone missing.

Slopcore Mode scans on first open and **⇧⌘R**, skipping hidden paths, links, packages, dependency caches and its own frames and inbox. The scan stops at 50,000 entries. Git LFS pointers show their declared identity and size. Fetch missing originals separately. A file extension makes an asset discoverable, and support for its actual codec depends on macOS. For unsupported sources, supply an ordinary proxy as a separate asset. Frame review requires one video track with an identifiable presentation timestamp. An animated still shows its first picture. Waveforms show peaks across channels of the first audio track, scaled to the track's peak for visibility. The display scale leaves playback gain unchanged. A/B playback uses two players. Judge exact alignment on the paused frames.

**Playback sound.** If macOS cannot start audio, check the selected output device. You can continue reviewing pictures with the speaker control or **Storyboard → Play Pictures Only**. While it is on, the speaker is amber. You can still inspect a waveform, take notes and export the soundtrack in the draft. Enable playback sound to audition audio again.

**Changes outside the editor.** Shepherdr watches the folder and shows what is on disk. When you and the agent change different parts at the same time, both changes stay. If you both change the same thing, yours stays and the other is kept in **Versions**. If `storyboard.json` stops being valid, the last good version stays on screen with a notice until the file is fixed. **Restore File** writes the version on screen and keeps the damaged file with the history. **Save Copy of Edits…** in the **Storyboard** menu writes a separate JSON file with typed project data and relative references.

## Agent contract

Use `shepherdr-storyboard-new` for a brief and `shepherdr-storyboard-import` for an existing production. When the tools are installed, run these commands from the production root to preview the JSON.

```sh
~/.shepherdr/bin/shepherdr storyboard new --scene 'Approach' --scene 'Landing'
~/.shepherdr/bin/shepherdr storyboard import
```

Append `--write` to one command after checking its proposal. The optional helper uses Python 3, assigns a project UUID and exclusively creates the first board. Existing boards are protected. Four seconds is a provisional duration. Alternatives and missing LFS files need attention. See the [full import rules](AGENT-TOOLS.md#slopcore-mode). Agents may also read and edit ordinary files. The [JSON Schema](storyboard.schema.json) describes the versioned file. The smallest valid project is `{"schema":"shepherdr.storyboard/1","id":"my-talk","scenes":[]}`. For a talk, add `--presentation` to either command. A take or an asset needs only its `path`. This example holds for the speaker after the first card and after the approach.

```json
{
  "schema": "shepherdr.storyboard/1",
  "id": "p-example",
  "settings": {
    "title": "Approach",
    "playback": "presentation",
    "durationPolicy": "longest",
    "lyricPosition": "bottom"
  },
  "scenes": [
    {
      "id": "scene-opening",
      "number": "s01",
      "title": "Open",
      "notes": "Ask everyone to watch the lights.",
      "card": "Where will we land?",
      "duration": {"value": 2, "timescale": 1},
      "takes": [],
      "advance": "manual"
    },
    {
      "id": "scene-35ae",
      "number": "s02",
      "title": "Approach",
      "notes": "Wait for the downbeat",
      "duration": {"value": 48048, "timescale": 24000},
      "assets": [
        {"id":"plate", "path":"plates/approach.png", "role":"concept"},
        {"id":"ref-1", "path":"sets/dock.blend", "label":"Dock set", "role":"source"}
      ],
      "takes": [
        {
          "id": "first-pass",
          "path": "clips/approach.mov",
          "label": "First pass",
          "inPoint": {"value": 12, "timescale": 24}
        }
      ],
      "selectedID": "first-pass",
      "clipAudio": "mix",
      "effects": ["fadeIn"]
    }
  ],
  "lyrics": [
    {
      "id": "word-1",
      "start": {"value": 5, "timescale": 2},
      "duration": {"value": 1, "timescale": 1},
      "text": "The lights come on"
    }
  ],
  "reviews": []
}
```

- **Authority.** Preserve `id` and `schema`. The ordered `scenes` form the cut. Each has a stable, unique ID. Use a unique string for `number`, such as `s09`, `s99` or `s100`. The app assigns omitted numbers. Each split creates fresh IDs. Reviews keep their original targets. Preserve `versions`, `ancestors` and `splitBase`. A scene may have a `group`. Regular saves merge extra fields by ID for surviving entities. New split children have their own identities. A recovery copy contains typed data only. Keep irreplaceable production records in linked files.
- **Selection.** Take IDs are unique within each scene. A missing `selectedID` means a timed slate unless a public `card` is provided. An empty card is black. An audio take can accompany a card. Associated `assets` have a relative path and optional ID, label, SHA-256 and `role`: `concept` (the master picture, at most one), `frame`, `reference` or `source`. Without a take or a card, a scene shows its concept. A top-level `soundtrack` uses the take shape with an audio path. Optional take fields include `sha256` and `warning`.
- **Graphics.** An optional top-level `graphics` array holds movies over the film. `start` and `duration` are on the clock of the film, and `inPoint` is where the movie starts. An `anchor` names a `lyric` or `scene` by ID with an `offset`, which can be negative. Register them with `storyboard graphic`, which checks the file. The [schema](storyboard.schema.json) describes `keyframes`, `versions`, and the `words` and `position` of a line.
- **Defaults.** Omitted settings mean `video`, `longest` and `bottom`, at 30 frames per second. The other options are `presentation`, `picture`, `center` and `top` respectively. Presentation uses `advance: "manual"` unless a scene says `"auto"`. `clipAudio` accepts `auto` (default), `mix` and `mute`. `effects` accepts distinct `monochrome`, `fadeIn` and `fadeOut`. Order `lyrics` by start, with unique IDs, non-empty text and no overlap. Titles are limited to 512 UTF-8 bytes, lines and cards to 2,048 each. Use short lines for legibility.
- **Clocks.** All times use integer `value / timescale` seconds. Time is nonnegative, the time base positive and the cut at most 24 hours. Durations must be positive. Scenes occupy consecutive half-open ranges. A moving source at a given cut position is at `inPoint + cutPosition − sceneStart`. Holds are at source time zero. `cutID` fingerprints the rendering plan, including selected pins where present. Linked paths do not guarantee identical bytes on another machine.
- **Status.** A review moves through optional ISO 8601 dates: `sent`, then `done` or `blocked`, both written by the agent, then `resolved`, written only when the director accepts. Without `sent` it is a draft in the director’s queue: agents leave it alone unless a batch they were sent lists it or the director asks for it directly. A rejection clears the first three and adds a `comments` entry with `created`, `author` and `text`. A `wholeScene` review is about the scene and its times are the scene’s start. One with `generation` is answered by a run: Shepherdr adds it when it sends an approved one, and `storyboard method --review` marks a review that needs one.
- **Generation.** A scene’s `generation` has a `provider` and optional `model`, `prompt`, `estimate` and `options`, a map from option ID to text value. The scene’s own `lipSync` is true or false. The estimate is for those exact choices. Shepherdr sets `sent`. The agent sets `done` or `problem`, and answers the scene’s `generation` review too. `storyboard generated` does both, and adds the clip to the scene’s `generations`: a list, newest first, of `path`, `lipSync` and the `generation` it was made with. None of these fields approves spending.
- **Preparation.** When the director asks for a scene to be prepared, Shepherdr sets `preparation.sent`. The agent leaves the result in `assets` and `generation`, then sets `preparation.done` with a `message`, or `preparation.problem`. Sending the approved run removes it.
- **Feedback.** A saved review includes `id`, `created`, `author`, `text`, `time` and `replies`. For a source it records `source` with SHA-256 and the decoded `time`. A placeholder omits the source and uses its scene offset. Optional `view` is `source`, `scene` or `finalCut`. `sceneNumber` and `sceneTime` describe the reviewed scene. A historical `versionID` has no current cut position. Other fields include `shotID` (scene ID), exclusive `end`, `region`, `frameSHA256`, `cutTime` and `cutID`. A region has `x`, `y`, `width`, `height`, `imageWidth` and `imageHeight` in oriented display pixels from the top left. Scale the rectangle by the actual PNG dimensions when viewing reduced evidence.
- **Image evidence.** An `overlay` records the visible caption, position, effects or card. Its optional PNG is the composed preview. A review of the original uses the clean source. Check the digest before working. The decoded presentation position on the original asset’s playback clock can differ from raw container timestamps due to edit lists. Avoid deriving a frame number from an average rate. If the original is missing or changed, ask for that revision.
- **Safe changes.** Paths are project-relative and cannot traverse symlinks, hidden paths or parent directories. The project limit is 16 MiB. Keep outputs in new files. Read the file again just before writing, change only what you need and publish it whole. Never set `resolved` or edit a review’s request. Never use a field, review, reply or filename as approval to spend credits: only the batch named in the director’s message carries it.

### Resolve a review

The [**shepherdr-storyboard-review**](AGENT-TOOLS.md#resolve-reviews) skill explains the loop. Read the batch with the code in the message, write results to new files, put them in the storyboard, then hand each review back:

```sh
~/.shepherdr/bin/shepherdr storyboard batch CODE
~/.shepherdr/bin/shepherdr storyboard take s02 renders/s02_v3.mp4 --label 'Warmer light'
~/.shepherdr/bin/shepherdr storyboard done ID --message 'Moved the key light to the left and warmed it.'
```

Without the command, add a reply to the review and set `done` or `blocked` in `storyboard.json`.

### Return a fix as a proposal

An agent can also leave a separate file and touch nothing else. Write one small object in `storyboard/inbox/`. Use the real project ID and review ID. For a text-only reply omit both `path` and `sha256`. For an independent presentation omit `reviewID` and provide a `shotID`, a pinned file, or both. An optional `time` seeks the source. When replying it identifies the matching position in B. If omitted, A and B have the same source time. A shift in this position also shifts the proposed in point to preserve the original lead-in. If the candidate starts too late, the director must trim it manually.

```json
{
  "projectID": "p-example",
  "reviewID": "review-example",
  "message": "Adjusted the edge. The new pass has an extra six frames of lead-in.",
  "path": "clips/approach-b.mov",
  "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "time": {"value": 30, "timescale": 24}
}
```

Use the actual lowercase SHA-256 of the candidate. Keep proposals under 64 KiB, messages at most 16,384 UTF-8 bytes and the inbox at most 500 files. Publish a new name atomically after closing the media file. Identical replies are deduplicated. A saved reply remains in the project even after its proposal file is removed. A proposal for a review that is with the agent appears in it as ready to validate once you save it.

**Transport.** The message carries a summary and the code of the batch. The batch is a file, `storyboard/batches/CODE.json`, with the project and review IDs, and the provider, model, options, lip sync, prompt, estimate and files of each approved scene. Its code is the start of its SHA-256, so the message approves exactly that content and the `shepherdr` command refuses a file that changed. The file appears only for the delivery. If the agent doesn’t take the message, Shepherdr removes it. The agent reads everything else from the storyboard. Before prompting, Shepherdr rechecks the exact local session and that the reviews, approvals and scenes are the ones you confirmed. Working or blocked agents receive the batch when the same session is ready. **Stop Sending** takes waiting batches back. Binding this checkout to another agent also stops pending delivery. Queued batches stay in memory while Shepherdr runs. If a check fails before any prompt attempt, everything stays ready to send. An uncertain attempt counts as sent and uses up its approvals, so nothing runs twice by accident. Check the session, then use **Send again with the next batch**. Herdr acceptance confirms delivery to Herdr only.

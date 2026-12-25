# Verification

## Graphics over the film (unreleased)

Validated on 2026-12-25 on macOS 26.6 with synthetic Orbit media, ProRes 4444 movies made by the tests and by `ffmpeg`, and an invented provider.

- **A phrase across a cut at 24 fps.** A graphic runs from frame 1013 up to 1106 over a cut at 1040. Tests read every frame from the preview, the paused picture and the exported MP4. They step one by one, jump back to 1039 and replace the take in the middle. Each frame shows the same moment of the graphic.
- **Frame rates.** The same check passed at 23.976, 24, 25, 29.97, 30, 50 and 60 fps.
- **Transparency and color.** Tests check straight alpha, order, opacity, keyframes and a movie of another shape. A midtone keeps its level with and without captions. Before, captions or effects brightened it. A movie from `ffmpeg` without an alpha mode tag also mixed correctly.
- **Files.** A missing, changed, opaque or too short movie leaves the rest of the film playing, with a warning.
- **Anchors.** A graphic moved with its line and its scene, including back with **Undo**. Without them it stayed in place with a warning, also when the change came from the agent.
- **Words.** A word lit up only at its moment, and the pixels of the rest of the line stayed the same on both sides of a cut.
- **One run for two scenes.** A 7-second scene split at [9,74) and [74,159) kept one process, its inputs and its history. One report filled both parts from the right frame. A storyboard from before clips had their own list kept its last run when another was prepared.
- **Agent command.** `Tests/AgentTools/test.sh` checks each new command, the files it rejects, and that registering a graphic changes nothing else in the storyboard.
- **Layouts.** Rendered the player with a graphic and a lit word, the clean picture, the graphics sheet, the settings, the safe areas and a proposal with a base clip and voice.
- **Not checked by hand:** clicks in the real app, continuous playback watched by a person, an agent designing a graphic by itself, and a paid run.

## Lip sync and generation options

Validated on 2026-12-24 on macOS 26.6 with synthetic Orbit media and an invented provider.

- **Prices.** Tests check that a price shows only for the choices it covers. Any other combination has no price, never the previous one.
- **Approvals.** Changing lip sync or an option withdrew the approval. A scene that needs lip sync couldn’t be approved on a model reported without it. The batch carried both choices.
- **Agent command.** `Tests/AgentTools/test.sh` checks `method --option` and `--lip-sync`, that a change clears the old price, and that `providers` rejects a price for an option the model lacks.
- **Long prompts.** With the pointer on the prompt, wheel events scrolled its text and left the panel still, both while editing and while read-only. In the old field the same events moved the panel.
- **Unsent reviews.** The command tests check that `reviews --all` leaves them out, and that `done` and `blocked` refuse them without changing the file. How a real agent follows the new instructions hasn’t been observed.
- **Batch message.** An isolated Claude Code 2.1.358, without a model, showed a multi-line prompt in full once sent. While typed it folds as pasted text.
- **Batches as files.** Tests check that the message carries no request, only a summary and the code, that a changed file is refused, that the file disappears if the agent was busy, and that a finished, returned or deleted task reads as closed.
- **Clips as tasks.** With a simulated agent, an approved run appeared once in the queue, came back to validate through `storyboard generated`, and returned with a comment and no leave to spend. Another approval continued the same task. A scene with a clip hid **Generate** until the agent proposed another run for a review, and each clip stayed listed with its terms.
- **Agent edits.** Tests check that a free-form edit can’t be marked ready without a description, needs no price, and becomes a task with that description. No real agent has made one yet.
- **Layouts.** Rendered the panel with options, with a model that has no lip sync, a free-form edit, a new run to approve, a queued scene, its generated clips and the batch sheet.
- **Not checked by hand:** clicks in the real app, a real agent reporting its models, and a paid run.

## Comparing side by side (unreleased)

Validated on 2026-12-24 on macOS 26.6 with synthetic Orbit media.

- **Frames.** Tests read the decoded time of both sides. Two consecutive scenes, each using part of a longer file, opened on the last and first frames of the parts in the cut. B stayed on its frame while A moved alone, and kept its distance once linked. Swapping kept both frames, and **Back to Cut** returned to the starting moment.
- **Layouts.** Rendered [two scenes](assets/media-compare.png), a clip beside a still, and the panel at 560 points with the Library open.
- **Not checked by hand:** clicks in the real app, and playing two large clips at once.

## Storyboard queue and prepared scenes (unreleased)

Validated on 2026-12-24 on macOS 26.6 with synthetic Orbit media and a simulated agent.

- **The jump to the previous scene.** The player shows the cut at 30 frames per second and rounds down. A review at the start of a scene that begins between two frames showed the last frame of the scene before. With three scenes of 1.01 seconds, a test opened reviews at the start of the second and third: the old code landed one scene early, the new code stays in the scene of the review.
- **Queue.** Tests cover the order, the arrows, the unfinished comment of a rejection, and that each verdict opens the next review to validate and returns to the queue after the last. They also check that choosing a scene closes the open review and shows the scene.
- **Preparing a scene.** The simulated agent received one prompt that approves no spending. Its result appeared under **To validate** without an approval, and running it still needed one. `Tests/AgentTools/test.sh` checks that `storyboard prepared` answers only what the director asked for, once.
- **Layouts.** Rendered the [queue](assets/media-cut.png), an [open review above its scene](assets/media-review.png), a prepared scene and the panel at 560 points off screen.
- **Not checked by hand:** clicks in the real app, a real agent preparing a scene, and a paid provider.

## Keys with Shift, Option and Control (unreleased)

Validated on 2026-12-23 on macOS 26.6 with Herdr 0.9.5. Some shortcuts of Claude Code and Codex, such as Control-Return, did nothing in Shepherdr.

- **The cause.** The keys never left the app. Key events fed to the terminal view showed that SwiftTerm 1.10.1 sent nothing for Control with Return, Delete, ↑, ↓, `/`, `-` or a digit, nor for Option-↑ and Option-↓, or Home with any modifier. Shift-arrows, Control-← and Control-→, and Control with a letter did work, so it depended on the shortcut.
- **What programs expect.** In a scratch home with a Herdr server of its own, three stand-ins logged the bytes they read: one with Claude Code's keyboard modes (`ESC[>1u`, `ESC[>4;2m`), one with Codex's (`ESC[>7u`) and one with none. `herdr pane send-keys` gave the first two `ESC[13;5u` for Control-Return and the third `CR`.
- **Through Shepherdr.** Key events went through the app's own view, store and `herdr` connection to each stand-in. Control-Return, Control-Delete and Control-`/` arrived as Herdr encodes them for that mode; Shift-←, Option-↑, Control-↑ and Shift-Home arrived the same in all three. Shift-Return, Control-C and Return arrived as before.
- **Not checked by hand:** real Claude Code and Codex, which were not run. That they parse key reports comes from Codex 0.177.3's source and from the pattern in Claude Code 2.1.357's binary.

## Scrolling Codex where the pointer is (unreleased)

Validated on 2026-12-21 on macOS 26.6 with Herdr 0.9.5. A Codex session that had been working for a while wouldn't scroll in Shepherdr, and resizing the window didn't help.

- **The cause.** Shepherdr sent `terminal.scroll` without a cell, so Herdr gave a full-screen program that reads the mouse its wheel report at the top-left cell. Codex 0.177.3's source scrolls its transcript only when a wheel report falls inside it. Once a turn's output pushes the prompt off the top, Codex pins that prompt in the first row, outside the transcript, so every scroll from Shepherdr landed on it and did nothing. Real Codex was not run: a stand-in played its part, and Codex's code was read on GitHub.
- **Against a real Herdr,** in a scratch home with a server of its own, with a stand-in Codex that redraws in the alternate screen and reads the mouse. Before the change, every scroll reached it as `ESC[<64;1;1M`, whatever the line count. After it, Shepherdr's own store, view and `herdr` connection sent the wheel at the cell under a pointer (`ESC[<64;21;10M` for column 20, row 9). Without a pointer it went to the middle of the screen (`ESC[<65;55;18M` at 109×35, `ESC[<65;50;16M` at 99×31). That held attached, back within the rest delay, back after resting, and back at another size. In the normal screen, Herdr scrolled its history by the same seven lines with a cell and without one, and nothing reached the program.
- **What else was ruled out** in the same server, comparing the view with `herdr pane read --source visible` row by row. Leaving the session and coming back, within the rest delay or after resting, at the same size or another, with Herdr's own client attached at another size, and with emoji, wide and combining characters: every row matched. Repaints asked for while the view was out of the window were all made when it came back. Herdr sends no kitty images in session frames, and synchronized output never stayed frozen. Closing a control client and attaching another at once was never refused locally, 10 times out of 10.
- `swift test`: all tests passed, with new ones for the scroll command's cell, the store's cell and its default, and the view's cell under the pointer, including its margins.
- **Not checked by hand:** real Codex in the app, scrolling from the phone (it now turns at the middle of the screen), and the garbled screen on coming back, which didn't reproduce with the stand-in. If it shows again, comparing the screen with `herdr pane read <pane> --source visible` tells whether Herdr has the same paint.

## 0.11.0 release rehearsal

On 2026-12-21, tested the session tools with the changes through `11cfd77` on `main`, using an Apple Silicon Mac with macOS 26.6.2, Xcode 27 and Swift 6.4.

- **Automated checks.** SwiftPM passed 492 tests in Debug and again in Release (431 Core, 51 app and 10 terminal UI). The Xcode Mac scheme passed 152 overlapping tests. The CLI passed 28 checks each under sh and dash and the live test against a separate Herdr 0.9.5 server. The Swift-generated Android protocol fixture matched the checked-in file.
- **Preview colour.** For a synthetic red still, macOS assigned Composite NTSC to a paused frame (sRGB 228, 32, 0) and HDTV to the exported MP4 (253, 0, 0). Setting Rec. 709 on the composition gave (253, 0, 0) for both on this Mac. The macOS 15 CI job still measured (228, 33, 0) in the MP4. All three colour tags were missing on the temporary stills track. After tagging the track too, ffprobe reported BT.709 for primaries, transfer and matrix in both the MOV and MP4. AVFoundation decoded the intermediate, pause and export as (253, 0, 0) locally. The tests inspect the writer’s tags and compare the centre of matching paused and exported frames.
- **Session.** Mounted the session in an offscreen window with a test terminal and a temporary copy of Orbit. A pasted bookmark added twice left one entry. Hiding Resources, showing it again and narrowing the panel preserved the edited field in a local WebKit page. Switching among Browser, Files, Scenes and Preview retained the terminal connection, script and two staged reviews. The test agent received no prompts. The English and Spanish visual guide and all three entry paths in the Spanish walkthrough passed WebKit checks at 320, 360, 485, 740 and 1060 points.
- **Local packages.** Ran `bash scripts/package-release.sh v0.11.0` with signing settings unset in a clean source export. Checked the arm64 binary, version 0.11.0, local build 1, macOS 14.0 minimum, bundled resources and SHA-256 sums. Mounted the verified DMG read-only and compared the application with the extracted ZIP. They matched, both passed `codesign --verify --deep --strict`, and the DMG had the Applications link and current installation instructions. The extracted v12 kit created a two-step presentation in a scratch directory and refused a second write.
- **Scope.** These packages have ad hoc signatures for local tests. Developer ID signing, notarization, stapling and Gatekeeper assessment run in the [release workflow](RELEASING.md).

## Live storyboard and review validation (unreleased)

Checked on 2026-12-23 with synthetic Orbit media, a stand-in Herdr client and an invented provider.

- **Layouts.** Rendered the native views off screen: the [cut with its scenes and details](assets/media-board.png) at 1180 × 800, the [review list](assets/media-cut.png) at 980 × 700, and the panel at 560 points with the Library open. The narrow layout exposed a scene header wider than its column, now fixed. Also rendered a [review to validate](assets/media-review.png), the [comparison](assets/media.png), the [source](assets/media-original.png), the [batch](assets/media-batch.png), the sheet that shows an earlier review of the same scene, and [Versions](assets/media-versions.png).
- **Controller tests.** Autosave, an edit from outside while the director edits, a damaged file and its recovery, restoring a version, accepting, rejecting with a comment, extending an earlier review, and approvals that lapse when the terms change. One prompt per batch with a simulated recipient that delivers, fails after accepting, is cancelled or changes. An unconfirmed delivery uses up its approvals.
- **Command.** `Tests/AgentTools/test.sh` passed 29 checks each with sh, dash and bash. A Swift test runs the real helper against a board and reads the result back with the app’s model.
- **Not covered.** A physical mouse wheel or trackpad, dragging scenes, the context menus and the approval dialog in the real app. A live agent working through a batch. A real provider or a paid run.

## Session sidebar (unreleased)

Checked on 2026-12-21 in offscreen AppKit windows with isolated preferences, synthetic Orbit media and a test terminal.

- Opened [Resources alongside a page](assets/session-resources.png). Saved the page with the bookmark beside its address, clicked the filled bookmark again and verified that there was one entry. Pasted another HTTPS URL with a fragment and saved it without navigating or copying the open page’s title. Reopening the first resource reused the web tab.
- Checked the side-by-side layout and the compact list above the page at session widths of 520, 940, 1040 and 1320 points. Toggling the list kept the same WebKit view attached and preserved text entered in a web form. Tested the compact profile selector, the new tab button and the right sidebar button for hiding and reopening Browser.
- Verified that collecting a resource leaves a hidden list hidden and the selected tab in place. Restored the browser with the list both open and closed. An older mixed session kept its selected script in Files and its last HTML page in Browser.
- A valid local storyboard added [Scenes and Preview](assets/media-welcome.png) and a clapperboard in the queue. Opened Preview first, switched among all four panels and clicked each selected button to close it. The terminal connection, selected agent, web tabs, open script and review batch survived. No prompt was sent.
- Inspected session layouts from 520 to 1400 points wide. Tested [Files](assets/markdown-slopcore.png) at 750 and 340 points, including a tree over an open document. Clicks on the folder button reached a test callback in all three layouts. A missing local root disabled the action. Closing the narrow tree via its button or the shaded area preserved the selection.
- Checked both languages of the bundled guide and all three entry paths in the Spanish walkthrough in nonpersistent WebKit views at 320, 360, 485, 740 and 1060 points. Verified all 11 walkthrough image sizes, navigation and zoom.
- SwiftPM passed 485 tests each in Debug and Release. The hosted session test runs with the other main-window Markdown tests to isolate selection and undo state. Built the arm64 Release app with Xcode, verified its local signature and checked its bundled guide and agent kit v12.

On 2026-12-20, the macOS Xcode scheme passed 151 overlapping tests and the agent tools passed 28 checks each under sh and dash.

## Session panels and review batches (unreleased)

Checked on 2026-12-16 on macOS with synthetic Orbit media, a disposable home and isolated preferences. No production sessions or media were used.

- **Navigation.** Hosted the actual session in an offscreen AppKit window at 1216 × 780, 956 × 686 and 611 × 505 points. Switched from a live test terminal to [Scenes](assets/media-board.png), [Files](assets/markdown-slopcore.png), Browser and back. Counted terminal connections after the first interactive frame. The same terminal and the same agent stayed attached. Checked the inspector below the picture in a narrow split, the [original](assets/media-original.png) and the [two-take comparison](assets/media.png).
- **Files.** Checked lazy expansion, nested selection, symlink exclusion, old tab migration, HTML page and source routing, unsaved drafts, profile changes and session restoration. Inspected formatted and source Markdown, a [Python file](assets/session-code.png) with line numbers, an image, an MP4 and a WAV waveform. Narrowed the panel to 357 points with five tabs open and verified that the selected tab scrolled into view. Switched back to the preview and verified the pending batch was intact. Tested actual Swift token colours, saving, tab-specific undo and a simultaneous change on disk.
- **Review.** Staged a scene note and a [preview note](assets/media-review.png). Checked that [Preview](assets/media-cut.png) starts without an inspector and opens the review panel on the first note. Checked the [mixed batch](assets/media-batch.png) and its target. A simulated busy recipient received one ordered prompt when ready while Files was open. A note added after confirmation stayed in the next draft. Also exercised cancellation, an unavailable recipient, changed evidence, a failure after acceptance, large packets, and restoring an ordered draft without restoring permission to send.
- **Local transport.** Started a separate Herdr 0.9.5 server in a disposable home. Two inert terminal input recorders in the same project reported as Codex and Claude. Sent a two-note scene and preview batch through `MediaStudio`, `ClusterStore` and the real CLI to each recorder in turn. Checked one prompt per batch, no change to the other recorder, ordered IDs and exact Spanish text, a line break and emoji. The first run exposed decomposed accents in process arguments. Verified byte-for-byte JSON decoding after the fix. Stopped the test server. No live model processed the feedback.
- **Guide.** In a nonpersistent WKWebView, tested both languages of the bundled guide and all three routes in the Spanish walkthrough at 320, 360, 485, 740 and 1060 points. Checked shortcut rendering, all 11 image dimensions, zoom, split labels and horizontal overflow. Added the explicit UTF-8 declaration after WebKit misread the shortcut symbols.
- **Build.** Both `swift test` and `swift test -c release` passed 480 tests each (424 Core, 46 app, 10 terminal UI). The Xcode Mac scheme passed 151 overlapping tests. The command suite passed 28 checks in each of sh and dash. The standalone `Tests/AgentTools/herdr-live.sh` also passed against Herdr 0.9.5. Checked both architectures, the embedded guide, agent kit v11, the offline highlighter and its license in the locally signed Release app. Verified the bundle with `codesign --verify --deep --strict` before and after a local ZIP round trip.

## Native Markdown and text (unreleased)

On 2026-12-16, ran the macOS editor in an offscreen AppKit window with a synthetic script and temporary files. No live session or production files were used.

- **Build.** Both `swift test` and `swift test -c release` passed 471 tests each (423 Core, 38 app and 10 terminal UI). The Xcode Mac scheme passed 150 overlapping tests. The universal Release app passed `codesign --verify --deep --strict` with a local signature and includes the Markdown engine license.
- **Appearance.** Inspected the [session column](assets/markdown-editor.png) at 680 points and a compact 324-point layout. Checked heading size, emphasis, quotation, tasks, lyrics, a local link and the formatting controls. The tab uses TextKit 2 and has no web view.
- **Editing.** Applied bold, saved, undid and redid the change, then followed a relative link. Edited the other document and returned to check the first document’s selection and undo manager. Verified a source edit on disk. A literal LRC file kept its timestamps during search and replacement. Inspect mode used a read-only text view.
- **Navigation.** Verified jumps to repeated chorus headings across a 68-line script, skipping fenced and indented code. Repeated the eight editor tests five times.
- **Slopcore.** A separate smoke test used an isolated preferences domain, a temporary production and a stand-in Herdr client. Entered a checklist item in a session, opened the [linked script](assets/markdown-slopcore.png) in Slopcore, checked the same unsaved tab, saved and returned to the original scene. The bytes of `storyboard.json` stayed identical.
- **Agent edits.** Simulated an atomic replacement while reading and another with unsaved edits. Checked clean reload, conflict protection, save to a new path, rejection of late callbacks and recovery of a dirty tab in Overview. Verified that rewriting the same bytes did not block saving.
- **File boundaries.** Checked UTF-8 accents, emoji, a byte order mark, line endings, file mode, a missing file, symlinks, LFS pointers, binary input, the size limit and local image references. Confirmed a linked script stays out of playback and opening it leaves the scene definition unchanged.
- **Scope.** The automated window tests exercise the real editor and its session panel. A live agent, OS save dialogs and the interactive quit prompt were outside these checks.

## Slopcore Mode (unreleased)

Checked on 2026-12-15 with macOS 26.6.2 on Apple silicon and Xcode 27. The [Slopcore Mode guide](MEDIA.md) describes the workflow and [project format](storyboard.schema.json). The [Spanish walkthrough](media-onboarding.html) uses a synthetic production and simulated agents. No pilot assets are included in these docs.

- **Build and tests.** `swift test` and `swift test -c release` each passed 460 tests across Core (420), terminal UI (10) and the app’s storyboard and media controllers (30). The Xcode Mac scheme passed 145 overlapping tests. The Release app contains arm64 and x86_64 slices. Its local ad hoc signature passed `codesign --verify --deep --strict`. Compared the guide, agent kit v10 and presentation player in the Debug and Release bundles with their source files. Ran `TEST_SHELL=… sh Tests/AgentTools/test.sh` with sh, bash and dash, 28 passing tests each.
- **Session entry.** Hosted the native session header, queue, terminal and editor in hidden windows with a temporary home, simulated cluster and isolated terminal. Two sessions sharing a folder retained independent switches and used the selected recipient. Coverage includes stale, launching and remote agents, replacement panes and conversations, folder reuse, quick switcher filtering, external changes, concurrent first writes, competing saves and recovery copies.
- **Root file.** Checked that only a valid regular `storyboard.json` directly in the session root enables the switch. Unsupported nested manifests, symlinks, invalid JSON and duplicate identities have regression coverage. Checked the JSON Schema itself, both storyboard skills, the guide example, a generated board, Orbit and a local talk with a Draft 2020-12 validator. The app also checks identity relationships, file safety, reviewed revisions, rational times and non-overlapping lines.
- **Setup.** Without a board, the switch was absent. Selected **Presentation** and clicked **Create Empty Storyboard** in [setup](assets/media-setup.png). Verified that the first root document persisted the choice, opened with the same agent, and left **Inspect Media…** independent. Agent tests cover requests from a brief and from a folder, a script-only folder, two competing takes, linked references, provisional slots, LFS pointers, unsafe paths and refusal to overwrite.
- **Scene numbers.** A synthetic project with 101 numbered Blender sources, a script and two alternative clips exercised scene-code import. Splitting `s02` in three and splitting the middle part again kept the 404 s total. The family became `s02a` through `s02d`. The next label after `s100` and `s101` was `s102`.
- **Native review.** Checked a 1280 × 800 window and compact layouts down to 771 × 520. Entered from the [terminal](assets/media-welcome.png) into the [storyboard](assets/media-board.png). Paused the [cut](assets/media-cut.png) at 5.200 s, 0.700 s into S03. The [review](assets/media-review.png) identified the source frame at 8,704/12,800 s and the active agent. Opened the [full take](assets/media-original.png) at 0.680 s and returned to 5.200 s. Checked A/B review, a reply with shifted timing, version history, a split, a linked PNG and the active agent’s prompt in simulated sessions.
- **Composition.** Tested caption and fade pixels on paused frames and exported movies, an audio cue with a public card, an oversized card, a song longer and shorter than the picture, a silent trailing scene, a mixed cue, a muted clip and a comment after a reorder. A speaker stop at 255 ms seeks the player to that time and the paused review to the first in-step picture at 8/30 s. Exporting an arbitrary range of a master could include the outgoing frame. Per-step assembly at local zero fixed that regression.
- **Live pilot.** At the director’s request, an existing local agent adapted a presentation in its own project. Read the resulting 29-step storyboard, 11 caption cues and 16 discoverable media files. Verified pins and supporting references with no missing inputs or preview warnings. The film clock totals 90.797 s excluding the speaker. Against a local copy with a simulated recipient, cued all 29 steps in the native workspace and opened a review at each start. All 29 identified the correct scene and provided a frame. Fourteen mapped to a selected original and 24 had an overlay or card. The board digest stayed unchanged. No test feedback was sent to the pilot.
- **Offline presentation.** Exported a self-contained HTML and an HTML player beside numbered MP4s. Checked the first and last frames of each step. Extracted the 29 embedded MP4s locally, decoded all 2,727 frames and measured non-silent peaks in all 11 audio tracks with FFmpeg. The largest measured duration difference was under 12 µs. Opened both local exports in a muted nonpersistent WKWebView. Restricted file access to the HTML alone for the single-file check. All 29 videos decoded at 1280 × 720. Checked initial silence, final-frame hold, advance, pause, replay, previous, Home, End and controls at 392 points. Test fixtures also check no overwrite, stale inputs, speaker notes, titles and private path exclusion.
- **Generation proposals.** Opened [Tools](assets/media-tools.png) with isolated Codex configuration and verified the displayed user/project matches, disabled services and an absent service. A typed music brief reached the simulated local recipient with the expected scene, provider and `proposalOnly` authorization. No path was included with the reference checkbox off. Tests cover Claude Code settings, unknown aliases, links, disabled entries and secrets. No configured server was launched, credentials checked, file uploaded or paid generation attempted.
- **Guide.** Checked three routes in a nonpersistent WKWebView at 320, 360, 485, 740 and 1060 points. All nine images loaded without page overflow. Checked zoom, the split simulation, comment controls and the local Orbit path.
- **Earlier transport check, 2026-12-14.** Used a disposable home and Herdr 0.9.5 server on a separate socket. Ran real workspace creation, snapshots and prompts. Intercepted `agent start` to run input recorders reporting as `codex` and `claude`. Checked delivery and replies with these stand-ins. Stopped the server after the test.
- **Limits.** Checked audio sample positions, streams and encoded levels. These checks did not audition sound on presentation hardware, exercise live MCP credentials or test every browser. macOS can fail to start even muted audio with `kAudioQueueErr_CannotStart`. The speaker control allows picture-only review while preserving the original export soundtrack.

## START HERDR (unreleased)

Validated on 2026-12-15 on macOS 26.6.2 with Xcode 27 / Swift 6.4 and Herdr 0.9.5:

- `swift test`: **383 tests passed**, 6 of them new in `ServerStartTests`. They cover:
  - Starting `herdr server` when the status says it isn't running, and waiting until it does.
  - Leaving a running server alone.
  - Reporting a server that ends as it starts, with its exit status, and one that never answers.
  - The server's environment: no `HERDR_*` variable, Herdr's folder first in `PATH`, and `LANG` defaulting to `C.UTF-8`.
  - The launcher with real processes: a session of its own, and the exit status of a program that ended or was killed.
- **Against a real Herdr,** in a scratch home with no server, through `CLIHerdrClient.startLocalServer()` (see [Starting this Mac's server](HERDR-INTEGRATION.md#starting-this-macs-server)). The server answered within 0.3 seconds and served a snapshot. It kept running after the test process ended, as a session leader under launchd, on the scratch home's socket. A second start launched nothing. The default server was never touched, and the scratch one was stopped through its own socket.
- **Not checked by hand:** the button itself in the queue, the overview and a local session's page. The app built, but its window wasn't put on screen, so as not to take over the Mac in use.

## Browser profiles (unreleased)

Validated on 2026-12-01 on macOS 26.6.2 with Xcode 27 / Swift 6.4 and Herdr 0.9.5:

- `swift test`: **377 tests passed**, 10 of them new in `BrowserProfileTests`, and the 10 terminal UI tests. The new tests cover:
  - The first profile keeping WebKit's default store, each machine's default, a session's own choice, and Compass following This Mac.
  - Names kept apart, and removal sending machines, Compass and sessions back.
  - Saving, and dropping saved profiles WebKit can't use: an all-zero UUID, duplicates.
  - Data stores no profile uses, a session's choice surviving a Herdr restart, and session states saved before there were profiles.
- **End to end,** with a scratch copy of the app, with its own bundle ID, defaults and WebKit storage, in a scratch home against a Herdr 0.9.5 server of its own. Two stand-in Claude Code sessions each had a browser tab on a local page that prints its cookies. A hook kept the copy's windows below every other window, blocked activation, drove menus and clicks inside the app, and read each page's cookies through its JavaScript.
  - With one profile, no ◐ shows. A cookie set in a session's page went to the default store.
  - In **Settings → Browser**: **Add Profile**, then Default renamed to Work and the new profile to Personal, and This Mac set to Personal. The open session's tab moved at once: ◐ Personal at the left of the address, the line "Moved from the Work profile to Personal…", and the page loaded again without Work's cookie.
  - The second session, on This Mac too, opened in Personal and saw Personal's cookie. Choosing Work from its ◐ menu moved it to Work's cookie. The queue's **Browser Profile** submenu showed the choice and changed it.
  - After a relaunch, each session came back in its profile: the one following This Mac in Personal, the one with its own choice in Work.
  - A data store left on disk without its profile, as when a page still held it at removal, was deleted at the next launch, and the machine that used it fell back to the first profile.
- **Settings only manages profiles and each machine's default,** revised on 2026-12-03: Compass now chooses its own profile from its ◐, like a session, instead of in Settings. `swift test` passed again (377 tests). In the scratch copy, **Settings → Browser** showed only **Profiles** and **Default profile of each machine**: Personal said "default of This Mac", and the first profile showed a lock instead of a trash button.
- **WebKit's removal,** in a separate scratch app: a store made with `WKWebsiteDataStore(forIdentifier:)` kept its own cookie and refused removal while a page used it ("Data store is in use"). It was removed one second after the page and its configuration were released, with its folder and identifier gone.
- **Not checked by hand:**
  - The trash button and its confirmation. Synthetic clicks didn't reach those buttons, and SwiftUI doesn't show the dialog while the app isn't active, which the test copy never was. Removal's effects were checked through the unit tests and the clean-up at launch.
  - Compass's browser with a profile of its own (Compass wasn't set up in the scratch home), a tab letting go of its page under memory pressure, pages opened as windows, remote machines, and real sign-ins to GitHub or claude.ai.

## Shepherdr Remote for Android (unreleased)

Validated on 2026-11-20 on macOS 26 with JDK 21, Gradle 8.14.3 and AGP 8.13, against the Android 16 emulator (arm64):

- `./gradlew :app:testDebugUnitTest`: **25 tests passed**. `RemoteProtocolTest` encodes every client message and decodes every server message against `golden-protocol.txt`, which `Android/scripts/golden-protocol.sh` makes with the Mac's own `Sources/ShepherdrRemote`, and covers rows without lines or resources, search, frames, pairing and session links, fingerprints and tokens. `HerdTest` is the Mac's `HerdTests`, ported one by one.
- **End to end, in the emulator, against a stand-in relay:** a Swift program built on `Sources/ShepherdrRemote` with the relay's own stack (`NWListener`, TLS 1.3, `NWProtocolWebSocket`), a self-signed P-256 certificate from OpenSSL and a made-up queue. Paired by a launch extra with `10.0.2.2`; the phone pinned the certificate and the relay read `pair`. After a reinstall, the phone said `hello` with the token it kept. The queue showed groups, a project, the tree of a hold, pull requests with checks, machines and Compass. A session opened with its two panes as tabs, attached at the phone's size (62×47) and resized as the keyboard opened; typed keys reached the relay as bytes, swiping sent `scroll` requests, and the composer sent `prompt`. Compass showed its page and status. Herd mode started by a launch extra, and a prompt to an idle session scored +10 with its popup over the session.
- Found and fixed on the way: the terminal's `drawColor` painted over the session's bar, since a view inside Compose draws on a canvas that reaches beyond it; it now fills only its own rectangle.
- **Against the real app, on 2026-11-20:** Shepherdr 0.10.0 on the user's Mac, relay on directly at port 1337. The emulator paired with the link from **Copy Link**, with `10.0.2.2` put before the Mac's address, and showed the live queue with its real sessions, states and pull requests, and a shell's terminal from Herdr.
- **On a real phone, on 2026-11-21:** a Xiaomi 25078RA3EE with Android 16 (HyperOS) and Gboard, without a cable, since the user's Mac takes no USB devices. Over wireless debugging (`adb pair` with the phone's code, the pairing port found with `adb mdns services`), bundletool split the signed release bundle for that phone as Play would (base, arm64, Spanish and xhdpi, 4 MB) and installed it, once **Install via USB** was on in the developer options: Xiaomi refuses installs from a computer with `INSTALL_FAILED_USER_RESTRICTED` until then, cable or not. The Mac has no Tailscale, so `adb reverse tcp:1337 tcp:1337` carried the phone's connection to the relay as a local one. The pairing link from **Copy Link**, with `127.0.0.1` before the Mac's address and opened as a `shepherdr-remote://` link, paired the phone with Shepherdr 0.10.0, and the queue showed live. The user opened a Claude session on the phone and typed messages with Gboard; they reached the agent. While the phone drove that pane, the Mac let it go, as designed. In the emulator, keys typed on Gboard's own keyboard, rather than injected, reached a shell too.
- **Over Tailscale, away from the Mac's network, on 2026-11-21:** the same phone and Mac (Tailscale 1.104.7, the standalone `io.tailscale.ipn.macsys`), whose firewall blocks all incoming connections in stealth mode, so the relay ran **Through Tailscale Serve**. The phone paired again by scanning the QR code with the app's scanner, which put the Mac's tailnet address in the pairing. It still timed out, and the Mac saw no WireGuard handshake from the phone at all: Tailscale was in the phone's work profile and Shepherdr in the personal one, and Android's VPNs only carry their own profile's apps. The work account couldn't sign in to Tailscale in the personal profile, so the phone joined the tailnet there with an auth key (Settings → Accounts → ⋮ → **Use an auth key**). Shepherdr then connected through Serve, and kept the same connection when the phone left Wi-Fi for mobile data, through Tailscale's Madrid relay.
- Found on the way, on the Mac: Serve pointed at the relay's old local port after the relay restarted (`127.0.0.1:54324`, then `54325`), and Shepherdr didn't set it again, though it finds Tailscale's command line; `tailscale serve --bg --tcp 1337 tcp://127.0.0.1:<port>`, as Settings shows it, mended it. Connecting from the Mac to its own tailnet address proves nothing, as noted above: only the phone's handshake did.
- Not verified: dictation (the microphone was never allowed), the sounds and haptics, and links opening in the browser.

## Opening files from agents, the address field, New Session and the Herdr update offer (unreleased)

Validated on 2026-11-06 on macOS 26.6.2 with Xcode 27 / Swift 6.4 and Herdr 0.9.3:

- `swift test`: **340 tests passed**, and the 10 terminal UI tests. `sh Tests/AgentTools/test.sh` passed its 21 tests with sh, dash and bash.
  - `shepherdr open FILE` writes an `open` letter with the file's absolute path and a copy in `files/`. It refuses a missing file, a folder, other schemes and calls from outside Herdr.
  - `LetterTests` read the letter back. They refuse it without its one copy, or with a relative path.
  - `MailPlanner` opens the file itself for a letter from this Mac. From another machine it opens the copy, and asks first unless the machine is trusted.
  - `BrowserAddressTests` cover web addresses, `file://` links, with spaces as pasted, from `localhost` or with a section, and paths from `/` and `~`.
  - `HerdrReleaseTests` ask machines below 0.9.5 to update, and not those it can't read a version for.
- **The address field's `file://` bug.** `URL(string: "file:///…").host()` is nil, and the field dropped any address without a host, without a word.
- **Files in WebKit.** An earlier build rendered text and SVG files loaded with `loadFileURL` in a snapshot of an offscreen `WKWebView`. Supported text documents now open in the native editor.
- **End to end,** with a scratch copy of the app, with its own bundle ID and defaults, in a scratch home against a Herdr 0.9.3 server of its own, and a stand-in Claude Code in one pane:
  - `shepherdr open notes/plan.md` in that pane: Shepherdr collected the letter and kept its copy in the inbox. It opened the file itself in a tab of that session's browser, which came back after a relaunch.
  - The foot of the sidebar offered Herdr 0.9.5, saying that this Mac runs 0.9.3.
- **Not checked by hand:**
  - The page drawn in that tab: the scratch window was behind others, where WebKit doesn't draw.
  - Typing an address into the field.
  - The New Session sheet with its agent and first prompt, and a session started from it with an agent. The sheet opened in the scratch copy, but it couldn't be captured.
  - A file opened from another machine, and **HOW** in the Herdr offer.

## Herd mode in Shepherdr Remote (unreleased)

Validated on 2026-11-04 on macOS 26.6.2 with Xcode 27, Herdr 0.9.3 and the iOS 26 Simulator:

- `swift test` and `swift test -c release`: **350 tests passed**, 14 of them new in `HerdTests`. They cover the order of the sessions astray, a split pane counting for its session, and scoring only what you touched, with touches spent and expiring. They also cover answering (also when the agent is done at once), combos and their window, closing a finished session and one that needed you, and sessions joining the strays. The rest are winning with its time bonus, a stale session that still counts as astray, the ten-minute game over, the clock held, giving up, a game surviving a relaunch, and the table's ranks, ties and initials.
- **End to end, against Herdr:** a copy of the app's relay on `127.0.0.1` and a scratch Herdr server with six fake agents: two asking a question, one done, one idle and two working. A test client played the game as the phone does. `agent prompt` refused the agents with a question (`agent_blocked`), so the client attached their terminals and keyed `1`, which Herdr delivered. It prompted the done one and typed `exit` into the idle one, whose pane became a shell. The next snapshot scored all four in one go: answered 50 and 100 (×2), back to work 30 (×3), closed 400 (×4), then QUEUE CLEAR with 500 and a 300 time bonus, 1380 in all. An earlier run showed a session that finishes its turn joining the strays.
- **In the Simulator:** the title screen with the art, the score bar, the rules and the table; a game under way with its countdown, the pasture with working sheep and the dog, and the strays grouped as needing you, done and idle, live from the copy's queue; QUEUE CLEAR with its tally and the initials; GAME OVER with TIME UP and the initials. The end screens came from a game given by launch argument.
- The synthesizer's WAV, written to a file, read back as 16-bit mono at 22,050 Hz with the expected lengths.
- **Not checked:** anything on a real iPhone (the sounds, haptics, taps, the arrows for initials, the popups over a session, going back to the game after `exit`), the clock stopping while the phone can't reach the Mac (only `hold(for:)` is tested), and `/exit` with a real Claude Code. Nobody taps in a headless Simulator.

## Sessions carried through Herdr restarts (unreleased)

Validated on 2026-11-03 on macOS 26.6.2 with Xcode 27 / Swift 6.4 and Herdr 0.9.3:

- **The cause,** read over SSH without changing anything. A Linux machine running Herdr 0.9.2 rebooted.
  - Herdr brought all its workspaces back, and resumed the 33 Claude Code conversations it had recorded.
  - Shepherdr kept holds, priorities and tabs by terminal ID, and every terminal had a new one. So 30 seconds after the machine answered again, the holds were dropped as if their sessions had closed.
  - Two of the three Codex sessions had no conversation recorded. Codex's shared server was on.
  - Nothing starts Herdr there after a reboot.
- `swift test`: **337 tests passed**, and the 10 terminal UI tests.
  - `SessionRebindingTests` pair old terminals with new ones by conversation, then, only once none of the old terminals is left, by pane and workspace. They check that what two sessions share, or disagree on, pairs nothing.
  - Footprints outlast a relaunch, and wait for a machine that shows no sessions yet. Holds, the queue and groups, tabs, the last selection, visits and mail move to the new terminals.
  - State files bring holds back onto restored sessions, here and on other machines.
  - `RestartCheckTests` parse a machine's answer, and turn it into findings and fixes. The service script runs against stand-ins for `systemctl`, `loginctl` and `uname`: it writes the unit for the session with its `PATH` and `LANG`, enables it without starting it, and says when lingering needs `sudo`. It refuses a session name that isn't one.
  - `AgentToolsTests` write state files and read back the newest within a week. `DecodingTests` read `agent_session` from panes and agents.
- **Herdr restarts, end to end.** A scratch copy of the app, with its own bundle ID and defaults, ran in a scratch home against a Herdr 0.9.3 server of its own. Three stand-in agents had recorded conversations on two of them. One session waited for another, both in a group, with a browser tab. Each run below ended with the same sessions in new terminals:
  - **Shepherdr running.** Herdr was stopped for 40 seconds, then started. Herdr resumed both recorded conversations. More than a minute later, the hold, the group, the order, the tab and the last selection were all on the new terminals, and the hold's token had been written on the new pane.
  - **Shepherdr closed.** Herdr restarted while Shepherdr was closed. On launch, the same things moved.
  - **Settings lost.** Shepherdr's settings were deleted, then Herdr restarted, which cleared the tokens. On launch, the hold came back from the state file. The groups didn't, as the file only keeps holds.
- **Checks on real machines,** read-only, on this Mac and the Linux machine. They found the following, as `herdr integration status`, `codex features list`, systemd and `loginctl` say:
  - **This Mac:** Herdr 0.9.3, Herdr's Claude Code integration out of date, Codex's shared server on, and no launch agent.
  - **The Linux machine:** Herdr 0.9.2, both integrations current, Codex's shared server on, no service, and no lingering.
  - A second `herdr server` for a session that has one exits with status 1.
- **Not checked by hand:**
  - The buttons in **Settings → Agents**, and the sidebar mark, on screen.
  - A real systemd unit starting at boot.
  - A launch agent starting at login.

## Shepherdr Remote and its relay (unreleased)

Validated on 2026-11-01 on macOS 26.6.2 with Xcode 27 / Swift 6.4, Herdr 0.9.3 and the iOS 26 Simulator:

- `swift test`: **334 tests passed**, 11 of them new. `RemoteProtocolTests` cover every message both ways, binary frames (also from a slice), pairing links, the frame filter and tokens. `RelayAddressTests` cover Tailscale's IPv4 and IPv6 ranges and mapped addresses. `RelayDevicesTests` cover a code used once, a code that expired, five failures in five minutes slowing an address down, and a token never saved. `RelayCertificateTests` check the DER and that the self-signed certificate verifies against itself. `RelayServerTests` run a real TLS 1.3 WebSocket on loopback: a client pinning the right fingerprint talks, one pinning another never gets through.
- **End to end, Mac side:** a copy of the app with its own bundle identifier and `CFFIXED_USER_HOME` in a scratch home, its relay on `127.0.0.1`, and a Herdr server of its own with two fake agents, a split and a shell. A test client paired with the link, got the queue in the sidebar's order with statuses and the split's panes, attached at 60×20, typed a line the fake agent echoed, sent a two-line prompt it got whole, and detached.
- **End to end, iPhone side, in the Simulator:** paired by a launch argument, the queue showed live, and the split session opened with both panes as tabs, its terminal fitted to the phone's width, the keys row and the composer.
- **Through Tailscale Serve, on 2026-11-02, with the user's go-ahead:** on a Mac whose firewall blocks all incoming connections, with stealth mode on, `tailscale serve --bg --tcp 1337 tcp://127.0.0.1:<port>` (Tailscale 1.102.4) let another machine of the tailnet reach a listener on 127.0.0.1. With port 1337 on both ends, the relay failed with "already in use": Tailscale listens on the Mac's tailnet addresses, and `NWListener` then refuses 1337 everywhere. A probe showed loopback, any address and reuse all fail, and another port works. After the fix, the relay listened on 127.0.0.1 on a port of its own, Serve pointed 1337 at it, and from the other machine `openssl s_client` completed TLS 1.3 with the relay's certificate. Connecting from the Mac to its own tailnet address is accepted and then cut, so it proves nothing.
- **On a real iPhone, on 2026-11-02** (iPhone 15 Pro Max, iOS 26.6.2, built from Xcode, over Tailscale through Serve): the first pairing failed with `NSURLErrorDomain -1200`, and the relay logged the phone closing TLS mid-handshake (`-9816`). It was App Transport Security, which refuses a self-signed certificate at a Tailscale address but not at `127.0.0.1`. With the client on Network.framework, the user paired by scanning the QR code and saw every session. Dictation then crashed once the speech model had downloaded. The crash report, copied with `devicectl`, showed Swift's main-actor check stopping the audio tap on the audio thread. The tap is now made outside the main actor; that fix is installed, and dictation awaits the user's retest.
- **The second round, on 2026-11-02:** `swift test` passed **336 tests**. The new ones cover the new messages and fields both ways, rows from a Mac that sends none of them, and search (every word, resources, `@machine`, headings left out). In the Simulator, against the copy and a scratch Herdr with four fake agents, a split, a shell, a group, a hold, resources set in its defaults and a scratch Compass, these all showed: the group's line and the hold's └, the queue's tighter margins and search field, Compass at the top with its dot, `⇄ #29` on the session with a pull request, the Compass page fitted to the phone with RUN and the calendar, and the session's resources button. Nobody taps in a headless Simulator, so the resources sheet, the day menu and typing a search were not tried there, and RUN was not pressed, since it would start an agent.
- **Scrolling by swiping, on 2026-11-02:** the user couldn't scroll the conversation on the iPhone. The phone's terminal keeps no history, because Herdr keeps it, so SwiftTerm had nothing to scroll. Only ⇞ ⇟ worked. Swiping now sends Herdr scroll requests, a line per row the finger moves, with a flick that coasts. A probe client talking to the relay of the copy, against a scratch Herdr, ran `seq 1 400` in a shell and asked to scroll up 100 lines: the screen then ended at 301. A scroll sent before the relay hands the client control is dropped. The swipe itself, on the phone, awaits the user's test.
- **CI on the pull request, 2026-11-03:** `RelayServerTests` failed under `xcodebuild test`, where the test runs as `com.apple.dt.xctest.tool`, but passed under `swift test`. Loading the identity a second time made a new one. The cause: macOS labels a certificate with its subject whatever label it's added with, so only a copy whose label happens to be "Shepherdr Relay" found its certificate again. Any other copy, such as the test or the demo copy, made a new certificate on every launch. A probe in a temporary keychain showed that. The certificate is now found by its key's hash. A read-only check found the real relay's certificate that way, with the same hash as its key, so phones paired with it keep working. After the fix, `swift test` passes 336 tests in debug and release, and `xcodebuild test` passes 104.
- Not verified: the camera scanner on a real iPhone (the user scanned, but nothing was logged), dictation after the fix, and the page's links opening in Safari.

## Letters carried out once by any Shepherdr (0.9.2)

Validated on 2026-11-01 on macOS 26.6.2 with Xcode 27 / Swift 6.4 and Herdr 0.9.3:

- **The cause,** read over SSH without changing anything. An agent on a remote Mac asked for a session on this one. That Mac ran its own Shepherdr 0.9.0, which took the letter as one of its own, as soon as the doorbell rang, and couldn't start a session on a machine it didn't know. This Mac never saw the letter. The two Shepherdrs also took turns writing the remote Mac's machine list, so the agent saw this Mac only some of the time.
- `swift test`: **323 tests passed**.
  - `AgentToolsTests` cover claims: the claimant's name in `claimed-by`, and who has a letter when the claim loses. Two claim scripts started at once over 12 letters, in opposite orders, gave each letter to exactly one of them.
  - A letter already read is only named until it's claimed, and a letter nobody claims within a week is filed as `expired`.
  - `MailboxStreamTests` cover `K` lines and claim answers after a banner or cut short.
  - `MailPlannerTests` cover letters left for another Shepherdr: a session request for a machine it doesn't keep, a `name@machine` on one, and a `spawned` child behind another machine's profile. They also cover what waits unclaimed and what is claimed at once.
  - `MailStoreTests` cover the letters a trip skips, mail kept before claims, and delivery IDs.
- `test.sh`: **21 passed** with sh, dash and bash under `en_US.UTF-8`, including several lists combined with the best route for each name, a list nobody checked in years left out, and the single older list read too. `herdr-live.sh` passed.
- **End to end**, two copies of the app with their own bundle IDs and settings, both local to one Herdr server with a temporary `HOME` and kit 6 installed:
  - Each wrote its own list in `lists/`, named after its instance ID, and `shepherdr machines` combined them.
  - Named alike and trusting their own letters, both received three session requests. Each request started exactly one workspace, marked with `shepherdr-letter`, and every letter was claimed once. Both read one of them, and it still started once.
  - Named Alpha and Beta, without trust, a request for a machine neither keeps stayed in the outbox and showed in neither. One for Alpha waited unclaimed, in Alpha only. Once another name claimed it, Alpha took its card back on its next trip.
  - `shepherdr machines` printed "write error: Broken pipe" under bash: a `head` closed its pipe early. Fixed, and checked five times.
- Not verified: pressing a mail button, since a background copy's window isn't in the accessibility tree. So the claim when you let mail through, the notice when another Shepherdr took it first, and the wait while its machine doesn't answer weren't tried by hand. Nor two Shepherdrs on different Macs over SSH.

## Slack links leave the browser (0.9.1)

Validated on 2026-10-31 on macOS 26.6.2 with Xcode 27 / Swift 6.4:

- `swift test`: **313 tests passed**. `ExternalLinksTests` cover Slack's workspace, app, file and bare links, over http and in capitals; its OAuth and OpenID pages, which stay so **Sign in with Slack** works; and look-alikes that stay, such as `notslack.com`, `slack.com.example.org`, `slack.com` in a path, and a file URL.
- **Where macOS sends them:** `NSWorkspace.urlForApplication(toOpen:)` answered the default browser, Safari, for `https://acme.slack.com/archives/…` and `https://app.slack.com/client/…`; Slack.app claims only `slack://`. So the default browser opens them, and Slack's page offers its app.
- Not verified: clicking a Slack link from each place in the running app (the terminal, a page, a new window, **Resources**, Compass and the address bar). Opening one would have brought the Mac's own browser and Slack forward.

## Splits (0.9.1)

Validated on 2026-10-29 on macOS 26.6.2 with Xcode 27 / Swift 6.4 and Herdr 0.9.3:

- `swift test`: **310 tests passed**. `PaneSplitsTests` cover reading `layouts` into each pane's share of its tab, from an area that doesn't start at 0; a layout Shepherdr can't read, which leaves the rest of the snapshot; which shells show inside a session (beside an agent, or after the first shell of a tab of shells); and `pane split`'s arguments, with `--machine` and without `--cwd`, refusing option-like values.
- **What Herdr answers**, in a server of its own (a temporary `HOME`, `HERDR_*` unset): `pane split w1:p1 --direction right` and `--direction down` answer `pane_info` with the new pane; `api snapshot` carries `layouts` with each tab's `area`, the panes' `rect` and the split tree; `terminal session control` takes `--cols` and `--rows`.
- **End to end**, a copy of the app with its own bundle identifier, launched with `open -g` against that server and driven through its menus with accessibility. The tab held one pane reporting itself as `claude`:
  - **Split Right** made `w1:p4` to its right in the same folder, and the app attached both terminals in control mode. **Close Split** turned on, since the new pane had the keyboard.
  - **Split Down** split `w1:p4`, the pane with the keyboard, not the session's own, and attached the new pane at its own size (55 × 18).
  - **Close Split** closed that shell at once, at its prompt; its terminal was released, and the session's own pane took the keyboard again.
  - With `sleep 300` running in a new split, **Close Split** left it open, waiting for the confirmation.
- **Slow refreshes** (2026-10-30). On a Mac with a remote whose `api snapshot` took about 11 seconds, a split showed, and a closed one left, only after every machine answered. `ClusterStoreTests` now check that closing a pane reads only its machine, under a second while a refresh waits on a slow remote; that an answer asked for before the close doesn't bring the pane back; and that a closed pane leaves before its machine answers. End to end, with a wrapper that delays `machine list` by 8 seconds, **Split Right** took 11.6 s to show the new pane in the build before the fix and 1.4 s after it, counting the menu polling.
- **A shell that exits** (2026-10-31). In a server of its own, `exit` typed through `terminal session control` into a split's shell made Herdr send `terminal.closed` with `terminal <id> exited` and close the pane; attaching again answered `terminal target <id> not found`. Shepherdr took the first as a dropped connection, reconnected, and showed the second as an error until the next refresh. `TerminalTests` now check that neither reason is retried and that both report the end once, while a dropped connection still reconnects; `ClusterStoreTests` that a pane that ended on its own leaves before its machine answers, without asking Herdr to close anything.
- Not verified: the panes on screen (a background copy's window can't be captured), clicking a pane to work in it, **⌘W** (keys can't reach a background app's terminal), and splitting on another machine.

## Name prompts start with the current name (0.9.1)

Validated on 2026-10-28 on macOS 26.6.2 with Xcode 27 / Swift 6.4, for [#7](https://github.com/theam/shepherdr/issues/7):

- **The cause, in a minimal app** with the same alert as **Rename Session**: an `@Observable` model with an optional prompt, and an alert whose `TextField` binds to the prompt's name. The app presented ten prompts in a row and closed each one by pressing its **Rename** or **Cancel** button in process, with no HID events. It read the field as each prompt opened. Some presentations focused or edited the field first. The field often came up empty after an earlier prompt was dismissed; one alert didn't show at all. And when an empty field was edited, **Rename** took only the typed text, which would have renamed a session to it.
- **The fix:** the same app with `.id(prompt.id)` on the field. All ten prompts showed their names, the edits were committed as typed, and every alert appeared. **Rename Group** and **New Group** use the same pattern and got the same fix.
- `xcodebuild … build` built the app.
- Not verified: the alerts inside Shepherdr itself. SwiftUI alerts aren't in the accessibility tree, so a background scratch copy can't read their field.

## Agents wait for a fully awake Mac (0.9.0)

Validated on 2026-10-20 on an Apple Silicon MacBook with macOS 26.6.2, Xcode 27 / Swift 6.4 and Herdr 0.9.3:

- **The cause.** On 19 and 20 October, Compass's agent started inside dark wakes of about two seconds, which `pmset -g log` lists as `DarkWake … [CDNP]`, without graphics or audio; the full wake that followed reads `[CDNVAP]`. Fully awake, `System Capabilities` in `IOPMrootDomain` reads 15, graphics included.
- `swift test`: **258 tests in 52 suites passed**, and `xcodebuild … build` built the app. New tests in `ReadinessTests` cover a dark wake, which is never ready; a sleep notice, which holds until the wake, or for a minute when macOS reports graphics; a wake, after which the host is looked up again and answers asked before it are ignored; a missing path and a host that doesn't resolve, with retries after 10 seconds, fresh answers for a minute and a new lookup on a new network; and sleeps and lost networks as disruptions. `AgentStartupTests` cover the first prompt waiting 15 seconds, and an agent started across a sleep or a lost network starting again: never once you typed to it, at most twice, and not for a disruption from before it began.
- **The monitor**, in a separate harness compiled in Swift 6 mode from the same `ReadinessMonitor` and `Readiness` sources, which posts `NSWorkspace`'s sleep and wake notifications in its own process. All 16 checks passed: the path answered; the first check looked `api.anthropic.com` up, told the handlers and then allowed agents; a sleep notice held every agent and counted as a disruption; the wake allowed agents with no host at once and looked the host up again; the screens waking ended a sleep too; `untilReady` waited while asleep, returned after the wake, and stopped waiting once its request was no longer wanted, as when you discard a session request.
- **End to end, in a scratch home**, as for Compass below: a Herdr server of its own (`HOME=/tmp/shep-wake`), a stand-in `claude` that reports itself with `pane report-agent` and writes the day's page, and a copy of the app with its own bundle identifier, launched with `open -g` at 12:42:51. The 12:00 run, the day's first, was due. The monitor logged a path, then `api.anthropic.com` being looked up, then agents allowed 6 ms later. The agent started at 12:42:53 and was ready at 12:42:56; the prompt came at 12:43:13, the 15 seconds plus the next refresh. The page changed and the run ended `updated`, with its copy `days/2026-10-20/12-00.html`. The user's `default` session and app were never touched.
- Not verified: a real dark wake, which can't be caused without putting the Mac to sleep, and a sleep or a lost network while the app starts an agent. The restart before the first prompt is covered by the tests and the harness only. The Courier's waits (deliveries to agents on this Mac, sessions requested on it, a request discarded meanwhile not starting) and typing in Compass's terminal counting once you leave it were checked by reading the code only.

## Compass (0.8.6)

Validated on 2026-10-15 on Apple Silicon with Xcode 27 / Swift 6.4 and Herdr 0.9.3:

- `swift test` — **173 tests in 35 suites passed**, plus the agent tools' 9; `xcodebuild … test` passed, building the app. New tests cover run times, missed runs (the Mac asleep from 10:20 to 14:40, a daily run missed in the morning, a Friday run not made up on Saturday, a run missed at 18:00 made up at 21:00), lenient settings written by an agent, the page's actions and the values they refuse, the kit by owner (an update rewrites the contract and leaves your prompt and your template alone), copies per run, marks, and `startAgent` with `agent_not_ready` and `agent_name_taken`. With Git installed, a folder is committed, pushed to a bare remote and restored from it.
- **End to end, in a scratch home.** A Herdr server of its own (`HOME=/tmp/shep-e2e/home`), a stand-in `claude` on its `PATH` that reports itself with `pane report-agent` and answers each run by writing the day's page, and a copy of the app with its own bundle identifier, launched with `open -g` against that server. The user's `default` session was never touched.
  - Launched at 21:17 with an empty `compass.json`, Compass prepared its folder, made up the 18:00 run once (kind `first`), started its agent in a `compass` workspace, sent the prompt when the agent was idle, saw the page change, kept `days/2026-10-15/18-00.html` and committed the folder. `context/run.json` and `context/sessions.json` read as documented; the queue's only other session was there, Compass's agent wasn't.
  - **Run Compass Now**, pressed through the menu bar with accessibility, sent an `update` with "Since 21:17" and left a second copy and commit.
  - In Agents, the queue, the overview and the shells listed only the other session. In Compass, the column, the page in its pinned tab, the agent's terminal and the live state badge on the page's `data-session` rendered as intended (window captures).
  - With yesterday's runs and agent in `state.json`, the next launch closed the old agent's panes, started a fresh agent named `compass`, and ran the day's first run. A first attempt showed two bugs, now fixed and checked again the same way: deciding before Herdr's first answer that there was no agent, and an agent left as a shell when the name `compass` was taken.
  - A `backup` remote written to `compass.json` by hand, as the agent would, was configured on the next check and pushed the whole history to a bare repository.
- **The page's bridge**, in a separate offscreen web view with the same script and world: a click made through the web view passed the spawn button's fields on; a page script's `click()` was ignored; page scripts saw neither the handler nor the bridge; decorations marked a session's state, a done item and a started session.
- Not verified: a real Claude Code or Codex run (the trust question and permissions in `.claude/settings.json`), clicking the page's buttons inside the app and the New Session sheet they open, Settings → Compass, the welcome screen and restoring from it, the notification when the agent needs you, and the warning for a public GitHub remote. Background launches kept the window from rendering in later captures.

## Session console redesign (0.4.0)

Validated on 2026-10-04 on Apple Silicon with Xcode 27 / Swift 6.4:

- `swift test` and the README's `xcodebuild … test` command — **45 tests in 6 suites passed**, including the native application build. The built bundle contains `AppIcon.icns` and `CFBundleIconName = AppIcon`.
- New tests cover drag-and-drop offsets within filtered queues, the explicit `--takeover` flag, prompt encoding (bracketed paste, escape stripping, separate Return), prompt submission order, conflict fallback to watching, user takeover, and returning to watching when another client takes over.
- A separate Herdr 0.9.3 session (`--session shptest`) held demo workspaces running a small mock agent, with lifecycle states set through `pane report-agent`. A wrapper routed a SwiftPM build of the app to that session; the user's default session was never connected to. A temporary in-process harness (not committed) drove the UI and rendered window images:
  - Overview counts and cards, sidebar queue with states, shells section, Settings → General and Settings → Machines rendered as intended.
  - Selecting a session embedded its live terminal in the work area in LIVE mode. A single-line prompt typed into the composer and submitted with Return arrived as one line in the agent (`pane read` confirmed).
  - A multi-line prompt submitted to a zsh pane ran both lines, confirming bracketed paste plus a separate Return against a real bracketed-paste consumer.
  - With another control client attached, opening that session fell back to WATCH, showed the conflict notice and offered TAKE OVER. A CLI check confirmed Herdr's `--takeover` gives the new client frames and closes the old one with `terminal attach taken over`.
  - Moving a session to the top and down one place from the sidebar updated the saved ranking; filtering kept movement relative to visible rows.
- Creating and closing (same day, later): 51 tests pass. New tests cover the exact `workspace create` / `agent start` / `pane close` / `machine add|enable|disable|remove` arguments, remote `--machine` routing, `agent_not_ready` as a waiting agent, option-like values rejected before running Herdr, preserved SSH diagnostics, and store refresh after a change. Against the isolated session, Herdr 0.9.3 behaviour was checked first: `workspace create` returns the root pane and terminal; `agent start --kind claude` resolves the real agent executable and reports `agent_not_ready` while Claude Code asks to trust the folder (that test agent was closed immediately, without a prompt); `pane close` on a workspace's only pane also closes the workspace. Through the app, a shell-only session was created, opened in the work area, then closed; the queue and shells list updated. The New Session sheet, Fira Code interface and terminal, font settings (monospaced families only) and the logo and app icon (later redrawn as a German Shepherd watching the flock, and a German Shepherd in Matrix sunglasses) were inspected in rendered images. Adding, disabling and removing machines were not run against a real SSH host, to avoid changing the user's Herdr catalog.
- Not verified: prompts against a real Claude Code (or other) agent, keyboard shortcuts delivered through real key events, drag gestures with a pointer, and remote SSH terminals. Screenshots of the real screen were unavailable; images were rendered in-process.

## Session priorities (0.3.0)

Validated on 2026-10-03:

- `swift test` and the README's Xcode test command — **40 tests in 6 suites passed**, including the native application build.
- Five new tests cover relaunch persistence, identical terminal IDs on different machines, late arrivals, missing sessions, filtered movement, boundaries, invalid preferences, duplicate identifiers, and aggregation through a mock Herdr client during failures and recovery.
- A disposable app copy with a separate bundle identifier and synthetic local/remote machines displayed eight sessions with priorities. Via native accessibility automation, selecting the last remote session and clicking **Raise Priority** moved it from position 8 to 7; **⌥⌘↑** then moved it to 6. Selection and the enabled/disabled movement controls updated correctly.
- Sorting by State kept saved priority numbers and disabled movement; sorting Priority ascending restored **My order** and its controls. In the remote machine view, moving that session to its first visible slot changed its global priority to 5 and disabled further upward movement. Returning to All Agents confirmed that the four hidden local sessions retained positions 1–4.
- The GUI launch was slow and screenshot capture was unavailable. These checks verified accessibility state and control behavior; they do not claim a screenshot-based layout review. Preference reload and hidden-slot preservation were verified by automated tests.
- This feature's GUI tests use a fixture executable, not the user's Herdr installation or active sessions.

## Interactive terminals (0.2.0)

Validated on 2026-10-03 on the same Apple Silicon host with Xcode 27 / Swift 6.4:

- `swift test` and the README's `xcodebuild … test` command — **35 tests in 5 suites passed**, including the native application build.
- Terminal tests cover structured frames and binary input, malformed frames, explicit local routing, safe quoting of SSH arguments, no forced takeover, shell panes without agents, streaming subprocess input/output, startup timeout, connection failure, observation/input isolation, mode changes, detach and reconnect.
- A separate real Herdr 0.9.3 instance used temporary configuration/state and a newly created test workspace. A disposable app copy displayed its workspace and the live shell prompt in a native **Observing** window.
- A live harness using the actual `CLIHerdrClient` attached in control mode, sent a shell command, detached and reattached twice. It verified the same terminal ID and shell PID on both passes. The running shell survived each client disconnect.
- Release packaging — **passed**: optimized arm64 build, ZIP extraction/signature check, bundled SwiftTerm license comparison, DMG verification and SHA-256 checksums.
- The user's normal local server and active remote sessions were not changed. No authenticated remote terminal was available. SSH quoting and failure behavior are tested locally; real multi-host terminal transport remains unverified.
- Automated GUI access became unavailable after verifying observation. Enabling input through the button and typing through the native view still need a manual end-to-end check; input/detach/reconnect are verified through the real transport and mocked store.

## Dashboard (0.1.0)

Validated on 2026-09-30 on macOS 26.6.2 (Apple Silicon), using Xcode 27.0 / Swift 6.4. Deployment target is macOS 14; an actual macOS 14 runtime has not been tested.

## Automated and live checks

- `xcodebuild -project Shepherdr.xcodeproj -scheme Shepherdr -configuration Debug -destination 'platform=macOS' -derivedDataPath build CODE_SIGNING_ALLOWED=NO test` — **passed**, building the native application and running 27 tests in 3 suites.
- `swift test` — **passed**, the same 27 tests.
- `shepherdr-probe` against the real local installation — **passed**: executable discovered, Herdr 0.9.0 / protocol 22 decoded, one real workspace, no detected agents at verification time.
- Repeated the live probe on 2026-10-01 after updating the CLI to 0.9.3 — **passed** against the existing 0.9.0 server. Structured server status reported `compatible: true` and `restart_needed: false`; no server restart or session changes were performed.
- Xcode scheme XML, project plist and synthetic JSON fixtures — valid.
- Multiple machines, same IDs across machines, partial failures, recovery and stale retention — covered by the mock-client tests. No saved remote machine was available for real SSH verification.

## UI verification

The built native application was opened and inspected interactively:

- **Real installation:** All Agents showed Local as online and the expected empty agent state. Selecting Local displayed its actual workspace, directory, tab and pane counts, Herdr version and default session.
- **Synthetic cluster:** a separate disposable app copy used `SHEPHERDR_HERDR_PATH` to query an isolated fixture executable. Local and a remote profile supplied agents; another profile reported Herdr not running; a disabled profile stayed visible. No real Herdr configuration was changed.
- **Navigation and inspection:** checked All Agents, machine selection, workspace filtering, search by machine, the Blocked filter, and the metadata inspector. Machine/workspace ownership and routing identifiers matched the fixtures. Blocked agents appeared first with restrained orange emphasis.
- **Partial failure:** after a remote became unreachable, its four cached agents remained visible and marked stale while Local continued updating. The machine view exposed the error and last-received timestamp; summary counts excluded stale data.
- **Refresh and recovery:** pausing automatic refresh preserved the displayed snapshot. Manual refresh then recovered the remote and replaced cached rows, clearing stale markers.
- **Scale and layout:** checked 60 aggregate agents across two reachable machines, including unknown and future lifecycle values displayed as Unknown. Inspected a roughly 900 × 550 window with the inspector open: native horizontal table scrolling and vertical inspector scrolling kept content accessible.

The synthetic cluster validates application behavior, not a real SSH connection. No saved remote machine or real running coding agent was available during the initial verification. The updated CLI 0.9.3 supports `--machine`; real multi-host forwarding still needs successful SSH authentication and a saved profile targeting an existing remote session.

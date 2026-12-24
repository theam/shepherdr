Native macOS console for herding your coding agents across your Herdr machines: one prioritized queue, the real terminal of every session, a browser per session, and a notification when it's your turn.

### What's new in 0.12.0

From 0.8.7 on, Shepherdr offers this version itself, at the foot of the sidebar. Coming from 0.10? [0.11.0](https://github.com/theam/shepherdr/releases/tag/v0.11.0) added the Browser, Resources and Files panels beside the terminal, Slopcore Mode and Shepherdr Remote for Android, and [0.11.1](https://github.com/theam/shepherdr/releases/tag/v0.11.1) and [0.11.2](https://github.com/theam/shepherdr/releases/tag/v0.11.2) fixed scrolling and keyboard shortcuts in Codex and Claude Code.

Slopcore Mode now has one **Storyboard** panel, where you direct the cut with your agent and validate its work.

- **The whole cut on one screen.** **Storyboard** in the right sidebar, or **⌥⌘3**, replaces Scenes and Preview. The cut, its scenes and the selected scene’s details sit together beside the terminal. The mouse wheel moves frame by frame.
- **Watch the agent’s changes land.** The agent edits the storyboard directly, and each change appears by itself. The clock in the top bar opens **Versions**, with every earlier state, yours or the agent’s, ready to restore.
- **Reviews are tasks.** Press **R**, or right-click a scene, to add a review. Add to an earlier one on the same frame, edit or delete it, and find it marked on the timeline. **Send** gives the agent every new review in one prompt, and the agent marks each one done. **Accept** closes it. **Reject…** sends it back with your comment in the next batch.
- **Pictures for each scene.** A **concept** picture fills the cut until there is a take. **Frames**, **References** and **Sources**, such as a Blender file, are kept apart.
- **Generate with your approval.** Choose a provider and model, or Blender, and write the prompt. **Approve One Run…** lets the agent spend on that scene once. Changing the terms or the concept asks you again.
- **Update the agent tools.** **Settings → Agents** offers agent tools 13, with the new `shepherdr-storyboard-review` skill the agent uses to work through your reviews.

See the [session guide](https://github.com/theam/shepherdr/blob/v0.12.0/docs/GUIDE.md#slopcore-mode) and the [Slopcore walkthrough](https://github.com/theam/shepherdr/blob/v0.12.0/docs/MEDIA.md) for the details.

### Download and install

- **Apple Silicon (M1 or later), macOS 14 Sonoma or later.** Xcode is not required.
- Download **Shepherdr-…-macos-arm64.dmg**, open it, and drag **Shepherdr.app** to **Applications**. A ZIP of the same app is also available.
- **Required:** install [Herdr](https://herdr.dev/docs/) separately. On your Mac, Shepherdr starts its server when you press **START HERDR**. Remote machines use Herdr's saved machine profiles and a CLI with `--machine` support, such as 0.9.3. Herdr 0.9.5 or later is recommended, so agents' sessions come back after a restart.
- **Recommended:** the [GitHub CLI](https://cli.github.com), signed in with `gh auth login`, to confirm pull requests and issues, fetch their titles, watch pull requests' CI checks and fill the GitHub inbox.
- **Shepherdr Remote** needs Tailscale on the Mac and phone, and iOS 26 or Android 10 or later. The relay stays off until you turn it on.
- Terminals require `terminal session observe/control` on the target machine (verified with CLI/server 0.9.3). Remote terminals, folder checks, machine load and commands left running use an already-trusted SSH host and noninteractive authentication on Unix-like hosts.
- The agent tools are optional. Shepherdr installs them over SSH only when you accept, writing only `~/.shepherdr` and the agents' skill folders, without `sudo`. The command needs `sh` and Herdr. The optional storyboard helper uses Python 3. The storyboard skills also work from the JSON instructions alone.
- Once installed, Shepherdr offers new versions as they come out and updates itself in place, only with an app signed by the same team and notarized by Apple.
- Shepherdr is **signed with The Agile Monkeys' Developer ID and notarized by Apple**: it opens like any other download, with no trip to **Privacy & Security**.
- macOS asks for permission the first time Shepherdr notifies you or you dictate. Dictation downloads its speech model (about 460 MB) from Hugging Face once, after asking.
- `SHA256SUMS` contains checksums for both downloads. In their download directory, run `shasum -a 256 -c SHA256SUMS` after downloading both packages.

Shepherdr is an independent client for Herdr. It creates, renames or closes sessions and changes machines only when you ask. Terminal input requires an unlocked session. Taking over from another client always needs your explicit action. A batch you queue for a busy agent can be delivered after you switch sessions.

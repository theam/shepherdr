Native macOS console for herding your coding agents across your Herdr machines: one prioritized queue, the real terminal of every session, a browser per session, and a notification when it's your turn.

### What's new in 0.12.3

From 0.8.7 on, Shepherdr offers this version itself, at the foot of the sidebar. Coming from an earlier version? [0.12.2](https://github.com/theam/shepherdr/releases/tag/v0.12.2) added side-by-side comparison, and [0.12.1](https://github.com/theam/shepherdr/releases/tag/v0.12.1) the storyboard’s **Queue** and **Ask Agent to Prepare**.

- **Lip sync and model options for each scene.** The **Lip sync** switch belongs to the scene, so it stays when you change models. Resolution, clip length, sound and any other option the agent reports for the model appear under **Generate**, and the price follows them. A combination without a reported price shows **price unknown**. The agent can propose all of it, and an approval covers it: changing any of them asks again.
- **Generated clips are tasks.** An approved run appears in **Queue** and comes back under **To validate**, to accept or reject like a review. Until it runs, the scene shows **Queued to generate** instead of **Generate**, with a way to withdraw it.
- **Change a clip with a review.** A scene with a clip no longer shows **Generate**. Write a review of what you want changed: the agent fixes the clip or proposes another run, which waits in **Queue** as **New run to approve**. **Generated clips** keeps every clip of the scene with its model, options, price and prompt.
- **Agent · free-form edit.** A new method for clips that need no model or render, such as two takes put together with a chroma key. The prompt describes the edit, and the agent makes it with its own tools, without spending.
- **Batches as short messages.** The agent’s conversation shows **New batch of tasks is ready in the storyboard**, with what it holds and a code. The tasks are in `storyboard/batches/CODE.json`, and the code approves exactly that file: a changed file is refused, and a finished run is never repeated.

**Update the agent tools to version 15** in **Settings → Agents**, then press the arrow under **Generate** to refresh the models: lists from earlier versions don’t have lip sync, options or their prices. See [Generate a scene](https://github.com/theam/shepherdr/blob/v0.12.3/docs/MEDIA.md#generate-a-scene) for the details.

### Fixed

- A long prompt scrolls in its own field, also while it is with the agent. Before, the wheel moved the whole panel.
- Agents leave alone the reviews you haven’t sent yet. Before, nothing told them to, although reviews are saved in the storyboard before **Send**.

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

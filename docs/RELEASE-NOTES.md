Native macOS console for herding your coding agents across your Herdr machines: one prioritized queue, the real terminal of every session, a browser per session, and a notification when it's your turn.

### What's new in 0.12.1

From 0.8.7 on, Shepherdr offers this version itself, at the foot of the sidebar. Coming from an earlier version? [0.12.0](https://github.com/theam/shepherdr/releases/tag/v0.12.0) gave Slopcore Mode one **Storyboard** panel, with the agent’s changes appearing live, **Versions** and reviews you accept or reject.

- **Everything pending in one queue.** The Storyboard’s side panel has two views. **Scene** follows the playhead, and **Queue** lists what is pending in the whole cut: **To validate**, **Blocked**, **To send** and **With the agent**. Closed reviews fold under **History**, each titled by what it was about.
- **Validate one after another.** The arrows above a review move to the previous and next ones. **Accept** or **Reject…** opens the next review to validate.
- **Ask Agent to Prepare.** Under **Generate**, the agent writes the prompt, gathers the reference pictures and proposes a model and price. It spends nothing: running it still needs **Approve One Run…**. Each scene keeps this in a new optional `preparation` field of `storyboard.json`.
- **Update the agent tools.** **Settings → Agents** offers agent tools 14. Without them, the agent can’t answer **Ask Agent to Prepare**.

See the [session guide](https://github.com/theam/shepherdr/blob/v0.12.1/docs/GUIDE.md#slopcore-mode) and the [Slopcore walkthrough](https://github.com/theam/shepherdr/blob/v0.12.1/docs/MEDIA.md) for the details.

### Fixed

- Opening a review at the start of a scene could take you to the scene before it. Choosing a scene now always shows its details.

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

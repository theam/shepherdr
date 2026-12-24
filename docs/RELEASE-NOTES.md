Native macOS console for herding your coding agents across your Herdr machines: one prioritized queue, the real terminal of every session, a browser per session, and a notification when it's your turn.

### What's new in 0.11.2

From 0.8.7 on, Shepherdr offers this version itself, at the foot of the sidebar. Coming from an earlier version? [0.11.1](https://github.com/theam/shepherdr/releases/tag/v0.11.1) made Codex sessions scroll again, and [0.11.0](https://github.com/theam/shepherdr/releases/tag/v0.11.0) added the Browser, Resources and Files panels beside the terminal, Slopcore Mode for editing and reviewing video with your agent, and Shepherdr Remote for Android.

- **The shortcuts Claude Code and Codex show now work from the keyboard.** Keys pressed with Control, Option or Shift, such as **⌃⏎**, **⌃⌫**, **⌃/** or **⌥↑**, used to do nothing in the terminal. They now reach the program. macOS keeps some for itself, such as **⌃↑** for Mission Control; you can turn those off in **System Settings → Keyboard → Keyboard Shortcuts**.

### Download and install

- **Apple Silicon (M1 or later), macOS 14 Sonoma or later.** Xcode is not required.
- Download **Shepherdr-…-macos-arm64.dmg**, open it, and drag **Shepherdr.app** to **Applications**. A ZIP of the same app is also available.
- **Required:** install [Herdr](https://herdr.dev/docs/) separately. On your Mac, Shepherdr starts its server when you press **START HERDR**. Remote machines use Herdr's saved machine profiles and a CLI with `--machine` support, such as 0.9.3. Herdr 0.9.5 or later is recommended, so agents' sessions come back after a restart.
- **Recommended:** the [GitHub CLI](https://cli.github.com), signed in with `gh auth login`, to confirm pull requests and issues, fetch their titles, watch pull requests' CI checks and fill the GitHub inbox.
- **Shepherdr Remote** needs Tailscale on the Mac and phone, and iOS 26 or Android 10 or later. The relay stays off until you turn it on.
- Terminals require `terminal session observe/control` on the target machine (verified with CLI/server 0.9.3). Remote terminals, folder checks, machine load and commands left running use an already-trusted SSH host and noninteractive authentication on Unix-like hosts.
- The agent tools are optional. Shepherdr installs them over SSH only when you accept, writing only `~/.shepherdr` and the agents' skill folders, without `sudo`. The command needs `sh` and Herdr. The optional storyboard helper uses Python 3. Both storyboard skills also work from the JSON instructions alone.
- Once installed, Shepherdr offers new versions as they come out and updates itself in place, only with an app signed by the same team and notarized by Apple.
- Shepherdr is **signed with The Agile Monkeys' Developer ID and notarized by Apple**: it opens like any other download, with no trip to **Privacy & Security**.
- macOS asks for permission the first time Shepherdr notifies you or you dictate. Dictation downloads its speech model (about 460 MB) from Hugging Face once, after asking.
- `SHA256SUMS` contains checksums for both downloads. In their download directory, run `shasum -a 256 -c SHA256SUMS` after downloading both packages.

Shepherdr is an independent client for Herdr. It creates, renames or closes sessions and changes machines only when you ask. Terminal input requires an unlocked session. Taking over from another client always needs your explicit action. A batch you queue for a busy agent can be delivered after you switch sessions.

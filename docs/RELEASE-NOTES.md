Native macOS console for herding your coding agents across your Herdr machines: one prioritized queue, the real terminal of every session, a browser per session, and a notification when it's your turn.

### What's new in 0.10.1

From 0.8.7 on, Shepherdr offers this version itself, at the foot of the sidebar.

- **Browser profiles.** A profile keeps its own cookies, sign-ins and website data, such as **Work** for your company's accounts and **Personal** for side projects. Each machine has a default profile. Make Personal the default of the machine where you work on side projects, and its sessions sign in to GitHub, claude.ai and the rest with your personal accounts, while the other machines' stay signed in to work. Manage profiles and each machine's default in **Settings → Browser**. The first profile keeps the sign-ins you already have.
- **A profile per session.** With more than one profile, **◐** at the left of a session's address field chooses another one for that session alone, and so does **Browser Profile** in its menu in the queue. Compass chooses its own from its **◐**. When a session's profile changes, all its tabs move together and load again with the new profile's sign-ins, and a line above the page says so. A tab never changes profile on its own.
- **Agents' pages in the session's profile.** Pages and files agents open with `shepherdr open`, and the pages Shepherdr loads to check a session's resources, use the session's profile. The overview's browser uses This Mac's default, and items in the GitHub inbox still open in your default browser.

### Download and install

- **Apple Silicon (M1 or later), macOS 14 Sonoma or later.** Xcode is not required.
- Download **Shepherdr-…-macos-arm64.dmg**, open it, and drag **Shepherdr.app** to **Applications**. A ZIP of the same app is also available.
- **Required:** install and start [Herdr](https://herdr.dev/docs/) separately. Remote machines use Herdr's saved machine profiles and a CLI with `--machine` support, such as 0.9.3. Herdr 0.9.5 or later is recommended, so agents' sessions come back after a restart.
- **Recommended:** the [GitHub CLI](https://cli.github.com), signed in with `gh auth login`, to confirm pull requests and issues, fetch their titles, watch pull requests' CI checks and fill the GitHub inbox.
- **Shepherdr Remote** needs Tailscale on the Mac and the iPhone, and iOS 26 or later. The relay stays off until you turn it on.
- Terminals require `terminal session observe/control` on the target machine (verified with CLI/server 0.9.3). Remote terminals, folder checks, machine load and commands left running use an already-trusted SSH host and noninteractive authentication on Unix-like hosts.
- The agent tools are optional. Shepherdr installs them over SSH only when you accept, writing only `~/.shepherdr` and the agents' skill folders, without `sudo`; on each machine they need only `sh` and Herdr.
- Once installed, Shepherdr offers new versions as they come out and updates itself in place, only with an app signed by the same team and notarized by Apple.
- Shepherdr is **signed with The Agile Monkeys' Developer ID and notarized by Apple**: it opens like any other download, with no trip to **Privacy & Security**.
- macOS asks for permission the first time Shepherdr notifies you or you dictate. Dictation downloads its speech model (about 460 MB) from Hugging Face once, after asking.
- `SHA256SUMS` contains checksums for both downloads. In their download directory, run `shasum -a 256 -c SHA256SUMS` after downloading both packages.

Shepherdr is an independent client for Herdr. It creates, renames or closes sessions and changes machines only when you ask; input goes only to the unlocked session you are viewing, and never replaces another client's input without an explicit Take Over.

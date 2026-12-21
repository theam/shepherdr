Native macOS console for herding your coding agents across your Herdr machines: one prioritized queue, the real terminal of every session, a browser per session, and a notification when it's your turn.

### What's new in 0.11.0

Keep the agent’s terminal in view while you check a page, edit a file or review a cut. Choose a panel in the session’s right sidebar. Click the same button again to give the terminal the whole width.

- **Browser and Resources.** Keep pull requests, issues and saved links beside the page, or above it in a narrow window. Each session remembers whether Resources is open. Click the bookmark beside the address to save the current page, or paste an HTTP or HTTPS link and bookmark it before pressing Return. Your page stays put. A filled bookmark means you already saved the link. Close the session browser with **Browser** or **⌘B**.
- **Files.** Browse the local session folder, reveal it in Finder and open files in tabs. Switch Markdown between formatted writing and source, edit code with syntax highlighting, or inspect images, video and audio. Markdown links from the terminal open in the native editor. Use **⌥⌘F** for Files.
- **Slopcore Mode.** A valid `storyboard.json` in a local session’s root adds a clapperboard to the queue and **Scenes** and **Preview** to the sidebar. To start, choose **Session → Prepare Storyboard…** with an agent, or **File → Open Production Folder…**. Agent tools v12 include skills for starting from a brief or an existing folder.
- **Review a scene or the whole cut.** Compare takes with the original, check the timing of music, lyrics and effects, then press **R** to leave a note at the playhead. Save notes as you go. **Send Batch** groups them into one request for the session’s agent. Compare the reply with the reviewed version before changing the cut. Reviews and frame evidence are project files.
- **Present offline.** Set speaker stops and export a single HTML file with embedded video, a folder for a larger talk, or a continuous MP4. Speaker notes stay in the project.
- **Shepherdr Remote for Android** joins the iPhone companion. Build the Android app separately from the [source and instructions](https://github.com/theam/shepherdr/blob/v0.11.0/docs/DEVELOPMENT.md#shepherdr-remote-android).

See the [session guide](https://github.com/theam/shepherdr/blob/v0.11.0/docs/GUIDE.md#files) and [Slopcore walkthrough](https://github.com/theam/shepherdr/blob/v0.11.0/docs/MEDIA.md) for the controls, file formats and limits. Generation Tools can ask the agent for a proposal. Paid runs require separate approval in the tool that executes them.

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

Native macOS console for herding your coding agents across your Herdr machines: one prioritized queue, the real terminal of every session, a browser per session, and a notification when it's your turn.

### What's new in 0.13.0

From 0.8.7 on, Shepherdr offers this version itself, at the foot of the sidebar. Coming from an earlier version? [0.12.3](https://github.com/theam/shepherdr/releases/tag/v0.12.3) added lip sync, model options and generated clips as tasks, and [0.12.2](https://github.com/theam/shepherdr/releases/tag/v0.12.2) side-by-side comparison.

- **Graphics over the film.** **… → Graphics…** puts movies with transparency (ProRes 4444) over the picture, such as a phrase the agent animated. They cross cuts and stay in place when a take changes. Each one follows the film, a line or a scene. Designing and reviewing them spends nothing.
- **The film’s own frame rate.** Choose 23.976, 24, 25, 29.97, 30, 50 or 60 fps in **Storyboard Settings** to match your footage. Before, the preview and the export always ran at 30. Existing storyboards stay at 30.
- **Compare with the clean picture.** The layers button in the player shows the picture without graphics or captions and draws safe areas. **Graphics in the film** and **Captions in the film** are separate switches, and they also apply to the export.
- **Words that light up.** The agent can mark words of a lyric that light up at their moment while the line stays still. A line can also have a position of its own, such as the top when the mouth is below.
- **Lip sync you can check.** The scene says **Lip sync proposed**, and each clip in **Generated clips** says whether lip sync was applied, wasn’t, or was only requested. A run keeps the clip and voice it started from.
- **One run for several scenes.** Splitting a scene that is being generated keeps one run and one charge, and the clip fills each part from where it starts.

**Update the agent tools to version 16** in **Settings → Agents**: the new `graphics`, `check-graphic`, `graphic`, `words`, `fps` and `split` commands need it. See [Graphics over the film](https://github.com/theam/shepherdr/blob/v0.13.0/docs/MEDIA.md#graphics-over-the-film) for the details.

### Fixed

- Captions and effects brightened the midtones of the picture. Films that use them now look slightly darker than before, like their sources.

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

<div align="center">

<img src="docs/assets/header.png" alt="Shepherdr: a pixel-art German Shepherd keeping watch over a flock of Matrix sheep" width="720">

**A native macOS console for herding your coding agents.**

Claude Code, Codex, Gemini, opencode… on every [Herdr](https://herdr.dev/) machine you run, in one prioritized queue.

[Download](../../releases/latest) · [Guide](docs/GUIDE.md) · [Hacking](docs/DEVELOPMENT.md) · [MIT License](LICENSE)

<img src="docs/assets/screenshot.png" alt="Shepherdr's queue of nine agent sessions working on humanity's biggest problems, with a live terminal curing cancer" width="900">

</div>

---

## What's Herdr?

[Herdr](https://herdr.dev) ([source](https://github.com/herdrdev/herdr)) is "the runtime your coding agents live on". It is a single Rust binary that owns the terminals your agents run in: Claude Code, Codex, opencode, Gemini and friends keep working in a background server when you close the client or lose your SSH connection. Every pane is marked working, blocked or idle, local and SSH machines share one agent list, and agents can drive Herdr themselves through its CLI and socket API. Its own client is a keyboard-and-mouse TUI that runs in any terminal.

Shepherdr is another window onto those same sessions: a native macOS app that drives the `herdr` CLI. It doesn't wrap, replace or bundle Herdr.

## Why another Herdr client?

I love Herdr. It's rock solid, and it lets me work across several machines at once. Soon I had a few dozen agents on the go, each with its own trail of browser tabs: pull requests, Claude artifacts and whatever else came up along the way. That's a lot of sheep to herd.

I wanted a native macOS tool built for exactly that: see at a glance which agent needs me and which sessions are waiting for which, and keep the important work at the top, so every minute goes where it matters most. I looked at several apps, and some are very cool (a few are [below](#other-similar-projects-worth-exploring)), but I wanted one shaped around the way I work.

So I spawned this one with Claude. We live in the agentic era: when the tool you want doesn't exist exactly the way you'd like it, you describe it, argue with a couple of agents for a few evenings, and **spawn it into existence**. Shepherdr has been my main tool for working with agents ever since, and it gains features as I find I need them. It's an agent console, built mostly by agents, with a human holding the crook.

There's no roadmap, on purpose. This world moves incredibly fast, and adapting day by day is half the fun. The way I work changes every week, and Shepherdr changes right along with it.

If it fits the way you work, take it. If it doesn't, fork it and make it yours, or spawn your own. That's the whole point.

## What it does

- **One queue for every agent.** Sessions from all your machines, local and SSH, in your own priority order. Drag to reorder, jump with **⌘1…⌘9** or to any session with **⌘T**, last visited first, gather them into groups that you prioritize as one, and keep each project's sessions and worktrees together under a heading.
- **The real terminal, embedded.** Pick a session and type straight into its agent's TUI (⇧⏎ for a new line), or drop files and images on it for the agent to pick up, even on remote machines. Split it with **⌘D** or **⇧⌘D** for a shell beside or below, as Herdr's own splits show too. Open the prompt editor when a prompt deserves more thought, or dictate it and edit the transcript.
- **A browser per session.** Click a link and it opens next to the terminal, in tabs that stay put while you hop between sessions and come back after a restart. Local HTML opens as a page. Use the right sidebar to switch between Browser and Files. Web and file tabs stay separate. The folder button in the file tree opens Finder. Slack links go to your default browser, and from there to the Slack app.
- **[Files and native editing](docs/GUIDE.md#files).** Open the session folder with **⌥⌘F**. Follow an agent’s path to the selected file. Switch between formatted Markdown and source, edit code with syntax colours, or inspect a picture, movie or recording. **⌘S** checks for changes by the agent before saving.
- **Browser profiles.** Keep work and personal sign-ins apart, such as Work and Personal: each machine has a default profile for its sessions, so the machine for your side projects signs in to GitHub and claude.ai with your personal accounts, and any session can switch to another.
- **Resources at hand.** Keep pull requests, issues, Claude artifacts and saved links beside the current page. Toggle **Resources** in the session browser and use the bookmark beside the address to save a link.
- **See where the work is.** The overview counts sessions by state and machine, shows how busy each machine's processor, memory and disk are, and lists the sessions in any mix of states and machines you click.
- **Your GitHub inbox.** Follow the repositories you work on and see, in one place, the pull requests awaiting your review, the issues assigned to you and your own pull requests, with their checks. Tick a box and Shepherdr suggests the order to take your pull requests on: merge what's ready, review others', then fix yours.
- **Know when it's your turn.** A notification tells you when an agent finishes or needs you, with what it last said.
- **Sessions on hold.** Mark a planner as waiting for its subagents; they nest under it in a collapsible tree, and its hourglass stays until they're done, down the whole chain.
- **Through Herdr restarts.** When a machine reboots and Herdr brings its sessions back in new terminals, they keep their holds, their place in the queue, their tabs and their mail. Settings shows what a restart would cost on each machine, and sets up Herdr's integrations and Herdr starting with the machine.
- **[Slopcore Mode](docs/MEDIA.md)** adds a **Storyboard** to the right sidebar when a local agent has a valid `storyboard.json` in its folder. A clapperboard marks the session in the queue. Open it from there or with **⌥⌘3**. Watch the cut beside its scenes, mark what to change and send it all to your agent in one prompt. The storyboard updates as the agent works, and you accept or return each result. Approve scenes to generate with the agent’s video tools or Blender, one run at a time. Go back to any earlier version. Export MP4 or an offline presentation. To start, right-click the agent and choose **Prepare Storyboard…**.
- **Compass, the page of your day.** The window's first mode, with a page kept by an agent of its own on your Mac. It starts by summing up your sessions, and you make it yours by asking it, say, to read your calendar and mail. It updates on your schedule, makes up a missed run once when the Mac wakes, keeps every day's page in a Git history you can push to a private repository, and its buttons start the sessions it suggests, once you check them.
- **Agents that coordinate.** Shepherdr installs a tiny `shepherdr` command and skills for Claude Code and Codex on each machine, Linux included. Tell an agent "start a session on buildbox to fix the flaky test" and it does, nested under its own, which waits for it; when you ask the new session for a handoff, it comes back as a prompt. Ask one to close a session, its own included, and Shepherdr asks you to confirm. Your machines never connect to your Mac: Shepherdr collects what agents leave for it.
- **Drive or just watch.** Sessions open unlocked; one click on the padlock makes them read-only. Shepherdr never steals input from another client: taking over is always your explicit call.
- **Your queue in your pocket.** Shepherdr Remote, a companion for iPhone and Android, shows the queue with its groups and holds, search, Compass's page and each session's resources, and any session's live terminal, fitted to the phone, and sends prompts you type or dictate. It reaches Shepherdr on your Mac through Tailscale, over TLS, never SSH. Its herd mode makes unblocking sessions an arcade game, with combos, a countdown and a table of high scores. The relay is off until you turn it on and pair a phone.
- **Spawn and dismiss sessions.** **⌘N**: pick a folder and get a shell; start any agent in it and the queue picks it up. Tick a box for a worktree of its own, or paste a GitHub repository or pull request: Shepherdr clones it if that machine doesn't have it and checks the pull request's branch out in a worktree.
- **Phosphor green, 8-bit soul.** Bundled Fira Code, a pixel-art flock, and a German Shepherd keeping watch.

No accounts, no telemetry, no server. The relay for Shepherdr Remote, off until you turn it on, runs inside Shepherdr on your Mac and answers only the phones you pair. Shepherdr drives the `herdr` CLI you already have (plus `ssh` for remote terminals, dropped files, machine load and the agent tools, and `git` for Compass's history). Shepherdr keeps terminal prompts, terminal output and voice in memory. It remembers your queue, the repositories your GitHub inbox follows and which of their items you've seen, what GitHub said about the pull requests, issues and repositories it asked about, your browser profiles and each machine's default, and, per session, its browser and file tabs, browser profile and collected links, plus the handoffs agents send through it, kept in `~/.shepherdr` for a month. With Compass set up, it also writes what the queue shows (names, states, titles, folders and links) to `~/.shepherdr/compass` for Compass's agent, and pushes Compass's prompt and pages only to a Git remote you set. The first prompt of a session you start from Compass's page waits in `~/.shepherdr/inbox` until the agent takes it, then is deleted. Dictation runs on your Mac or iPhone. On Android, Shepherdr Remote uses on-device speech recognition when the phone supports it.

Slopcore Mode keeps edits, speaker notes and reviews in `storyboard.json`. Optional PNG evidence and agent replies live in `storyboard/`. People with file access can read them. Earlier versions and your spending approvals stay on this Mac. **Send** passes review IDs and approved generations to this session’s agent, which reads the rest from the project. **Generation Tools** reads local MCP configuration on request and can ask the agent for a generation proposal. Each paid run requires your approval in the app. **File → Inspect Media…** works without a session. Previews and exports run on this Mac.

## Get it

1. Install and start [Herdr](https://herdr.dev/docs/), which Shepherdr needs (CLI 0.9.3 or later for remote machines and terminals).
2. Recommended: install the [GitHub CLI](https://cli.github.com) and sign in with `gh auth login`. Shepherdr uses it to confirm pull requests and issues, private ones included, fetch their titles, watch pull requests' CI checks and fill your GitHub inbox; without it, those features are limited or off.
3. Grab the `.dmg` from the [latest release](../../releases/latest) and drag **Shepherdr.app** to Applications. You need an Apple Silicon Mac with macOS 14 or later. It's signed and notarized by Apple, so it opens like any other download, and it offers new versions as they come out, updating itself in place.
4. Optional, to follow your queue from your phone: install [Tailscale](https://tailscale.com/download) on the Mac and on your iPhone or Android phone, signed in to the same account, and build Shepherdr Remote from this repository, with Xcode for iPhone or Gradle for Android (see [DEVELOPMENT](docs/DEVELOPMENT.md)). On an Android phone with a work profile, keep Tailscale and the app in the same profile. Then turn on the relay in **Settings → Remote** and pair the phone with its QR code; [the guide](docs/GUIDE.md#set-up-your-phone) has the steps.

Prefer to build it yourself? `open Shepherdr.xcodeproj` and hit **⌘R**. More in [DEVELOPMENT](docs/DEVELOPMENT.md).

## Other similar projects worth exploring

Shepherdr is one take among several. Warp and Superset are the ones I used the most before spawning it, and herdrm and sheprd are fellow Herdr clients. If Shepherdr isn't yours, these are worth a look:

- [Warp](https://www.warp.dev): the agentic development environment, a modern terminal built for coding with agents, whether Warp's own or Claude Code and Codex.
- [Superset](https://superset.sh) ([source](https://github.com/superset-sh/superset)): an agentic IDE that runs a fleet of CLI coding agents in parallel, each task in its own Git worktree.
- [herdrm](https://github.com/missuo/herdrm): a native macOS console for Herdr, with all your coding agents and their live terminals, across devices.
- [sheprd](https://sheprd.org) ([source](https://github.com/sheprd-labs/sheprd)), formerly herdr-GPUI: a native Herdr client for macOS, Linux and Windows, built with Rust and GPUI, covering terminal sessions, workspaces, Git worktrees, pull requests and issues, and agent activity across machines.

## The fine print

Shepherdr is a side project started by [Javier Toledo](https://github.com/javiertoledo) (CTO at [The Agile Monkeys](https://www.theagilemonkeys.com)) to scratch his own itch. The Agile Monkeys donates it under the [MIT License](LICENSE) to anyone who finds it useful.

There are no commercial plans and no promises of maintenance or support. That's what the MIT license is for. Issues and pull requests are welcome, and they'll get an answer whenever the shepherd is off duty.

Shepherdr is an independent project, not affiliated with Herdr. Built on [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT), [Fira Code](https://github.com/tonsky/FiraCode) (OFL), [SwiftMarkdownEngine](https://github.com/werk-42/swift-markdown-engine) (Apache 2.0), [highlight.js](https://github.com/highlightjs/highlight.js) (BSD 3-Clause) and [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0) running NVIDIA's [Parakeet TDT v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (CC BY 4.0).

<div align="center">

*Do androids dream of electric sheep? These ones get a dog.*

</div>

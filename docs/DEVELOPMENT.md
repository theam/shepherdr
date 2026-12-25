# Developing Shepherdr

Requires macOS 14 or later and Xcode 16 or later, with its license accepted and first-launch components installed. See [CONTRIBUTING](../CONTRIBUTING.md) for the ground rules.

## Dependencies

The native terminal renderer uses [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), pinned to 1.10.1 (MIT). Fira Code 6.2 is bundled under the SIL Open Font License 1.1 (`Sources/ShepherdrTerminalUI/Resources/Fonts`). This AppKit version builds without an additional Metal compiler component or binary framework. SwiftPM also resolves SwiftTerm's command-line tooling dependency, ArgumentParser; it is not linked into Shepherdr.

Dictation uses [FluidAudio](https://github.com/FluidInference/FluidAudio), pinned to 0.13.4 (Apache 2.0), the engine and version [scribe](https://github.com/theam/scribe) uses, so both share one downloaded model. It has no further dependencies or binary frameworks. NVIDIA's Parakeet TDT v3 model (CC BY 4.0) is not bundled: FluidAudio downloads it from Hugging Face into `~/Library/Application Support/FluidAudio` on first use. FluidAudio's license ships in the app. Microphone access needs the `NSMicrophoneUsageDescription` key and, under the hardened runtime, the `com.apple.security.device.audio-input` entitlement in `App/Shepherdr.entitlements`, which the release script signs with. A `swift run` build has no Info.plist, so dictation reports that it is unavailable there instead of starting.

The native editors share [SwiftMarkdownEngine 0.16.0](https://github.com/werk-42/swift-markdown-engine/tree/0.16.0) (Apache 2.0) through `ShepherdrMarkdown`. The macOS `MarkdownEngine` product handles formatted writing. `MarkdownEngineCodeBlocks` supplies highlight.js 11.11.1 (BSD 3-Clause) and a JavaScriptCore bridge. Only the bundled tokenizer runs. The LaTeX adapter stays unlinked. Both editor notices ship in the app.

No API keys, accounts, or server-side Shepherdr service are required.

## Build and run

From this repository's root:

```sh
open Shepherdr.xcodeproj
```

Choose the shared **Shepherdr** scheme and **My Mac** destination, then press **⌘R**. No development team is needed for a local build. The application intentionally does not use App Sandbox: it must launch the user's installed Herdr executable and access Herdr's socket and SSH environment.

Or build and launch the application from Terminal:

```sh
xcodebuild -project Shepherdr.xcodeproj \
  -scheme Shepherdr -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
open build/Build/Products/Debug/Shepherdr.app
```

If Xcode requests setup, open Xcode once to install its components. Review and accept Apple's license with `sudo xcodebuild -license`. If the wrong developer directory is selected, use `sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer`.

Swift Package Manager also builds the application executable:

```sh
swift build --product shepherdr
swift run shepherdr
```

Use the Xcode-built `.app` for normal Dock/Finder use. See [releasing](RELEASING.md) for the automated Apple Silicon packages and their signing status.

## Tests and diagnostics

```sh
swift test
xcodebuild -project Shepherdr.xcodeproj \
  -scheme Shepherdr -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO test
# Read-only live transport/store smoke test; exits 1 when no machine is online:
swift run shepherdr-probe
# The agent tools' command line, against a fake herdr and then a real one in a server of its own:
sh Tests/AgentTools/test.sh
sh Tests/AgentTools/herdr-live.sh
```

The agent tools' command line is a POSIX `sh` script that runs on Linux too: check changes to it with dash or BusyBox (`docker run --rm -v "$PWD":/src -w /src alpine sh Tests/AgentTools/test.sh`) and ShellCheck, as CI does. Bump `Sources/ShepherdrCore/Resources/AgentTools/VERSION` whenever you change the kit, so machines update. See [agent tools](AGENT-TOOLS.md).

The updater (`Sources/ShepherdrCore/Resources/Updater/update.sh`) is checked by the Swift tests against a release made on the spot, signed ad hoc, which it must refuse. Its happy path needs a Developer ID release: `SHEPHERDR_LIVE_UPDATE_TEST=1 swift test --filter LiveUpdateTests` installs the published 0.8.6 over 0.8.5 in a scratch folder, without opening it. Add `--check-only` to the script to download and check a release without replacing anything. Local builds have no team, so their **Update** offers stay off.

Tests use Swift Testing, synthetic JSON fixtures, mock cluster/terminal clients, isolated preferences, an injected command runner, and bounded real subprocess tests. They cover decoding, domain joins, all states, future states, duplicate IDs, aggregation, partial failures, stale retention, recovery, catalog failures, disabled/removed profiles, incremental results, cancellation, literal arguments, pipe draining, terminal JSON streams, observation/input boundaries, detach/reconnect, priority persistence and filtered reordering. No running Herdr or SSH access is needed for the test suite.

Use **Settings → Machines** for failure details. A malformed response is **Incompatible**, never a successful empty session. Temporary failures keep cached rows visible with a stale marker and last-received timestamp. The summary counts exclude stale rows. Last-known snapshots are held in memory only; quitting clears them. The app does not collect telemetry or write snapshot/terminal contents to disk; saved priorities contain only session identifiers.

## Architecture

```text
App/                              SwiftUI presentation: queue sidebar, work area, prompt editor, browser, settings, theme
  RemoteRelay.swift               The relay Shepherdr Remote connects to: pairing, the queue for phones, their terminals and prompts
  RemoteSettings.swift            Settings → Remote
  MarkdownPane.swift              Shared native document controls, formatted/source switch, find, conflict and save actions
  SessionFiles.swift              Expanded local directory tree, file selection and single-file media preview
  BrowserProfiles.swift           Browser profiles in WebKit: a data store per profile, the profile chip, Settings → Browser
  Compass.swift                   Compass: its agent, schedule, runs, page, actions and backup, and the page's bridge
  CompassViews.swift              The mode tabs, Compass's column and work area, and its welcome screen
  SessionPanelRail.swift          Right sidebar for the active session
  MediaSessions.swift             Panel availability, checkout editors, validation and folder attachment
  MediaStudio.swift               Scene and source navigation, editing, autosave, live reload, reviews, approvals and delivery
  FolderWatcher.swift             FSEvents for the open production folder
  MediaBoard.swift                Storyboard setup, first scene and scene splitting
  MediaPlayback.swift             Source, comparison and draft playback with independent clocks
  MediaComparison.swift           Two sides of the viewer: where they start, the B controls and the compare menu
  MediaWorkspace.swift            Right-hand Storyboard panel, filmstrip, scene menu and setup sheet
  MediaConfiguration.swift        Storyboard preferences and rational lyric editing
  MediaToolsSheet.swift           Local provider hints and one-output proposals
  MediaSidebar.swift              Library of the production folder
  MediaViewer.swift               AppKit player layer, waveform, frame marks, mouse wheel and time selection
  MediaInspector.swift            Scene details, pictures and files, review list and validation, batch confirmation
  MediaGenerationPanel.swift      Provider, model, prompt and the approval of one run
  MediaHistorySheet.swift         Earlier versions of a storyboard and what differs
  ReadinessMonitor.swift          Sleep, dark wakes and the network, for agents Shepherdr starts or prompts unattended
  GitHubInbox*.swift              The overview's GitHub inbox: its sync with GitHub, its columns and suggested order
Sources/ShepherdrRemote/           The relay's wire protocol, shared with the iOS app and ported to Kotlin in Android/: messages, binary frames, pairing links, fingerprints; herd mode's rules
Sources/ShepherdrCore/
  Remote/                         The relay's TLS identity (a self-signed P-256 certificate in DER), its WebSocket server and the paired phones
  Transport/                      CLI adapters, executable discovery, bounded process/stream transports, agent tools and mailbox, Compass's folder and Git
  DTO/                            JSON wire types, validation and domain mapping
  Domain/                         Machine, Workspace, Agent, lifecycle and failure models, project gathering, letters and machine lists, Compass's schedule, settings and actions, readiness to start agents, the GitHub inbox and its suggested order, how a Herdr tab lays out its panes and which shells show inside a session
  Store/                          MainActor cluster state, local priorities, groups, project headings and holds, terminal connections, agent tools and mail, the GitHub inbox's repositories, browser profiles
  Domain/Media*.swift             Board, rational times, revisions, reviews and inventory
  Media/                          Storage, local file checks, MCP hints, session verification, AVFoundation, deck export
  Resources/Presentation/         Offline player for embedded or adjacent step videos.
  Resources/AgentTools/           The shepherdr command and skills installed on each machine
  Resources/Updater/              The script that replaces the app with a new release
  Resources/Compass/              Compass's contract, page template, starter prompt and permissions
Sources/ShepherdrMarkdown/         Native TextKit Markdown and code canvases, syntax colours, file state, find and undo
Sources/ShepherdrTerminalUI/       Embeddable SwiftTerm AppKit terminal surface, the holder that keeps it across sessions, palette and link handling
Sources/ShepherdrDictation/        On-device dictation: microphone capture and Parakeet transcription via FluidAudio
Sources/ShepherdrProbe/            Read-only integration diagnostic
Tests/ShepherdrCoreTests/          Protocol, transport and store regression tests
Tests/ShepherdrMediaTests/         SwiftPM app controller tests with synthetic media, an offscreen native editor and a mock Herdr client
Tests/AgentTools/                  The agent tools' command line, against a fake herdr and a real one
iOS/                               Shepherdr Remote, the iPhone app: XcodeGen project, SwiftUI views, SwiftTerm's UIKit terminal, dictation, herd mode
Android/                           Shepherdr Remote for Android: Gradle project, Kotlin port of the protocol, Jetpack Compose views, Termux's terminal, dictation, herd mode
scripts/make-artwork.sh            Regenerates the icon, README header and social preview (see Artwork)
scripts/pixelate.swift             Turns art into strict pixel art in App/Theme.swift's palette
scripts/make-icon.swift            Renders App/Assets.xcassets/AppIcon.appiconset from docs/assets/icon.png
scripts/make-header-masks.py       Prepares the header's masks and cleaned art (Python, rarely needed)
```

**Session panels.** `SessionView` keeps its primary `TerminalHolder` on the left of `BrowserSplit`. `SessionPanelRail` presents Browser and Files. In a session browser, `SessionWorkspace.showsResources` controls the resource list independently of the selected web page. The saved flag defaults to visible for older sessions. `BrowserPanel` uses `AnyLayout` to place the list beside the page or above it below 460 points, keeping the same WebKit view mounted. Closing the last page leaves Browser open. Explicit bookmarks use `SessionResource(pinned:title:)`, the resource key and the existing session store. Saving a typed address issues no navigation or background request. Collecting a link alone never opens the panel. A detected local storyboard adds Scenes and Preview. Selecting either opens the requested view directly. `SessionWorkspace.openingStoryboard` tracks the requested panel during validation so that a later selection wins. `SessionWorkspace` keeps distinct tab groups, visibility and selection. Local files from old mixed tab lists move into Files on restore. Only explicit opens choose a destination. Background WebKit callbacks cannot steal focus. Compass and Overview keep their standalone browsers.

**Slopcore Mode.** `AppMode` still contains Agents and Compass. `MediaWorkArea` lives on the right while Storyboard is active. The primary terminal remains the recipient even when a different Herdr split had focus before activation. Switching away from the storyboard restores that split. The filmstrip, monitor and inspector share the same selection, which follows the playhead. Browsing files or web pages pauses the player and retains the edit. `SessionSidebar` marks eligible sessions with a clapperboard. The choice of storyboard panel stays in memory per session.

`MainView` restarts discovery when eligible local directories change. `StoryboardDiscovery` caches validation by file stamp and checks only the root `storyboard.json` every four seconds. Opening the storyboard rechecks the file and exact agent identity before attaching the editor. `MediaSessions` tracks opt-in by terminal ID and `MediaRecipient`, with one `MediaStudio` per canonical folder. It keeps active editors, those with work not yet on disk and up to three recent inactive folders during ordinary use. A memory warning can evict saved inactive editors. File inspection uses a separate, unlinked viewer. Full inventory starts only on an explicit open. The [agent tools](AGENT-TOOLS.md#slopcore-mode) include three storyboard skills and a standard-library Python 3 helper. Setup sends skill text only on an explicit request.

`MediaRepository` verifies the expected digest under a lock on the project root and atomically replaces the document. `MediaStudio` saves 400 ms after an edit, and FSEvents plus a two-second check pick up outside changes. When the digest on disk isn’t the one it started from, `MediaMerge` does a three-way merge by ID in which the director wins a conflict. `MediaHistory` stores each distinct document under Application Support, keyed by checkout and project, folds the director’s consecutive edits within two minutes and keeps 200 entries. Bytes that aren’t a storyboard are set aside there before **Restore File** replaces them. An uncooperative process can still race a final rename. Prefer one inbox file per proposal. Reordering preserves unknown fields by ID. Scene numbers are strings independent of IDs. A split creates new IDs, retains the original ID in the ancestry, and snapshots prior selection, trim and duration. Technical edits keep newest-first versions. These are metadata snapshots. The original media stays in the project.

The [storyboard schema](storyboard.schema.json) uses `shepherdr.storyboard/1`. `MediaProject.shots` maps to `scenes` on disk. `MediaSettings` describes playback, duration, title and lyric placement. `MediaProject.cut` hashes visible and audible inputs independently of speaker stops, text notes and unselected takes. `MediaProject.section` rebases the music and clips the master lyrics when the same slot plays in isolation. `MediaCompositor` uses [AVVideoCompositing](https://developer.apple.com/documentation/avfoundation/avvideocompositing), Core Image and Core Text for the same lyric and effect pixels during playback, paused inspection and export. The ordinary path keeps native video instructions.

In presentations, `MediaPlayback` cues audio at the exact step start and inspects the first 30 fps sample within that step. It bounds each pass with `forwardPlaybackEndTime` and holds its last outgoing sample on pause. `MediaDeck` rebuilds each group at local zero. Exporting arbitrary ranges of the master can expose the previous frame at a fractional boundary. The export stages numbered MP4s in a private folder. The director can publish the folder with a relative-path player or one HTML file with Base64-encoded clips. The latter streams the encodings into inert script elements. Only the current step is decoded into a browser Blob. The player revokes its previous URL on navigation. Both formats publish with exclusive rename and omit the original paths, notes and reviews. The same cut can still export continuously. `MediaTool` checks bounded local files on demand without launching a process. See [recognition limits](MEDIA.md#generation-tools).

`MediaTimeline` supplies half-open intervals. `MediaPreview` references original video and audio tracks and prepares temporary holds and slates. Previous edits preview independently of current music and captions. The final preview uses the ordered board. Unchanged plans and inputs reuse the current composition. Playback, paused frames and MP4 exports share a 720p SDR composition with explicit Rec. 709 primaries, transfer function and YCbCr matrix. The stills writer tags its temporary JPEG track with the same three values. Both Core Graphics and the effects compositor draw into Rec. 709. An untagged hold can pick up a Composite NTSC profile in a paused frame or in the MP4, even if the composition itself specifies HDTV. `MediaSamples` separately verifies source presentation time through track edits. Review packets carry local and global positions when mapped. Review capture saves through `MediaRepository`. `MediaReview.stage` derives the status from its dates, so there is no separate draft: the batch is every pending review plus the approved scenes. Approvals live in user defaults under a checkout and project digest, tied to `MediaShot.generationFingerprint`. `MediaBatch.prompt` builds one short prompt with IDs and approved terms. The in-memory delivery queue freezes membership and recipient. A normal cluster refresh can wake it. The app checks the reviews, approvals and the same pane again before attempting delivery. An uncertain attempt counts as sent and uses up its approvals. Export is a separate encode. See the [file contract](MEDIA.md) and the [storyboard schema](storyboard.schema.json).

The viewer follows [AVPlayer time observations](https://developer.apple.com/documentation/avfoundation/avplayer) and [item failure notifications](https://developer.apple.com/documentation/avfoundation/avplayeritem/failedtoplaytoendtimenotification). A synchronous clock query while the audio device starts can stall the UI. Picture-only playback uses the original video track in a separate composition for each source and a copy of the draft without audio tracks. The original source clock and export soundtrack stay intact.

Xcode 16.4’s macOS 15.5 SDK does not mark `AVAssetTrack` as `Sendable`. The main-actor preview, playback and corresponding test files use `@preconcurrency import AVFoundation` for asynchronous track loading. Keep those tracks on the main actor after loading. The rest of the package retains its normal Swift 6 concurrency checks. In `MediaWaveform`, convert normalized positions and peaks to `CGFloat` at the canvas boundary to keep Core Graphics arithmetic unambiguous in Swift 6.1.

Run `swift test --filter Media` to include the app controller tests as well as the Core tests. The Xcode scheme runs the Core media cases and builds the app. The preview and studio suites each run their cases serially to limit concurrent decoders. Session tests await the studio task directly. The preview tests check all three colour tags on the intermediate MOV and compare decoded frames in the same sRGB space as their fixtures. The hosted browser and editor checks share a serialized AppKit suite. Tests use disposable projects and a mock recipient. Do not send prompts to real workspaces or commit production media as fixtures.

Compass's pure parts are in Core and tested there: `CompassSchedule` (run times and missed runs, with fixed clocks), `CompassConfig` (lenient, since agents edit it), `CompassAction` (the page's buttons), `CompassFolder` (the kit and the files by owner), `CompassRepository` (Git, tested with a real Git and a bare remote when Git is installed), and `Readiness` and `AgentStartup` (when an agent may start or get its first prompt, with fixed clocks). `CompassController` in the app follows the agent through each run; `ReadinessMonitor` feeds `Readiness` from macOS.

`SessionLinks` (Core) relates sessions and the pull requests and issues they work on, many to many, from each session's resources, and the repository each session's folder is in (`FolderRepositories`, a short `sh` script run on each machine), so it can't disagree with them. `GitHubCache` keeps what GitHub and the machines answered, with when, in memory, and writes it to the user's caches folder once a minute and on quit; readers say how old an answer may be; `InboxAction` turns what it finds for an inbox item into its button. The GitHub inbox asks for everything in one GraphQL query through `gh api graphql`, with the searches as variables (`GitHubLookup.inboxQuery`), and parses the answer in Core (`GitHubLookup.parseInbox`). `GitHubInboxStore` keeps the followed repositories and what you've seen in user defaults, and `PullRequestOrder` suggests the order for its pull requests from their review state, checks, conflicts, size, age and stacking, with fixed clocks in its tests.

Writing tabs use `BrowserTab.document` in place of a web view. `SessionFileTree` lists expanded folders off the main thread, skips links and Git internals, and checks their modification dates every three seconds while visible. `FilePreview` opens an individual source without scanning the project. `MarkdownPane` mounts a per-tab `MarkdownCanvas` or `CodeCanvas`. Both use the same `MarkdownDocument` working copy and revision checks. Unsaved tabs survive profile changes, eviction and session teardown. The session store keeps URLs only.

`CodeCanvas` uses a plain AppKit text view with local undo, find, indentation and an `NSRulerView` gutter. A serial actor runs the bundled highlighter after a 130 ms edit debounce. Colours are temporary layout attributes. Older colour results must match the current UTF-8 bytes before application. Documents over 160,000 UTF-16 units skip tokenization. The common UTF-8 reader limits text to 2 MiB.

`WritingFile` in Core verifies local UTF-8 input and retains the original bytes. Visible tabs poll file stamps every two seconds. A save compares the disk bytes before staging the new file and again before renaming it in the same directory. This is optimistic concurrency. A writer that ignores the directory lock could still race the final rename. The copy action creates a new file exclusively. Plain text, notes and screenplays live in the catalog’s `documents` collection and never enter the playback pipeline.

Run `swift test --filter 'WritingFileTests|MarkdownEditorTests|MediaSessionTests'` to exercise the reader, conflicting saves, file routing, syntax, undo and a live panel switch with a mock terminal connection. Set `SHEPHERDR_MARKDOWN_SNAPSHOTS` to an existing scratch directory to capture the real editor with a synthetic script at two widths.

Browser profiles: `BrowserProfileStore` (Core) keeps the profiles, each machine's default and Compass's choice in user defaults, and resolves which one a browser uses; a session's own choice is saved with its tabs in `SessionStateStore`. In the app, `BrowserStores` gives each profile a `WKWebsiteDataStore(forIdentifier:)` (macOS 14) and one `WKWebViewConfiguration`; the first profile keeps `WKWebsiteDataStore.default()`, so sign-ins made before profiles stay in it. A `SessionBrowser` has one profile, and every tab's web view comes from it, including the fresh one a tab makes after letting go of its page, so the session cache can't change a tab's profile. Changing a browser's profile moves all its tabs at once (`SessionBrowser.use`) and says so on screen. Removing a profile deletes its data store once its pages are gone, retrying while WebKit says it's in use; stores no profile uses are deleted at launch.

`HerdrClient` exposes domain snapshots and the machine catalog. `HerdrTerminalClient` exposes live terminal connections, frames and input. `CLIHerdrClient` implements both; views never execute commands or decode JSON. Agent identity combines the machine profile and terminal ID, so identical pane IDs and names on different machines remain distinct. Native Unix-socket transport and event subscriptions can replace the CLI behind these boundaries.

See [integration notes](HERDR-INTEGRATION.md) for the inspected contract, compatibility policy, event strategy and limitations.

## Shepherdr Remote (iOS)

The iPhone companion lives in `iOS/`. Its Xcode project is generated from `iOS/project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`, then `xcodegen` in `iOS/`); it depends on this package's `ShepherdrRemote` library and on SwiftTerm 1.10.1, whose UIKit view it uses. It needs iOS 26 or later, for SpeechAnalyzer.

Put your signing team in `iOS/Config/Local.xcconfig`, which git ignores:

```text
DEVELOPMENT_TEAM = ABCDE12345
BUNDLE_ID_SUFFIX = .dev
```

The suffix keeps a personal build's bundle identifier apart from the published one. Then open `iOS/ShepherdrRemote.xcodeproj`, choose your iPhone and press **⌘R**, or build from Terminal with Xcode signed in to your Apple account (Xcode → Settings → Accounts):

```sh
xcodebuild -project iOS/ShepherdrRemote.xcodeproj -scheme ShepherdrRemote -destination 'id=<your iPhone UDID>' \
  -derivedDataPath build-ios -allowProvisioningUpdates build
xcrun devicectl device install app --device <UDID> "build-ios/Build/Products/Debug-iphoneos/Shepherdr Remote.app"
```

`xcrun devicectl list devices` lists the UDIDs. Once Xcode has made a profile with your iPhone in it, by pressing **⌘R** once, Terminal builds can leave out `-allowProvisioningUpdates` and use that profile: `xcodebuild` in Terminal may not see the account Xcode signed in with. After adding or removing a file under `iOS/ShepherdrRemote`, run `xcodegen` again. Crash reports from the iPhone are a `xcrun devicectl device info files --domain-type systemCrashLogs` away, and `xcrun devicectl device process launch --console` shows the app's output. For the Simulator, sign to run locally (`CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=`): without a signature the keychain refuses the pairing token.

**The relay.** One WebSocket over TLS 1.3 (`Network.framework` on both sides). The phone doesn't use URLSession: its App Transport Security refuses a self-signed certificate at a Tailscale address (`NSURLErrorDomain -1200`), though not at `127.0.0.1`, so the Simulator never shows it. `RelaySocket` checks the fingerprint in the TLS handshake itself, with `sec_protocol_options_set_verify_block`. Control messages are JSON text (`ClientMessage`, `ServerMessage`); terminal frames are binary, a 9-byte header and Herdr's ANSI bytes (`RemoteFrame`), with synchronized output and OSC 8 links taken out (`RemoteFrameFilter`). The phone pins the SHA-256 of the certificate's public key, which the pairing link carries; the Mac keeps a SHA-256 of each phone's token in user defaults. Each copy of the app keeps its own identity in the keychain, so test builds never touch the real one's. Its key is tagged with the bundle identifier, and the certificate is found by that key's hash (`kSecAttrPublicKeyHash`). macOS ignores the label a certificate is added with and uses its subject, which is the same for every copy. Through Tailscale Serve, the relay listens on a free port of 127.0.0.1 and Serve forwards the relay's port to it. That's because Tailscale holds the relay's port on the Mac's tailnet addresses, and while it does, `NWListener` refuses that port at any address with `EADDRINUSE`, even with `allowLocalEndpointReuse`; a BSD socket bound to 127.0.0.1 doesn't. Serve commands run one after another, so that turning forwarding off and on again ends on.

**What the phone gets.** Every second, when it changed, a `QueueSnapshot`: the rows `remoteQueue()` builds in the sidebar's order, each with its group and project lines (`inGroup`, `inProject`), its place in a tree of holds (`QueueTree`, from `WaitForest`), its panes and its resources (`remoteResources(for:)`, ten of each kind, with the state and checks `status(of:)` gives Compass's page too), and Compass's status (`RemoteCompass`, in the words of its column). A row from a Mac that sends none of these still reads. Compass pages travel only on request, `compassPage(day:)`, which reads only a file named like a day. `compassRun` and `compassCancel` do what the column's buttons do, and typing to Compass's agent from the phone holds its runs back as typing on the Mac does. Searching runs on the phone (`QueueSearch`).

**Herd mode.** Its rules are in the package, so `swift test` covers them (`HerdTests`). `Herd.strays(in:)` orders the sessions astray. `HerdGame` keeps each session's last status, and what you touched from the phone and when. It turns each snapshot into events with their points: back to work, answered, closed, astray, cleared. It also counts down ten minutes from your last action, and `hold(for:)` stops that clock. A session whose machine stops answering keeps the status it had, so it can't win the game by going stale. `HerdScores` keeps the ten best. On the phone, `Arcade` feeds the game the queue's snapshots and the touches `RelayClient` reports for `prompt` and terminal input. It ticks the clock every second, holding it while the phone, in front, can't reach the Mac. It keeps everything in user defaults (`herdGame`, `herdPlaced`, `herdScores`, `herdInitials`, plus `herdMode` and `herdSound` for the view). The pixel art is drawn in code: `PixelFont` is a 5×7 font, and `Flock` holds the sheep and the dog. The title art and the dog's portrait are `docs/assets/header.png` and `icon.png`, in the asset catalog. The sounds are synthesized as WAV in memory (`Synth`: square and triangle waves, slides, vibrato) and played with `AVAudioPlayer` in the ambient category, never while `Dictation.isListening`.

The relay logs each connection under the subsystem `com.theagilemonkeys.Shepherdr`, category `relay`: `log stream --predicate 'category == "relay"' --level info`.

**Testing with the Simulator.** The Simulator shares the Mac's network, so it can reach a relay on `127.0.0.1` without exposing anything:

- Start a Herdr server of its own in a scratch home, as in [the agent tools' live test](../Tests/AgentTools/herdr-live.sh), with fake agents that report themselves with `herdr pane report-agent`.
- Run a copy of the app with a bundle identifier of its own and `CFFIXED_USER_HOME` pointing at the scratch home, which moves `NSHomeDirectory()`, `~` and the caches there. It has no default keychain there, so make one first with `CFFIXED_USER_HOME=<home> security create-keychain -p <password> <home>/Library/Keychains/login.keychain-db`.
- Pass the settings as arguments: `open -g -n --env CFFIXED_USER_HOME=<home> --env HOME=<home> --env SHEPHERDR_HERDR_PATH=<wrapper> <copy>.app --args -remoteEnabled YES -remotePort 18437 -remoteLoopbackForTesting YES -notifySessions NO`. `remoteLoopbackForTesting`, which isn't in Settings, listens on `127.0.0.1` without asking Tailscale for anything and writes the pairing link to `~/.shepherdr/remote-invite.txt`.
- Launch the app with `xcrun simctl launch <device> com.theagilemonkeys.ShepherdrRemote.dev -pairInvite "<link>"` to pair, and later with `-openSession <machine>/<terminal>` to open a session, `-openCompass YES` to open Compass, or `-herdMode YES -herdStart YES` to start a game of herd mode, since nobody taps in a headless Simulator. `-herdGame '<hex>'` gives the app a game as JSON, in hex, such as a finished one, to see its end screens. `-pairInvite` only pairs an app that has no Mac yet: `xcrun simctl uninstall` it to start over.
- Groups, holds and resources live in the copy's user defaults (`sessionOrder.v2`, `sessionWaits.v1`, `sessionState.v1`, all JSON). Quit the copy, edit them with `defaults export` and `defaults import`, and open it again. A folder at `~/.shepherdr/compass` with a `compass.json` of `{"enabled": false}` and pages in `days/` gives it a Compass that never starts an agent.

`RelayServerTests` run a real TLS WebSocket on loopback with the identity in a temporary keychain, a client pinning the right fingerprint and one pinning another.

## Shepherdr Remote (Android)

The Android companion lives in `Android/`, a Gradle project (`./gradlew` from that folder) in Kotlin and Jetpack Compose. It needs JDK 17 or later and the Android SDK with platform 36; Android Studio opens the folder as is. It runs on Android 10 or later, the first with TLS 1.3. It does what the iPhone app does, screen by screen, and its sources follow the iOS ones by name.

```sh
cd Android
./gradlew :app:testDebugUnitTest      # the protocol, herd mode's rules and the demo
./gradlew :app:assembleDebug          # app/build/outputs/apk/debug/app-debug.apk
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

Debug builds add `.dev` to the application ID and are named **Shepherdr dev**, as iOS's `BUNDLE_ID_SUFFIX` keeps a personal build apart.

**Release builds** are what Google Play gets: `./gradlew :app:bundleRelease` makes `app/build/outputs/bundle/release/app-release.aab`, minified and shrunk with R8, and signed with the upload key `Android/keystore.properties` points at (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`); git ignores that file, and without it the bundle comes out unsigned. To install a bundle as Play would, split for one phone, use [bundletool](https://github.com/google/bundletool): `java -jar bundletool.jar build-apks --bundle=app-release.aab --output=app.apks --connected-device --ks=<upload.jks> --ks-key-alias=upload --ks-pass=file:<password file>`, then `java -jar bundletool.jar install-apks --apks=app.apks`. Settings → About lists the licenses the app ships under, from `app/src/main/assets/licenses` and Fira Code's own. The build takes Fira Code from `Sources/ShepherdrTerminalUI/Resources/Fonts` and herd mode's pictures from `iOS/ShepherdrRemote/Assets.xcassets`, renamed as Android's resources want them, so they stay in one place.

- **The protocol** is a Kotlin port of `Sources/ShepherdrRemote` (`protocol/`): the messages in the JSON Swift's `Codable` makes (an enum case is an object with one key, `_0` for an unlabeled value, `Data` in base64, `Date` in seconds since 2001), `RemoteFrame`, pairing links, fingerprints, `QueueSearch`, and herd mode's rules, `Herd`, `HerdGame` and `HerdScores`, with the Mac's `HerdTests` ported. `app/src/test/resources/golden-protocol.txt` is what the Mac's own code encodes for every message, and the tests check that each side reads the other. When a message changes, run `Android/scripts/golden-protocol.sh`, which builds `GoldenProtocol.swift` against `Sources/ShepherdrRemote` and writes the fixture; `--check` fails when the fixture is out of date, as CI runs it.
- **The relay.** `RelaySocket` is an OkHttp WebSocket on TLS 1.3 only, with a trust manager that accepts exactly the certificate whose public key, as Apple's Security framework exports a P-256 key (`04 ‖ X ‖ Y`), has the pairing link's fingerprint. Host names aren't checked: the certificate names the Mac, not the address the phone dials. `RelayClient` mirrors iOS's: each address in turn, 12 seconds for the Mac to answer, a ping every 20 seconds, reconnecting with backoff up to 15 seconds, and terminals that attach again after a reconnect. The connection lives while the app is in front (`ProcessLifecycleOwner`). Tokens are encrypted with AES-GCM under an Android Keystore key, and the app allows no backups, as iOS keeps them in the keychain for this device only.
- **The terminal** is Termux's emulator and renderer (`com.termux.termux-app:terminal-emulator` and `terminal-view` 0.118.0, Apache 2.0, from JitPack), fed with Herdr's frames in `RemoteTerminalView`, in the Mac's palette. What the emulator would answer a program, such as a cursor report, goes nowhere: the frames are Herdr's paint of a screen. Swiping sends Herdr scroll requests, a line per row, with a flick that slows as iOS's does, at most 30 a second. The build leaves out Termux's native library, `libtermux.so`: it only starts local processes, which the app never does, and it isn't aligned to the 16 KB memory pages Google Play requires. Lint still warns about it (`Aligned16KB`), since it reads the dependency and not the package.
- **Pairing** scans with Google's code scanner (`play-services-code-scanner`), so the app asks for no camera permission; pasting the link works without Google Play services. `shepherdr-remote://pair` and `shepherdr-remote://session` links open the app.
- **Dictation** uses Android's `SpeechRecognizer`, on the device when the phone has it (Android 12 or later), and listens again after each pause until you stop it.
- **Herd mode's** sounds are made on the phone as on iOS, as 16-bit samples played with `AudioTrack`; they stay quiet on silent or vibrate.

- **The demo** is `DemoMac`, a Mac that isn't there: `RelayClient` gives it what it would send through the socket, and it answers with the relay's own messages and frames, so every screen works as it does with a real one. Google Play's reviewers use it, since they have no Mac to pair. It keeps its queue in memory, and herd mode stores nothing meanwhile. `DemoMacTest` covers it. When a message changes, change it too.
- **Google Play's listing** is in `Android/play-store`: its texts, images and the answers the Play Console asks for. The [privacy policy](PRIVACY.md) is the page both the listing and the app link to. Update both when the app handles data another way.

**Testing with the emulator.** The emulator reaches the Mac's `127.0.0.1` at `10.0.2.2`, or at `127.0.0.1` itself after `adb reverse tcp:<port> tcp:<port>`, so a copy of the Mac app with `-remoteLoopbackForTesting YES` (see the Simulator's steps above) pairs without changing its link. Launch extras do what iOS's launch arguments do: `adb shell am start -n com.theagilemonkeys.shepherdr.remote.dev/com.theagilemonkeys.shepherdr.remote.MainActivity --es pairInvite "'<link>'"` pairs, `--ez demo true` shows the demo when no Mac is paired, and `--es openSession <machine>/<terminal>`, `--ez openCompass true` and `--ez herdStart true` open a session, Compass or a game. `adb exec-out screencap -p > screen.png` takes a screenshot and `adb logcat -s RelayClient` shows why an address didn't answer. `pm clear com.theagilemonkeys.shepherdr.remote.dev` starts over.

**Testing on a phone without a cable.** Turn on **Wireless debugging** in the phone's developer options, with the phone on the Mac's network. While **Pair device with pairing code** shows its code, `adb mdns services` lists the pairing address (`_adb-tls-pairing`); `adb pair <address> <code>` and then `adb connect <address>` with the one on the Wireless debugging screen. Install the release bundle as Play would with bundletool's `--device-id=<address>`. Xiaomi phones refuse installs from a computer until **Install via USB** is on in the developer options, even over Wi-Fi. Without Tailscale, `adb reverse tcp:1337 tcp:1337` gives the phone the relay at its own `127.0.0.1`, which the relay takes as this Mac: put `127.0.0.1` first in the pairing link's `h=` and open it with `adb shell am start -a android.intent.action.VIEW -d '<link>' com.theagilemonkeys.shepherdr.remote`.

## Artwork

The app icon, the README header and the social preview are strict pixel art: every art pixel is a square of the same size, in a color from `App/Theme.swift`. `scripts/pixelate.swift` reads every hex color in that file, divides an image into a grid, averages each cell in linear light and picks the theme color nearest in CIE L\*a\*b\*. `Theme.artworkShades` adds in-between shades that only the artwork uses.

```sh
bash scripts/make-artwork.sh
```

regenerates everything from `docs/assets/source`:

- **Icon:** `source/icon.png` becomes 206×206 art pixels (`docs/assets/icon.png`). That fills the macOS icon grid's 824-point body exactly, 4 pixels per art pixel at 1024 and 1 at 256, so `make-icon.swift` keeps hard edges down to 256 and smooths only the smaller sizes.
- **Header:** 480×270 art pixels at 3 px, shown 720 points wide in the README, so each art pixel is exactly 3 pixels on Retina screens. Sheep, title and code stay in the phosphor greens. Regions recolor the dog into the logo's amber shepherd and the tongue into the terminal's pinks, matched by lightness, and turn the glowing outlines into single lines, brown around the dog and green elsewhere. Lone high-contrast flecks inside the dog are cleaned, and `touchups.txt` holds hand edits in art pixels, such as the fangs.
- **Social preview:** the header at 2 px on a 1280×640 canvas. Upload `docs/assets/social-preview.png` in the repository's **Settings → General → Social preview**.

The header's masks and `clean.png`, the original with the code digits erased from the dog's coat, come from `scripts/make-header-masks.py` and are committed. Rerun it (it needs Pillow and NumPy) only after changing the hand-placed regions in `docs/assets/source/header/regions.json`: the dog's outline, eyes, tongue, the title's ascender between the paws and the columns of digits, in the original's pixels.


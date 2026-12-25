package com.theagilemonkeys.shepherdr.remote.relay

import com.theagilemonkeys.shepherdr.remote.protocol.ClientMessage
import com.theagilemonkeys.shepherdr.remote.protocol.QueueRow
import com.theagilemonkeys.shepherdr.remote.protocol.QueueSnapshot
import com.theagilemonkeys.shepherdr.remote.protocol.QueueTree
import com.theagilemonkeys.shepherdr.remote.protocol.RemoteCompass
import com.theagilemonkeys.shepherdr.remote.protocol.RemoteFrame
import com.theagilemonkeys.shepherdr.remote.protocol.RemoteMachine
import com.theagilemonkeys.shepherdr.remote.protocol.RemotePane
import com.theagilemonkeys.shepherdr.remote.protocol.RemoteProtocol
import com.theagilemonkeys.shepherdr.remote.protocol.RemoteResource
import com.theagilemonkeys.shepherdr.remote.protocol.RemoteSessionID
import com.theagilemonkeys.shepherdr.remote.protocol.RemoteTerminalState
import com.theagilemonkeys.shepherdr.remote.protocol.ServerMessage
import com.theagilemonkeys.shepherdr.remote.store.PairedMac
import java.time.LocalDate
import java.time.LocalTime
import java.time.format.DateTimeFormatter

/**
 * A Mac that isn't there, to look around the app without one: it answers what the phone sends as
 * Shepherdr's relay would, from a made-up queue kept in memory. Nothing it does leaves the phone.
 *
 * [later] runs something after some milliseconds; [send] and [show] take what a Mac would send.
 */
class DemoMac(
    private val today: LocalDate = LocalDate.now(),
    private val clock: () -> LocalTime = LocalTime::now,
    private val later: (Long, () -> Unit) -> Unit,
    private val send: (ServerMessage) -> Unit,
    private val show: (RemoteFrame) -> Unit,
) {
    private class Viewer(val pane: RemoteSessionID, var columns: Int, var rows: Int, var scrolled: Int = 0)

    private val viewers = mutableMapOf<Int, Viewer>()
    private var rows = startingRows()
    private val consoles = startingConsoles()
    private var running = false
    private var updated = "09:00"
    private var pageVersion = 800_000_000.0

    fun connect() {
        viewers.clear()
        send(ServerMessage.Welcome(NAME, RemoteProtocol.VERSION))
        sendQueue()
    }

    fun receive(message: ClientMessage) {
        when (message) {
            is ClientMessage.Attach -> {
                viewers[message.channel] = Viewer(message.pane, message.columns, message.rows)
                later(150) {
                    if (message.channel in viewers) {
                        send(ServerMessage.Terminal(message.channel, RemoteTerminalState.Control, null))
                        send(ServerMessage.Reset(message.channel))
                        paint(message.pane)
                    }
                }
            }
            is ClientMessage.Detach -> viewers.remove(message.channel)
            is ClientMessage.Resize -> viewers[message.channel]?.let {
                it.columns = message.columns
                it.rows = message.rows
                paint(it.pane)
            }
            is ClientMessage.Scroll -> viewers[message.channel]?.let {
                it.scrolled = maxOf(0, it.scrolled + if (message.up) message.lines else -message.lines)
                paint(it.pane)
            }
            is ClientMessage.Input -> viewers[message.channel]?.let { type(it.pane, String(message.bytes, Charsets.UTF_8)) }
            is ClientMessage.Prompt -> submit(message.pane, message.text)
            ClientMessage.CompassRun -> runCompass()
            ClientMessage.CompassCancel -> {
                running = false
                sendQueue()
            }
            is ClientMessage.CompassPage -> {
                val day = message.day ?: today.toString()
                send(ServerMessage.CompassPage(day, if (day in days()) page(day) else null))
            }
            is ClientMessage.Hello, is ClientMessage.Pair, is ClientMessage.TakeOver, ClientMessage.Ping -> {}
        }
    }

    // Typing

    private fun type(pane: RemoteSessionID, text: String) {
        val console = consoles[pane.terminalID] ?: return
        when {
            text == "\r" -> {
                val line = console.draft
                console.draft = ""
                if (line.isNotBlank()) submit(pane, line) else if (console.asks) submit(pane, "1")
            }
            text == "\u007f" || text == "\b" -> console.draft = console.draft.dropLast(1)
            text == "\u0003" -> console.draft = ""
            // An agent's numbered menu takes the number alone.
            console.asks && console.draft.isEmpty() && text in listOf("1", "2", "3") -> submit(pane, text)
            text.startsWith("\u001b") -> {}
            else -> console.draft += text.filter { it >= ' ' && it != '\u007f' }
        }
        paint(pane)
    }

    private fun submit(pane: RemoteSessionID, text: String) {
        val console = consoles[pane.terminalID] ?: return
        console.add(if (console.isAgent) "❯ $text" else "$ $text", Style.Bright)
        viewers.values.filter { it.pane == pane }.forEach { it.scrolled = 0 }
        if (!console.isAgent) {
            console.add("This is the demo: on your Mac, the command would run.", Style.Dim)
            paint(pane)
            return
        }
        console.asks = false
        val turn = ++console.turn
        if (text.trim() == "/exit") {
            close(pane)
            return
        }
        setStatus(pane, "working", "Working on what you asked")
        paint(pane)
        step(pane, turn, 1_500) { console.add("● Reading the code…", Style.Plain) }
        step(pane, turn, 4_000) {
            console.add("● Done. This is the demo, so no agent ran: on your Mac, its answer would show here as it writes it.", Style.Good)
            console.add("")
            setStatus(pane, "done", "Finished what you asked")
        }
    }

    /** Something an agent does after a while, unless you asked it for something else meanwhile. */
    private fun step(pane: RemoteSessionID, turn: Int, after: Long, action: () -> Unit) = later(after) {
        if (consoles[pane.terminalID]?.turn == turn) {
            action()
            paint(pane)
        }
    }

    private fun close(pane: RemoteSessionID) {
        consoles[pane.terminalID]?.add("Bye!", Style.Dim)
        paint(pane)
        later(600) {
            rows = rows.filter { row -> row.session != pane }
            viewers.filterValues { it.pane == pane }.keys.forEach {
                send(ServerMessage.Terminal(it, RemoteTerminalState.Ended, "You closed this session."))
            }
            sendQueue()
        }
    }

    // The queue

    private fun setStatus(pane: RemoteSessionID, status: String, summary: String) {
        rows = rows.map { if (it.session == pane) it.copy(status = status, summary = summary) else it }
        sendQueue()
    }

    private fun sendQueue() {
        val waiting = rows.count { it.inGroup && it.status == "needsYou" }
        send(
            ServerMessage.Queue(
                QueueSnapshot(
                    macName = NAME,
                    machines = listOf(
                        RemoteMachine("local", "This Mac", "online", isOnline = true),
                        RemoteMachine("remote:buildbox", "buildbox", "online", isOnline = true),
                    ),
                    rows = rows.map { if (it.kind == QueueRow.Kind.Group) it.copy(needsYou = waiting) else it },
                    compass = RemoteCompass(
                        activity = if (running) "● running" else "✓ updated $updated",
                        isRunning = running,
                        next = "runs when you ask",
                        pageModified = pageVersion,
                        today = today.toString(),
                        days = days(),
                        agent = QueueRow(
                            id = "compass", kind = QueueRow.Kind.Session, session = COMPASS, title = "Compass", agent = "claude",
                            machine = "This Mac", status = if (running) "working" else "idle", panes = listOf(RemotePane(COMPASS, "claude", true)),
                        ),
                    ),
                ),
            ),
        )
    }

    // Compass

    private fun runCompass() {
        if (running) return
        running = true
        sendQueue()
        later(4_000) {
            if (running) {
                running = false
                updated = clock().format(DateTimeFormatter.ofPattern("HH:mm"))
                pageVersion += 1
                sendQueue()
            }
        }
    }

    private fun days() = (0L..2L).map { today.minusDays(it).toString() }

    private fun page(day: String) = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width"><style>
        body{background:#090c0a;color:#d9e7de;font:15px/1.5 sans-serif;margin:20px}
        h1{color:#4dffa0;font-size:22px}h2{color:#ffb547;font-size:15px;margin-top:24px}
        .card{background:#101613;border:1px solid #1f2b25;border-radius:8px;padding:12px;margin:10px 0}
        small{color:#7e9488}
        </style></head><body><h1>$day</h1>
        <p>A sample of the page Compass's agent keeps for you.</p>
        <h2>Needs you</h2>
        <div class="card"><b>checkout-redesign</b><br>The agent asks whether to keep the old coupon field.<br><small>Waiting for 12 minutes</small></div>
        <h2>Moving on its own</h2>
        <div class="card"><b>flaky-tests</b><br>Two of three tests fixed; the last one runs again now.</div>
        <div class="card"><b>release-2.4</b><br>On hold until migration-check finishes.</div>
        <h2>Ready to review</h2>
        <div class="card"><b>search-speed</b><br>Searches take 80 ms instead of 900. Its checks passed.</div>
        </body></html>
    """.trimIndent()

    // Terminals

    private enum class Style(val code: String) { Plain("0"), Bright("0;1"), Dim("0;90"), Good("0;32"), Ask("0;33") }

    private class Console(val isAgent: Boolean, var asks: Boolean = false) {
        val lines = mutableListOf<Pair<String, Style>>()
        var draft = ""
        var turn = 0

        fun add(text: String, style: Style = Style.Plain) {
            lines += text to style
        }
    }

    /** Paints a pane for everyone who looks at it, whole, at the size each asked for. */
    private fun paint(pane: RemoteSessionID) {
        val console = consoles[pane.terminalID] ?: return
        for ((channel, viewer) in viewers) if (viewer.pane == pane) show(frame(channel, viewer, console))
    }

    private fun frame(channel: Int, viewer: Viewer, console: Console): RemoteFrame {
        val width = maxOf(4, viewer.columns)
        val mark = if (console.isAgent) "❯ " else "$ "
        // What you type stays on one line: its end, when it's longer.
        val input = mark + console.draft.takeLast(width - mark.length - 1)
        val rule = "─".repeat(width)
        val below = if (console.isAgent && viewer.rows >= 8) listOf(rule to Style.Dim, input to Style.Plain, rule to Style.Dim)
        else listOf(input to Style.Plain)
        val height = maxOf(1, viewer.rows - below.size)
        val all = console.lines.flatMap { (text, style) -> wrap(text, width).map { it to style } }
        viewer.scrolled = viewer.scrolled.coerceIn(0, maxOf(0, all.size - height))
        val visible = all.dropLast(viewer.scrolled).takeLast(height)
        val screen = visible + below
        val text = buildString {
            append("\u001b[0m\u001b[H\u001b[2J")
            screen.forEachIndexed { index, (line, style) ->
                append("\u001b[${index + 1};1H\u001b[${style.code}m").append(line)
            }
            val cursor = visible.size + if (below.size > 1) 2 else 1
            append("\u001b[0m\u001b[$cursor;${input.length + 1}H")
        }
        return RemoteFrame(channel, isFull = true, columns = viewer.columns, rows = viewer.rows, bytes = text.toByteArray(Charsets.UTF_8))
    }

    private fun startingConsoles(): Map<String, Console> = mapOf(
        "checkout" to Console(isAgent = true, asks = true).apply {
            add("❯ Redesign the checkout page as in the mockup", Style.Bright)
            add("● Read 14 files", Style.Dim)
            add("● Edited CheckoutPage.tsx, CouponField.tsx and 3 more", Style.Dim)
            add("● The new page is ready and its tests pass. The mockup has no coupon field, but 8% of orders use one.", Style.Plain)
            add("")
            add("What should I do with the coupon field?", Style.Ask)
            add("  1. Keep it, folded under a link")
            add("  2. Remove it")
            add("  3. Ask the design team first")
            add("")
        },
        "checkout-shell" to Console(isAgent = false).apply {
            add("$ npm test", Style.Bright)
            add("")
            add("Test files  22 passed (22)", Style.Good)
            add("     Tests  148 passed (148)", Style.Good)
            add("")
        },
        "flaky" to Console(isAgent = true).apply {
            add("❯ Three tests fail now and then in CI. Find out why.", Style.Bright)
            add("● They share a clock. I gave each test its own.", Style.Plain)
            add("● Ran cart.test.ts 200 times: no failures", Style.Good)
            add("● Ran login.test.ts 200 times: no failures", Style.Good)
            add("● Running search.test.ts…", Style.Dim)
            add("")
        },
        "release" to Console(isAgent = true).apply {
            add("❯ Prepare release 2.4 once migration-check finishes", Style.Bright)
            add("● The notes are written. I'm waiting for migration-check.", Style.Plain)
            add("")
        },
        "migration" to Console(isAgent = true).apply {
            add("❯ Check the migration against a copy of the data", Style.Bright)
            add("● Copied 1.2 million rows", Style.Dim)
            add("● Comparing the totals…", Style.Dim)
            add("")
        },
        "search" to Console(isAgent = true).apply {
            add("❯ Searching takes almost a second. Make it fast.", Style.Bright)
            add("● Added an index on the product name", Style.Plain)
            add("● Searches now take 80 ms instead of 900", Style.Good)
            add("● Opened a pull request; its checks passed", Style.Good)
            add("")
        },
        "server" to Console(isAgent = false).apply {
            add("$ npm run dev", Style.Bright)
            add("Ready on http://localhost:3000", Style.Good)
            add("GET /checkout 200 in 42 ms", Style.Dim)
            add("GET /search?q=lamp 200 in 80 ms", Style.Dim)
            add("")
        },
        COMPASS.terminalID to Console(isAgent = true).apply {
            add("● Today's page is up to date.", Style.Plain)
            add("")
        },
    )

    private fun startingRows(): List<QueueRow> {
        fun pull(number: Int, title: String, checks: String) = RemoteResource(
            RemoteResource.Kind.PullRequest, "webshop#$number", title, "https://example.com/webshop/pull/$number", "open", checks,
        )
        fun session(
            id: String, number: Int, title: String, summary: String, status: String, agent: String = "claude", machine: String = "This Mac",
            extra: List<RemotePane> = emptyList(), resources: List<RemoteResource> = emptyList(), tree: QueueTree? = null,
            depth: Int = 0, inGroup: Boolean = false,
        ): QueueRow {
            val pane = RemoteSessionID(if (machine == "This Mac") "local" else "remote:$machine", id)
            return QueueRow(
                id = "s:$id", kind = QueueRow.Kind.Session, session = pane, number = number, depth = depth, title = title, summary = summary,
                agent = agent, machine = machine, status = status, panes = listOf(RemotePane(pane, agent, true)) + extra,
                tree = tree, inGroup = inGroup, resources = resources,
            )
        }
        return listOf(
            QueueRow(id = "g:webshop", kind = QueueRow.Kind.Group, title = "Webshop"),
            session(
                "checkout", 1, "checkout-redesign", "What should I do with the coupon field?", "needsYou", depth = 1, inGroup = true,
                extra = listOf(RemotePane(RemoteSessionID("local", "checkout-shell"), "shell")),
                resources = listOf(
                    pull(128, "Redesign the checkout page", "passed"),
                    RemoteResource(RemoteResource.Kind.Issue, "webshop#97", "Checkout is hard to use on a phone", "https://example.com/webshop/issues/97", "open"),
                    RemoteResource(RemoteResource.Kind.Link, "Mockup", "Checkout, second version", "https://example.com/mockups/checkout"),
                ),
            ),
            session(
                "flaky", 2, "flaky-tests", "Running search.test.ts", "working", agent = "codex", machine = "buildbox", depth = 1, inGroup = true,
                resources = listOf(pull(131, "Give each test its own clock", "running")),
            ),
            session("release", 3, "release-2.4", "Waiting for migration-check", "waiting", tree = QueueTree(depth = 0, nested = 1)),
            session(
                "migration", 4, "migration-check", "Comparing the totals", "working", machine = "buildbox", depth = 1,
                tree = QueueTree(depth = 1, guides = emptyList(), isLast = true),
            ),
            session(
                "search", 5, "search-speed", "Searches take 80 ms instead of 900", "done",
                resources = listOf(pull(126, "Add an index on the product name", "passed")),
            ),
            QueueRow(
                id = "sh:server", kind = QueueRow.Kind.Shell, session = RemoteSessionID("local", "server"), title = "dev server",
                machine = "This Mac", panes = listOf(RemotePane(RemoteSessionID("local", "server"), "npm run dev")),
            ),
        )
    }

    companion object {
        const val NAME = "Demo Mac"
        /** Stands where a paired Mac would; it's never stored. */
        val mac = PairedMac(deviceID = "demo", name = NAME, hosts = listOf("demo"), port = 0, fingerprint = "")
        private val COMPASS = RemoteSessionID("local", "compass")

        /** Breaks a line at its spaces to fit [width] columns, or anywhere when a word is longer. */
        fun wrap(text: String, width: Int): List<String> {
            if (text.length <= width) return listOf(text)
            val lines = mutableListOf<String>()
            var rest = text
            while (rest.length > width) {
                val space = rest.lastIndexOf(' ', width)
                val cut = if (space > 0) space else width
                lines += rest.substring(0, cut)
                rest = rest.substring(cut).removePrefix(" ")
            }
            if (rest.isNotEmpty()) lines += rest
            return lines
        }
    }
}

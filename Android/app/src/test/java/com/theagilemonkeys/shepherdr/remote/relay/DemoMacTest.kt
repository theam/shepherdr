package com.theagilemonkeys.shepherdr.remote.relay

import com.theagilemonkeys.shepherdr.remote.protocol.ClientMessage
import com.theagilemonkeys.shepherdr.remote.protocol.QueueRow
import com.theagilemonkeys.shepherdr.remote.protocol.QueueSnapshot
import com.theagilemonkeys.shepherdr.remote.protocol.RemoteFrame
import com.theagilemonkeys.shepherdr.remote.protocol.RemoteSessionID
import com.theagilemonkeys.shepherdr.remote.protocol.RemoteTerminalState
import com.theagilemonkeys.shepherdr.remote.protocol.ServerMessage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.LocalTime

class DemoMacTest {
    private val sent = mutableListOf<ServerMessage>()
    private val frames = mutableListOf<RemoteFrame>()
    private var pending = mutableListOf<Pair<Long, () -> Unit>>()
    private val mac = DemoMac(
        today = LocalDate.of(2026, 12, 16), clock = { LocalTime.of(10, 30) },
        later = { after, action -> pending += after to action }, send = { sent += it }, show = { frames += it },
    )
    private val checkout = RemoteSessionID("local", "checkout")

    /** Lets everything the demo left for later happen, in its order. */
    private fun settle() {
        while (pending.isNotEmpty()) {
            val due = pending.sortedBy { it.first }
            pending = mutableListOf()
            due.forEach { it.second() }
        }
    }

    private val queue: QueueSnapshot get() = sent.filterIsInstance<ServerMessage.Queue>().last().snapshot
    private fun row(id: RemoteSessionID): QueueRow? = queue.rows.firstOrNull { it.session == id }
    private fun screen() = String(frames.last().bytes, Charsets.UTF_8)
    private fun type(text: String) = mac.receive(ClientMessage.Input(1, text.toByteArray()))

    private fun attach(pane: RemoteSessionID = checkout, columns: Int = 50, rows: Int = 24) {
        mac.receive(ClientMessage.Attach(1, pane, columns, rows))
        settle()
    }

    @Test fun connectingWelcomesThePhoneAndSendsAQueue() {
        mac.connect()
        assertEquals("Demo Mac", (sent.first() as ServerMessage.Welcome).macName)
        assertEquals("needsYou", row(checkout)?.status)
        assertEquals(1, queue.rows.first { it.kind == QueueRow.Kind.Group }.needsYou)
        assertEquals(queue.rows.size, queue.rows.map { it.id }.toSet().size)
    }

    @Test fun everyPaneInTheQueueOpens() {
        mac.connect()
        val panes = queue.rows.flatMap { row -> row.panes.map { it.pane } } + queue.compass!!.agent!!.session!!
        for (pane in panes) {
            frames.clear()
            attach(pane)
            assertTrue("$pane paints", frames.isNotEmpty())
        }
    }

    @Test fun attachingControlsAndPaintsAtThePhonesSize() {
        attach(columns = 40, rows = 20)
        assertEquals(RemoteTerminalState.Control, sent.filterIsInstance<ServerMessage.Terminal>().last().state)
        assertEquals(40 to 20, frames.last().columns to frames.last().rows)
        val lines = screen().split(Regex("\u001b\\[\\d+;1H")).drop(1).map { it.replace(Regex("\u001b\\[[0-9;]*[mHJ]"), "") }
        assertTrue(lines.size <= 20)
        assertTrue(lines.all { it.length <= 40 })
    }

    @Test fun aNumberAnswersWhatTheAgentAsksAndItGoesToWork() {
        mac.connect()
        attach()
        type("2")
        assertEquals("working", row(checkout)?.status)
        assertEquals(0, queue.rows.first { it.kind == QueueRow.Kind.Group }.needsYou)
        settle()
        assertEquals("done", row(checkout)?.status)
    }

    @Test fun typingShowsOnTheLineAndReturnSendsIt() {
        val search = RemoteSessionID("local", "search")
        mac.connect()
        attach(search)
        "add a testt".forEach { type(it.toString()) }
        type("\u007f")
        assertTrue(screen().contains("❯ add a test"))
        assertFalse(screen().contains("testt"))
        type("\u001b[A")
        type("\r")
        assertEquals("working", row(search)?.status)
    }

    @Test fun aNewPromptReplacesTheOneUnderWay() {
        mac.connect()
        mac.receive(ClientMessage.Prompt(checkout, "first"))
        val first = pending
        pending = mutableListOf()
        mac.receive(ClientMessage.Prompt(checkout, "second"))
        first.forEach { it.second() }
        assertEquals("working", row(checkout)?.status)
        settle()
        assertEquals("done", row(checkout)?.status)
    }

    @Test fun exitClosesTheSession() {
        mac.connect()
        attach()
        mac.receive(ClientMessage.Prompt(checkout, "/exit"))
        settle()
        assertNull(row(checkout))
        assertEquals(RemoteTerminalState.Ended, sent.filterIsInstance<ServerMessage.Terminal>().last().state)
    }

    @Test fun scrollingStopsAtBothEnds() {
        attach(rows = 8)
        val bottom = screen()
        mac.receive(ClientMessage.Scroll(1, up = true, lines = 1000))
        assertTrue(screen().contains("Redesign the checkout"))
        mac.receive(ClientMessage.Scroll(1, up = false, lines = 1000))
        assertEquals(bottom, screen())
    }

    @Test fun aDetachedPaneGetsNothing() {
        mac.receive(ClientMessage.Attach(1, checkout, 50, 24))
        mac.receive(ClientMessage.Detach(1))
        settle()
        assertTrue(frames.isEmpty())
    }

    @Test fun compassRunsCancelsAndKeepsThreeDays() {
        mac.connect()
        mac.receive(ClientMessage.CompassRun)
        assertTrue(queue.compass!!.isRunning)
        mac.receive(ClientMessage.CompassCancel)
        settle()
        assertEquals("✓ updated 09:00", queue.compass!!.activity)
        mac.receive(ClientMessage.CompassRun)
        settle()
        assertEquals("✓ updated 10:30", queue.compass!!.activity)

        fun page(day: String?): String? {
            mac.receive(ClientMessage.CompassPage(day))
            return (sent.last() as ServerMessage.CompassPage).html
        }
        assertTrue(page(null)!!.contains("2026-12-16"))
        assertNotNull(page("2026-12-14"))
        assertNull(page("2026-12-13"))
    }

    @Test fun linesBreakAtSpacesAndLongWordsAnywhere() {
        assertEquals(listOf("one two", "three"), DemoMac.wrap("one two three", 8))
        assertEquals(listOf("abcd", "ef"), DemoMac.wrap("abcdef", 4))
        assertEquals(listOf(""), DemoMac.wrap("", 4))
    }
}

package com.manhpham.agentterm

import android.os.Handler
import android.os.Looper
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.util.concurrent.atomic.AtomicBoolean
import org.json.JSONArray
import org.json.JSONObject

/** The Rust core. Everything the app shows comes from [state] and [screen]; everything it does goes in here. */
object Core {
    const val SHIFT = 1
    const val CONTROL = 2
    const val ALT = 4

    /** Keys that are not text, in the order the core numbers them. */
    enum class Key { ESCAPE, TAB, ENTER, BACKSPACE, DELETE, UP, DOWN, LEFT, RIGHT, HOME, END, PAGE_UP, PAGE_DOWN }

    init {
        System.loadLibrary("agentterm")
    }

    var current by mutableStateOf(State())
        private set
    var onScreen: (() -> Unit)? = null
    var onState: ((State) -> Unit)? = null

    private val main = Handler(Looper.getMainLooper())
    private val isStateDue = AtomicBoolean()
    private val isScreenDue = AtomicBoolean()

    @JvmStatic external fun start(folder: String, device: String)
    @JvmStatic external fun act(action: String, value: String?)
    @JvmStatic external fun create(command: String?, title: String?, folder: String?)
    @JvmStatic external fun open(session: Int)
    @JvmStatic external fun end(session: Int)
    @JvmStatic external fun resize(cols: Int, rows: Int)

    /** Places are in pixels from the first cell, whose size goes with them. */
    @JvmStatic external fun wheel(lines: Int, x: Float, y: Float, cellWidth: Float, cellHeight: Float)

    /** A finger that selects: down 0, up 1, moved 2, at a time in milliseconds. */
    @JvmStatic external fun select(action: Int, x: Float, y: Float, cellWidth: Float, cellHeight: Float, at: Long)
    @JvmStatic external fun selected(): String?
    @JvmStatic external fun linkAt(x: Float, y: Float, cellWidth: Float, cellHeight: Float): String?
    @JvmStatic external fun type(text: String, held: Int)
    @JvmStatic external fun screen(whole: Boolean): IntArray?
    @JvmStatic external fun clusters(): String
    @JvmStatic private external fun key(key: Int, held: Int)
    @JvmStatic private external fun state(): String

    fun press(key: Key, held: Int = 0) = key(key.ordinal, held)

    fun refresh() {
        current = State.read(JSONObject(state()))
        onState?.invoke(current)
    }

    /** Called by the core, on any thread. Many changes at once are drawn once. */
    @JvmStatic
    fun onChange(kind: Int) {
        if (kind == 0) {
            if (isStateDue.compareAndSet(false, true)) main.post { isStateDue.set(false); refresh() }
        } else if (isScreenDue.compareAndSet(false, true)) {
            main.post { isScreenDue.set(false); onScreen?.invoke() }
        }
    }
}

data class Computer(val id: String, val name: String)
/** How it looks is what a plugin says of it. */
data class Session(val id: Int, val title: String, val cwd: String, val isBusy: Boolean, val icon: String, val color: String?) {
    val folder get() = cwd.trimEnd('/').substringAfterLast('/')
}

/** What a plugin has to tell, about a session or not. */
data class Notice(
    val id: String,
    val session: Int?,
    val title: String,
    val text: String,
    val isQuestion: Boolean,
    val buttons: List<Pair<String, String>>,
    val input: String?,
    val since: Double,
)
/** Without a command it is a shell. */
data class Launcher(val title: String, val command: String?, val icon: String = "terminal", val color: String? = null)

private fun readNotice(json: JSONObject) = Notice(
    id = json.getString("id"),
    session = if (json.has("session")) json.getInt("session") else null,
    title = json.getString("title"),
    text = json.getString("text"),
    isQuestion = json.getBoolean("isQuestion"),
    buttons = json.list("buttons") { it.getString("title") to it.getString("action") },
    input = json.text("input"),
    since = json.getDouble("since"),
)

data class State(
    val computers: List<Computer> = emptyList(),
    val current: String? = null,
    val status: String = "idle",
    val message: String? = null,
    /** Pairing with another computer is under way, or why it failed. */
    val isPairing: Boolean = false,
    val pairProblem: String? = null,
    val sessions: List<Session> = emptyList(),
    val notices: List<Notice> = emptyList(),
    /** What the session on screen asks. */
    val asked: List<Notice> = emptyList(),
    val launchers: List<Launcher> = emptyList(),
    val views: List<View> = emptyList(),
    val contents: Map<String, List<Part>> = emptyMap(),
    /** The view a plugin wants seen, and which time that is. */
    val revealed: Pair<Int, String>? = null,
    val open: Int? = null,
    /** The one asked for, until it is there. */
    val opening: Int? = null,
    val isOurs: Boolean = false,
    val usedBy: String? = null,
    /** The folder of the computer that is looked into, to choose one. */
    val listing: Listing? = null,
) {
    val computer get() = computers.firstOrNull { it.id == current }
    val isConnected get() = status == "connected"
    /** Another session is on its way in the place of the one before: the terminal stays meanwhile. */
    val shown get() = open ?: opening

    companion object {
        fun read(json: JSONObject) = State(
            computers = json.list("computers") { Computer(it.getString("id"), it.getString("name")) },
            current = json.text("current"),
            status = json.getString("status"),
            message = json.text("message"),
            isPairing = json.optJSONObject("adding")?.isNull("problem") == true,
            pairProblem = json.optJSONObject("adding")?.text("problem"),
            sessions = json.list("sessions") {
                val look = it.optJSONObject("look")
                Session(
                    id = it.getInt("id"),
                    title = it.getString("title"),
                    cwd = it.getString("cwd"),
                    isBusy = look?.optBoolean("isBusy") == true,
                    icon = look?.optString("icon") ?: "terminal",
                    color = look?.optString("color"),
                )
            },
            notices = json.list("notices", ::readNotice),
            asked = json.list("asked", ::readNotice),
            launchers = json.list("launchers") { Launcher(it.getString("title"), it.getString("command"), it.optString("icon"), it.optString("color")) },
            views = json.list("views") { View(it.getString("id"), it.getString("title"), it.optString("icon"), it.getString("area") == "center") },
            contents = json.getJSONObject("contents").let { all ->
                all.keys().asSequence().associateWith { view -> readParts(all.getJSONArray(view)) }
            },
            revealed = json.optJSONArray("revealed")?.let { it.getInt(0) to it.getString(1) },
            open = if (json.isNull("open")) null else json.getInt("open"),
            opening = if (json.isNull("opening")) null else json.getInt("opening"),
            isOurs = json.getBoolean("isOurs"),
            usedBy = json.text("usedBy"),
            listing = json.optJSONObject("listing")?.let {
                val folders = it.getJSONArray("folders")
                Listing(it.getString("path"), if (it.has("parent")) it.text("parent") else null, List(folders.length()) { at -> folders.getString(at) })
            },
        )

    }
}

fun JSONObject.text(name: String): String? = if (isNull(name)) null else getString(name)
fun <T> JSONObject.list(name: String, read: (JSONObject) -> T): List<T> = getJSONArray(name).list(read)
fun <T> JSONArray.list(read: (JSONObject) -> T): List<T> = List(length()) { read(getJSONObject(it)) }

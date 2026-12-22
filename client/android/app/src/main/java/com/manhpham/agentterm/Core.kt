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
    @JvmStatic external fun create(command: String?, title: String?, cwd: String?)
    @JvmStatic external fun open(session: Int)
    @JvmStatic external fun end(session: Int)
    @JvmStatic external fun resize(cols: Int, rows: Int)
    @JvmStatic external fun scroll(lines: Int)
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
data class Session(val id: Int, val title: String, val cwd: String, val agent: String?, val isWorking: Boolean)

/** A session an agent wants the user in: for a "permission", an "answer", or "nothing" when it is done. */
data class Attention(
    val session: Int,
    val title: String,
    val wants: String,
    val text: String,
    val choices: List<String>,
    val canAllow: Boolean,
    val since: Double,
) {
    val label
        get() = when (wants) {
            "permission" -> R.string.wants_permission
            "answer" -> R.string.wants_answer
            else -> R.string.is_done
        }
}
data class Agent(val id: String, val name: String, val isInstalled: Boolean)
data class Directory(val path: String, val parent: String?, val folders: List<String>) {
    fun child(name: String) = if (path.endsWith("/")) path + name else "$path/$name"
}

data class State(
    val computers: List<Computer> = emptyList(),
    val current: String? = null,
    val status: String = "idle",
    val message: String? = null,
    val sessions: List<Session> = emptyList(),
    val attention: List<Attention> = emptyList(),
    val folders: List<String> = emptyList(),
    val agents: List<Agent> = emptyList(),
    val directory: Directory? = null,
    val open: Int? = null,
    val isOurs: Boolean = false,
    val usedBy: String? = null,
) {
    val computer get() = computers.firstOrNull { it.id == current }
    val isConnected get() = status == "connected"

    companion object {
        fun read(json: JSONObject) = State(
            computers = json.list("computers") { Computer(it.getString("id"), it.getString("name")) },
            current = json.text("current"),
            status = json.getString("status"),
            message = json.text("message"),
            sessions = json.list("sessions") {
                Session(it.getInt("id"), it.getString("title"), it.getString("cwd"), it.text("agent"), it.optJSONObject("agentState")?.has("working") == true)
            },
            attention = json.list("attention") {
                Attention(
                    session = it.getInt("session"),
                    title = it.getString("title"),
                    wants = it.getString("wants"),
                    text = it.getString("text"),
                    choices = it.getJSONArray("choices").let { all -> List(all.length()) { n -> all.getString(n) } },
                    canAllow = it.getBoolean("canAllow"),
                    since = it.getDouble("since"),
                )
            },
            folders = json.getJSONArray("folders").let { all -> List(all.length()) { all.getString(it) } },
            agents = json.list("agents") { Agent(it.getString("id"), it.getString("name"), it.text("path") != null) },
            directory = json.optJSONObject("directory")?.let {
                val folders = it.getJSONArray("folders")
                Directory(it.getString("path"), it.text("parent"), List(folders.length()) { n -> folders.getString(n) })
            },
            open = if (json.isNull("open")) null else json.getInt("open"),
            isOurs = json.getBoolean("isOurs"),
            usedBy = json.text("usedBy"),
        )

        private fun JSONObject.text(name: String) = if (isNull(name)) null else getString(name)
        private fun <T> JSONObject.list(name: String, read: (JSONObject) -> T): List<T> =
            getJSONArray(name).let { all: JSONArray -> List(all.length()) { read(all.getJSONObject(it)) } }
    }
}

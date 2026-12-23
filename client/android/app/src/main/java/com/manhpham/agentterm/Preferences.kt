package com.manhpham.agentterm

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONArray

/** What the user chose on this device: how the terminal looks, and the folders of each computer. */
object Preferences {
    const val USUAL_FONT_SIZE = 13f
    val FONT_SIZES = 6f..32f
    private const val MOST_RECENT = 8
    private const val FONT_SIZE = "fontSize"
    private const val CURSOR = "cursor"
    private const val BLINKS = "blinks"

    /** As the core numbers them. */
    enum class Cursor(val style: Int) { BLOCK(1), UNDERLINE(2), BAR(0) }

    private lateinit var terminal: SharedPreferences
    private lateinit var folders: SharedPreferences

    /** Read by what shows a folder, so that it is drawn again. */
    private var folderChanges by mutableIntStateOf(0)

    var fontSize by mutableFloatStateOf(USUAL_FONT_SIZE)
        private set
    var cursor by mutableStateOf(Cursor.BLOCK)
        private set
    var blinks by mutableStateOf(true)
        private set

    fun start(context: Context) {
        terminal = context.getSharedPreferences("terminal", Context.MODE_PRIVATE)
        folders = context.getSharedPreferences("folders", Context.MODE_PRIVATE)
        fontSize = terminal.getFloat(FONT_SIZE, USUAL_FONT_SIZE)
        cursor = Cursor.entries.firstOrNull { it.name == terminal.getString(CURSOR, null) } ?: Cursor.BLOCK
        blinks = terminal.getBoolean(BLINKS, true)
        Core.act("setCursor", cursor.style.toString())
    }

    fun changeFontSize(size: Float) {
        fontSize = size.coerceIn(FONT_SIZES)
        terminal.edit().putFloat(FONT_SIZE, fontSize).apply()
    }

    fun changeCursor(shape: Cursor) {
        cursor = shape
        terminal.edit().putString(CURSOR, shape.name).apply()
        Core.act("setCursor", shape.style.toString())
    }

    fun changeBlinks(does: Boolean) {
        blinks = does
        terminal.edit().putBoolean(BLINKS, does).apply()
    }

    /** The one to work in: terminals and agents start there. Chosen once for each computer, and kept. */
    fun folderOn(computer: String): String? {
        folderChanges
        return folders.getString("$computer/now", null)
    }

    fun recentOn(computer: String): List<String> {
        folderChanges
        val known = JSONArray(folders.getString("$computer/recent", null) ?: return emptyList())
        return List(known.length()) { known.getString(it) }
    }

    fun workIn(computer: String, folder: String) {
        val recent = listOf(folder) + recentOn(computer).filterNot { it.equals(folder, ignoreCase = true) }
        folders.edit()
            .putString("$computer/now", folder)
            .putString("$computer/recent", JSONArray(recent.take(MOST_RECENT)).toString())
            .apply()
        folderChanges++
    }

    fun forgetFolder(computer: String, folder: String) {
        val edit = folders.edit().putString("$computer/recent", JSONArray(recentOn(computer) - folder).toString())
        if (folderOn(computer) == folder) edit.remove("$computer/now")
        edit.apply()
        folderChanges++
    }

    fun forgetComputer(computer: String) {
        folders.edit().remove("$computer/now").remove("$computer/recent").apply()
        folderChanges++
    }
}

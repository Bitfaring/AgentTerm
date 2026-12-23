package com.manhpham.agentterm

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val dark = SystemBarStyle.dark(TerminalView.BACKGROUND)
        enableEdgeToEdge(dark, dark)
        if (savedInstanceState == null && !pairFrom(intent)) connectToTheLast()
        if (savedInstanceState == null) openFrom(intent)
        setContent { AgentTermTheme { Root() } }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        pairFrom(intent)
        openFrom(intent)
    }

    override fun onStart() {
        super.onStart()
        Core.act("inFront", "true")
        // The user may have been in the system's settings.
        Notices.checkAllowed()
        Notices.follow(Core.current)
    }

    override fun onStop() {
        Core.act("inFront", "false")
        super.onStop()
    }

    /** What a notification was about. */
    private fun openFrom(intent: Intent) {
        val session = intent.getIntExtra(SESSION, -1)
        if (session < 0) return
        Pages.close()
        Folders.close()
        Options.isOpen = false
        if (Core.current.open != session) Core.open(session)
    }

    private fun pairFrom(intent: Intent): Boolean {
        val link = intent.takeIf { it.action == Intent.ACTION_VIEW }?.dataString ?: return false
        Core.act("pair", link)
        return true
    }

    companion object {
        const val SESSION = "session"
    }
}

@Composable
private fun AgentTermTheme(content: @Composable () -> Unit) {
    val colors = darkColorScheme(
        primary = Color(0xFF7EE787),
        onPrimary = Color(0xFF04260F),
        primaryContainer = Color(0xFF1B3A26),
        onPrimaryContainer = Color(0xFFB8F5C2),
        secondaryContainer = Color(0xFF1B3A26),
        onSecondaryContainer = Color(0xFFB8F5C2),
        background = Color(TerminalView.BACKGROUND),
        surface = Color(TerminalView.BACKGROUND),
        surfaceContainer = Color(0xFF161B22),
        surfaceContainerHigh = Color(0xFF1C232C),
        surfaceContainerHighest = Color(0xFF242C37),
        onBackground = Color(0xFFE6EDF3),
        onSurface = Color(0xFFE6EDF3),
        onSurfaceVariant = Color(0xFF9BA7B4),
        outline = Color(0xFF3B4552),
        outlineVariant = Color(0xFF262E38),
    )
    MaterialTheme(colorScheme = colors) { Surface(color = colors.background, content = content) }
}

@Composable
private fun Root() {
    val state = Core.current
    LaunchedEffect(state.revealed) { Pages.follow(state) }
    val page = Pages.shown(state)
    val isChoosing = Folders.isOpen && state.isConnected
    // Gone back to the computers, or the connection is lost: it is asked again when needed.
    LaunchedEffect(isChoosing) { if (!isChoosing && Folders.isOpen) Folders.close() }
    when {
        Options.isOpen -> {
            BackHandler { Options.isOpen = false }
            OptionsScreen()
        }
        isChoosing -> {
            BackHandler { Folders.close() }
            FoldersScreen(state)
        }
        page != null -> {
            BackHandler { Pages.back() }
            ViewScreen(state, page)
        }
        state.open != null -> {
            BackHandler { Core.act("close", null) }
            TerminalScreen(state)
        }
        state.computer != null -> {
            BackHandler(state.computers.size > 1) { Core.act("disconnect", null) }
            ComputerScreen(state)
        }
        else -> ComputersScreen(state)
    }
    // While it is connecting, why it cannot is said on the screen itself.
    state.message?.takeIf { state.status != "connecting" || state.computer == null }?.let { Said(it, "dismiss") }
    state.pairProblem?.let { Said(it, "cancelPair") }
}

/** [done] is what the core is told once it was read. */
@Composable
private fun Said(message: String, done: String) {
    AlertDialog(
        onDismissRequest = { Core.act(done, null) },
        confirmButton = { TextButton({ Core.act(done, null) }) { Text(stringResource(R.string.ok)) } },
        text = { Text(message) },
    )
}

package com.manhpham.agentterm

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp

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
private fun Root() = Box(Modifier.fillMaxSize()) {
    val state = Core.current
    LaunchedEffect(state.revealed) { Pages.follow(state) }
    val page = Pages.shown(state)
    val isChoosing = Folders.isOpen && state.isConnected
    // Gone back to the computers, or the connection is lost: it is asked again when needed.
    LaunchedEffect(isChoosing) { if (!isChoosing && Folders.isOpen) Folders.close() }
    when {
        Options.isOpen -> {
            BackHandler { Options.isOpen = false }
            OptionsScreen(state)
        }
        isChoosing -> {
            BackHandler { Folders.close() }
            FoldersScreen(state)
        }
        page != null -> {
            BackHandler { Pages.back() }
            ViewScreen(state, page)
        }
        state.shown != null -> {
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

/** What failed, and why, over the screen it failed on. [done] is what the core is told once it was read. */
@Composable
private fun BoxScope.Said(message: String, done: String) = Surface(
    Modifier.align(Alignment.TopCenter).safeDrawingPadding().padding(horizontal = 12.dp, vertical = 4.dp).widthIn(max = 480.dp).fillMaxWidth(),
    RoundedCornerShape(12.dp),
    MaterialTheme.colorScheme.surfaceContainer,
    border = BorderStroke(1.dp, Palette.Edge),
    shadowElevation = 8.dp,
) {
    Row(Modifier.height(IntrinsicSize.Min), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.width(3.dp).fillMaxHeight().background(Palette.Orange))
        Text(message, Modifier.weight(1f).padding(start = 16.dp, top = 12.dp, bottom = 12.dp))
        IconButton({ Core.act(done, null) }) { Icons.Named("close", Palette.Dim, 16.dp, label = stringResource(R.string.hide)) }
    }
}

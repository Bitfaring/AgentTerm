package com.manhpham.agentterm

import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.provider.Settings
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val dark = SystemBarStyle.dark(TerminalView.BACKGROUND)
        enableEdgeToEdge(dark, dark)
        val name = Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL
        Core.start(filesDir.path, name)
        Core.refresh()
        if (savedInstanceState == null && !pairFrom(intent) && Core.current.status == "idle") {
            // The one used last is what the app is opened for.
            Core.current.computers.lastOrNull()?.let { Core.act("connect", it.id) }
        }
        setContent { AgentTermTheme { Root() } }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        pairFrom(intent)
    }

    private fun pairFrom(intent: Intent): Boolean {
        val link = intent.takeIf { it.action == Intent.ACTION_VIEW }?.dataString ?: return false
        Core.act("pair", link)
        return true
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
    when {
        state.open != null -> {
            BackHandler { Core.act("close", null) }
            TerminalScreen(state)
        }
        state.directory != null -> {
            BackHandler { Core.act("leaveDirectory", null) }
            DirectoryScreen(state.directory)
        }
        state.computer != null -> {
            BackHandler(state.computers.size > 1) { Core.act("disconnect", null) }
            ComputerScreen(state)
        }
        else -> ComputersScreen(state)
    }
    // While it is connecting, why it cannot is said on the screen itself.
    state.message?.takeIf { state.status != "connecting" || state.computer == null }?.let { message ->
        AlertDialog(
            onDismissRequest = { Core.act("dismiss", null) },
            confirmButton = { TextButton({ Core.act("dismiss", null) }) { Text(stringResource(R.string.ok)) } },
            text = { Text(message) },
        )
    }
}

package com.manhpham.agentterm

import android.Manifest
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import com.manhpham.agentterm.Core.Key

@Composable
private fun Title(text: String, style: TextStyle = MaterialTheme.typography.headlineMedium) =
    Text(text, style = style, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)

@Composable
fun SectionTitle(text: String) = Text(
    text,
    Modifier.padding(top = 24.dp, bottom = 8.dp),
    style = MaterialTheme.typography.titleSmall,
    color = MaterialTheme.colorScheme.onSurfaceVariant,
)

@Composable
private fun Item(title: String, detail: String?, onClick: () -> Unit, icon: Pair<String, Color>, mark: Pair<String, Color>? = null, end: @Composable () -> Unit = {}) {
    Surface(
        onClick = onClick,
        modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
    ) {
        Row(Modifier.padding(start = 16.dp, top = 12.dp, bottom = 12.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Icons.Named(icon.first, icon.second, 24.dp)
            Column(Modifier.weight(1f).padding(start = 14.dp)) {
                Text(title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                mark?.let { (text, color) -> Text(text, style = MaterialTheme.typography.bodyMedium, color = color) }
                detail?.let {
                    Text(
                        it,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.StartEllipsis,
                    )
                }
            }
            end()
        }
    }
}

/** A menu of one action, which is asked about before it is done. */
@Composable
private fun CarefulMenu(action: String, question: String, detail: String, onConfirm: () -> Unit) {
    var isOpen by remember { mutableStateOf(false) }
    var isAsking by remember { mutableStateOf(false) }
    val more = stringResource(R.string.more)
    Box {
        TextButton({ isOpen = true }, Modifier.semantics { contentDescription = more }) { Text("⋮") }
        DropdownMenu(isOpen, { isOpen = false }) {
            DropdownMenuItem({ Text(action) }, { isOpen = false; isAsking = true })
        }
    }
    if (isAsking) {
        AlertDialog(
            onDismissRequest = { isAsking = false },
            confirmButton = { TextButton({ isAsking = false; onConfirm() }) { Text(action) } },
            dismissButton = { TextButton({ isAsking = false }) { Text(stringResource(R.string.cancel)) } },
            title = { Text(question) },
            text = { Text(detail) },
        )
    }
}

@Composable
fun ComputersScreen(state: State) {
    Column(
        Modifier.fillMaxSize().safeDrawingPadding().imePadding().verticalScroll(rememberScrollState()).padding(20.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) { Title("AgentTerm") }
            OptionsButton()
        }
        Text(stringResource(R.string.tagline), color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (state.computers.isNotEmpty()) {
            SectionTitle(stringResource(R.string.computers))
            state.computers.forEach { computer ->
                Item(computer.name, null, { Core.act("connect", computer.id) }, "computer" to Palette.Blue) {
                    val name = computer.name
                    CarefulMenu(stringResource(R.string.forget), stringResource(R.string.forget_question, name), stringResource(R.string.forget_warning, name)) {
                        Core.act("forget", computer.id)
                        Preferences.forgetComputer(computer.id)
                    }
                }
            }
        }
        SectionTitle(stringResource(R.string.pair_title))
        PairCard(state.isPairing)
    }
}

@Composable
private fun OptionsButton() = IconButton({ Options.isOpen = true }) {
    Icons.Named("settings", Palette.Blue, 24.dp, label = stringResource(R.string.settings))
}

@Composable
private fun PairCard(isPairing: Boolean) {
    val context = LocalContext.current
    var link by rememberSaveable { mutableStateOf("") }
    Surface(shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
        Column(Modifier.fillMaxWidth().padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(stringResource(R.string.pair_steps), color = MaterialTheme.colorScheme.onSurfaceVariant)
            MainButton(
                onClick = {
                    val options = GmsBarcodeScannerOptions.Builder().setBarcodeFormats(Barcode.FORMAT_QR_CODE).build()
                    GmsBarcodeScanning.getClient(context, options).startScan()
                        .addOnSuccessListener { code -> code.rawValue?.let { Core.act("pair", it) } }
                        .addOnFailureListener { android.widget.Toast.makeText(context, it.localizedMessage, android.widget.Toast.LENGTH_LONG).show() }
                },
                enabled = !isPairing,
                modifier = Modifier.fillMaxWidth().height(52.dp),
            ) {
                Icons.Named("qr", Color.White, 20.dp, Modifier.padding(end = 10.dp))
                Text(stringResource(if (isPairing) R.string.pairing else R.string.scan))
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(link, { link = it }, Modifier.weight(1f), singleLine = true, label = { Text(stringResource(R.string.paste_link)) })
                TextButton({ Core.act("pair", link); link = "" }, enabled = link.isNotBlank() && !isPairing) { Text(stringResource(R.string.pair)) }
            }
        }
    }
}

@Composable
fun ComputerScreen(state: State) {
    Column(Modifier.fillMaxSize().safeDrawingPadding()) {
        Row(Modifier.padding(start = 20.dp, top = 12.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Title(state.computer?.name.orEmpty(), MaterialTheme.typography.headlineSmall)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    val color = if (state.isConnected) Palette.Green else Palette.Orange
                    Surface(Modifier.size(8.dp), CircleShape, color) {}
                    val status = if (state.isConnected) stringResource(R.string.connected) else state.message ?: stringResource(R.string.connecting)
                    Text(status, Modifier.padding(start = 8.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            TextButton({ Pages.close(); Core.act("disconnect", null) }) { Text(stringResource(R.string.computers)) }
            OptionsButton()
        }
        ViewChips(state, null, Modifier.padding(horizontal = 20.dp))
        LazyColumn(Modifier.weight(1f).padding(horizontal = 20.dp)) {
            if (state.isConnected && Notices.isWanted && !Notices.isAllowed) item { NoticesCard() }
            items(Questions.of(state), key = { "question/${it.id}" }) { QuestionCard(it, Modifier.padding(top = 12.dp)) }
            item { SectionTitle(stringResource(R.string.sessions)) }
            if (state.sessions.isEmpty()) {
                item { Text(stringResource(R.string.no_sessions), color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
            items(state.sessions, key = { it.id }) { session ->
                val notice = state.notices.firstOrNull { it.session == session.id }
                val mark = when {
                    notice != null -> notice.title to if (notice.isQuestion) Palette.Yellow else Palette.Green
                    session.isBusy -> stringResource(R.string.is_working) to MaterialTheme.colorScheme.onSurfaceVariant
                    else -> null
                }
                Item(session.title, session.cwd, { Core.open(session.id) }, session.icon to (Palette.named(session.color) ?: Palette.Dim), mark) {
                    CarefulMenu(
                        stringResource(R.string.end_session), stringResource(R.string.end_question, session.title), stringResource(R.string.end_warning),
                    ) { Core.end(session.id) }
                }
            }
        }
        if (state.isConnected) StartPanel(state)
    }
}

/** Asked in our words first: the system asks once, and hardly ever again. */
@Composable
private fun NoticesCard() {
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { isAllowed ->
        Notices.checkAllowed()
        Notices.want(isAllowed)
    }
    Surface(Modifier.padding(top = 16.dp), shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
        Column(Modifier.fillMaxWidth().padding(start = 20.dp, top = 16.dp, end = 12.dp, bottom = 8.dp)) {
            Text(stringResource(R.string.notices_title), style = MaterialTheme.typography.titleMedium)
            Text(stringResource(R.string.notices_reason), Modifier.padding(top = 4.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                TextButton({ Notices.want(false) }) { Text(stringResource(R.string.not_now)) }
                TextButton({ if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) ask.launch(Manifest.permission.POST_NOTIFICATIONS) }) {
                    Text(stringResource(R.string.turn_on))
                }
            }
        }
    }
}

@Composable
fun NoticesSwitch() {
    val context = LocalContext.current
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { isAllowed ->
        Notices.checkAllowed()
        Notices.want(isAllowed)
        // Refused before: only the system's settings help now.
        if (!isAllowed) {
            val settings = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
            context.startActivity(settings)
        }
    }
    Row(Modifier.fillMaxWidth().padding(top = 24.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).padding(end = 16.dp)) {
            Text(stringResource(R.string.notices), style = MaterialTheme.typography.titleMedium)
            Text(stringResource(R.string.notices_reason), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Switch(Notices.isOn, { wanted ->
            if (wanted && !Notices.isAllowed && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                ask.launch(Manifest.permission.POST_NOTIFICATIONS)
            } else {
                Notices.want(wanted)
            }
        })
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun StartPanel(state: State) {
    Surface(color = Palette.Chrome) {
        Column(Modifier.fillMaxWidth().padding(20.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val folder = state.current?.let { Preferences.folderOn(it) }
            FolderButton(folder)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val terminal = stringResource(R.string.terminal)
                MainButton({ Folders.start(Launcher(terminal, null), folder) }) {
                    Icons.Named("terminal", Color.White, 18.dp, Modifier.padding(end = 8.dp))
                    Text(terminal)
                }
                state.launchers.forEach { launcher ->
                    val tint = Palette.named(launcher.color) ?: Palette.Dim
                    FilledTonalButton(
                        { Folders.start(launcher, folder) },
                        colors = ButtonDefaults.filledTonalButtonColors(containerColor = tint.copy(alpha = 0.25f)),
                        contentPadding = PaddingValues(horizontal = 20.dp, vertical = 8.dp),
                    ) {
                        Icons.Named(launcher.icon, Palette.Text, 18.dp, Modifier.padding(end = 8.dp))
                        Text(launcher.title)
                    }
                }
            }
        }
    }
}

/** Where what is started starts, and what changes it. */
@Composable
private fun FolderButton(folder: String?) {
    Surface(
        onClick = { Folders.open() },
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(12.dp),
        color = Palette.Raised,
    ) {
        Row(Modifier.padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Icons.Named("folder", Palette.Blue, 22.dp)
            Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                Text(folder?.let(::nameOf) ?: stringResource(R.string.open_folder), maxLines = 1, overflow = TextOverflow.Ellipsis)
                folder?.let {
                    Text(
                        it,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.StartEllipsis,
                    )
                }
            }
            Icons.Named("right", Palette.Dim, 16.dp)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun TerminalScreen(state: State) {
    val session = state.sessions.firstOrNull { it.id == state.open }
    var held by remember { mutableIntStateOf(0) }
    val back = stringResource(R.string.back)
    // On its side, a phone's keyboard leaves room for little else.
    val isCramped = LocalConfiguration.current.screenHeightDp < 480 && WindowInsets.isImeVisible
    Column(Modifier.fillMaxSize().safeDrawingPadding().imePadding()) {
        if (!isCramped) Row(Modifier.fillMaxWidth().height(44.dp), verticalAlignment = Alignment.CenterVertically) {
            TextButton({ Core.act("close", null) }, Modifier.semantics { contentDescription = back }) { Text("‹", style = MaterialTheme.typography.titleLarge) }
            Text(session?.title.orEmpty(), Modifier.weight(1f), style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (!state.isConnected) {
                Text(stringResource(R.string.connecting), Modifier.padding(end = 16.dp), color = Palette.Orange, style = MaterialTheme.typography.bodySmall)
            }
            ViewMenu(state)
        }
        if (state.isConnected && !state.isOurs) {
            Row(
                Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val by = state.usedBy ?: stringResource(R.string.another_device)
                Text(stringResource(R.string.used_by, by), Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                TextButton({ Core.act("takeControl", null) }) { Text(stringResource(R.string.use_here)) }
            }
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            AndroidView(
                factory = { context ->
                    TerminalView(context, object : TerminalView.HeldKeys {
                        override fun take() = held.also { held = 0 }
                    })
                },
                modifier = Modifier.fillMaxSize(),
            )
            // Over it: a terminal of another size each time something is asked would be in the way.
            Questions.of(state).firstOrNull()?.let { question ->
                QuestionCard(question, Modifier.align(Alignment.TopCenter).widthIn(max = 480.dp).padding(8.dp))
            }
        }
        KeyRow(held, { held = held xor it }, { held.also { held = 0 } })
    }
}

/** What a phone's keyboard lacks. Control and Alt hold for the next key. */
@Composable
private fun KeyRow(held: Int, onHold: (Int) -> Unit, take: () -> Int) {
    val context = LocalContext.current
    val paste = stringResource(R.string.paste)
    Row(Modifier.fillMaxWidth().background(Palette.Chrome).horizontalScroll(rememberScrollState()).padding(4.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        KeyButton("esc") { Core.press(Key.ESCAPE, take()) }
        KeyButton("tab") { Core.press(Key.TAB, take()) }
        KeyButton("⇧tab") { Core.press(Key.TAB, take() or Core.SHIFT) }
        KeyButton("ctrl", held and Core.CONTROL != 0) { onHold(Core.CONTROL) }
        KeyButton("alt", held and Core.ALT != 0) { onHold(Core.ALT) }
        KeyButton("^C") { Core.type("c", Core.CONTROL) }
        KeyButton("←") { Core.press(Key.LEFT, take()) }
        KeyButton("↑") { Core.press(Key.UP, take()) }
        KeyButton("↓") { Core.press(Key.DOWN, take()) }
        KeyButton("→") { Core.press(Key.RIGHT, take()) }
        KeyButton(paste) {
            val clipboard = context.getSystemService(android.content.ClipboardManager::class.java)
            clipboard.primaryClip?.getItemAt(0)?.coerceToText(context)?.let { Core.act("paste", it.toString()) }
        }
        listOf("|", "/", "~", "-", "_").forEach { symbol -> KeyButton(symbol) { Core.type(symbol, take()) } }
        KeyButton("home") { Core.press(Key.HOME, take()) }
        KeyButton("end") { Core.press(Key.END, take()) }
        KeyButton("pgup") { Core.press(Key.PAGE_UP, take()) }
        KeyButton("pgdn") { Core.press(Key.PAGE_DOWN, take()) }
    }
}

@Composable
private fun KeyButton(label: String, isHeld: Boolean = false, onClick: () -> Unit) {
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(10.dp),
        color = if (isHeld) Palette.Main else Palette.Raised,
    ) {
        Box(Modifier.height(42.dp).widthIn(min = 44.dp).padding(horizontal = 10.dp), Alignment.Center) {
            Text(label, style = MaterialTheme.typography.labelLarge)
        }
    }
}

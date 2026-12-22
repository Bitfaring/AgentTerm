package com.manhpham.agentterm

import android.Manifest
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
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
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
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
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import com.manhpham.agentterm.Core.Key

val Waiting = Color(0xFFE3B341)

@Composable
private fun Title(text: String) =
    Text(text, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold)

@Composable
private fun SectionTitle(text: String) = Text(
    text,
    Modifier.padding(top = 24.dp, bottom = 8.dp),
    style = MaterialTheme.typography.titleSmall,
    color = MaterialTheme.colorScheme.onSurfaceVariant,
)

@Composable
private fun Item(title: String, detail: String?, onClick: () -> Unit, mark: Pair<String, Color>? = null, end: @Composable () -> Unit = {}) {
    Surface(
        onClick = onClick,
        modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
    ) {
        Row(Modifier.padding(start = 16.dp, top = 12.dp, bottom = 12.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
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
private fun CarefulMenu(action: String, question: String, onConfirm: () -> Unit) {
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
            text = { Text(question) },
        )
    }
}

@Composable
fun ComputersScreen(state: State) {
    Column(
        Modifier.fillMaxSize().safeDrawingPadding().imePadding().verticalScroll(rememberScrollState()).padding(20.dp),
    ) {
        Title("AgentTerm")
        Text(stringResource(R.string.tagline), color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (state.computers.isNotEmpty()) {
            SectionTitle(stringResource(R.string.computers))
            state.computers.forEach { computer ->
                Item(computer.name, null, { Core.act("connect", computer.id) }) {
                    CarefulMenu(stringResource(R.string.forget), stringResource(R.string.forget_question, computer.name)) {
                        Core.act("forget", computer.id)
                    }
                }
            }
        }
        SectionTitle(stringResource(R.string.pair_title))
        PairCard(isPairing = state.status == "connecting")
        if (state.computers.isNotEmpty()) NoticesSwitch()
    }
}

@Composable
private fun PairCard(isPairing: Boolean) {
    val context = LocalContext.current
    var link by rememberSaveable { mutableStateOf("") }
    Surface(shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
        Column(Modifier.fillMaxWidth().padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(stringResource(R.string.pair_steps), color = MaterialTheme.colorScheme.onSurfaceVariant)
            Button(
                onClick = {
                    val options = GmsBarcodeScannerOptions.Builder().setBarcodeFormats(Barcode.FORMAT_QR_CODE).build()
                    GmsBarcodeScanning.getClient(context, options).startScan()
                        .addOnSuccessListener { code -> code.rawValue?.let { Core.act("pair", it) } }
                        .addOnFailureListener { android.widget.Toast.makeText(context, it.localizedMessage, android.widget.Toast.LENGTH_LONG).show() }
                },
                enabled = !isPairing,
                modifier = Modifier.fillMaxWidth().height(52.dp),
            ) { Text(stringResource(if (isPairing) R.string.connecting else R.string.scan)) }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(link, { link = it }, Modifier.weight(1f), singleLine = true, label = { Text(stringResource(R.string.paste_link)) })
                TextButton({ Core.act("pair", link); link = "" }, enabled = link.isNotBlank() && !isPairing) { Text(stringResource(R.string.pair)) }
            }
        }
    }
}

@Composable
fun ComputerScreen(state: State) {
    var folder by rememberSaveable(state.current) { mutableStateOf<String?>(null) }
    Column(Modifier.fillMaxSize().safeDrawingPadding()) {
        Row(Modifier.padding(start = 20.dp, top = 12.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Title(state.computer?.name.orEmpty())
                Row(verticalAlignment = Alignment.CenterVertically) {
                    val color = if (state.isConnected) MaterialTheme.colorScheme.primary else Waiting
                    Surface(Modifier.size(8.dp), CircleShape, color) {}
                    val status = if (state.isConnected) stringResource(R.string.connected) else state.message ?: stringResource(R.string.connecting)
                    Text(status, Modifier.padding(start = 8.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            TextButton({ Pages.close(); Core.act("disconnect", null) }) { Text(stringResource(R.string.computers)) }
        }
        ViewChips(state, null, Modifier.padding(horizontal = 20.dp))
        LazyColumn(Modifier.weight(1f).padding(horizontal = 20.dp)) {
            if (state.isConnected && Notices.isWanted && !Notices.isAllowed) item { NoticesCard() }
            item { SectionTitle(stringResource(R.string.sessions)) }
            if (state.sessions.isEmpty()) {
                item { Text(stringResource(R.string.no_sessions), color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
            items(state.sessions, key = { it.id }) { session ->
                val notice = state.notices.firstOrNull { it.session == session.id }
                val mark = when {
                    notice != null -> notice.title to if (notice.isQuestion) Waiting else MaterialTheme.colorScheme.primary
                    session.isBusy -> stringResource(R.string.is_working) to MaterialTheme.colorScheme.onSurfaceVariant
                    else -> null
                }
                Item(session.title, session.cwd, { Core.open(session.id) }, mark) {
                    CarefulMenu(stringResource(R.string.end_session), stringResource(R.string.end_question, session.title)) { Core.end(session.id) }
                }
            }
        }
        if (state.isConnected) StartPanel(state, folder) { folder = it }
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
private fun NoticesSwitch() {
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
private fun StartPanel(state: State, folder: String?, onFolder: (String?) -> Unit) {
    Surface(color = MaterialTheme.colorScheme.surfaceContainer, shape = RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp)) {
        Column(Modifier.fillMaxWidth().padding(20.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(stringResource(R.string.start), style = MaterialTheme.typography.titleMedium)
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(folder == null, { onFolder(null) }, { Text(stringResource(R.string.home_folder)) })
                state.folders.forEach { path ->
                    FilterChip(folder == path, { onFolder(path) }, { Text(path.trimEnd('/').substringAfterLast('/')) })
                }
                FilterChip(false, { Core.act("listDirectory", folder) }, { Text(stringResource(R.string.other_folder)) })
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val terminal = stringResource(R.string.terminal)
                Button({ Core.create(null, null, folder) }) { Text(terminal) }
                state.launchers.forEach { launcher ->
                    FilledTonalButton({ Core.create(launcher.command, launcher.title, folder) }) { Text(launcher.title) }
                }
            }
        }
    }
}

@Composable
fun DirectoryScreen(directory: Directory) {
    Column(Modifier.fillMaxSize().safeDrawingPadding().padding(horizontal = 20.dp)) {
        Text(directory.path, Modifier.padding(vertical = 16.dp), style = MaterialTheme.typography.titleMedium, fontFamily = FontFamily.Monospace)
        LazyColumn(Modifier.weight(1f)) {
            directory.parent?.let { parent ->
                item { Text("..", Modifier.fillMaxWidth().clickable { Core.act("listDirectory", parent) }.padding(vertical = 14.dp)) }
            }
            items(directory.folders) { name ->
                Text(name, Modifier.fillMaxWidth().clickable { Core.act("listDirectory", directory.child(name)) }.padding(vertical = 14.dp))
            }
        }
        Row(Modifier.fillMaxWidth().padding(vertical = 12.dp), horizontalArrangement = Arrangement.End) {
            TextButton({ Core.act("leaveDirectory", null) }) { Text(stringResource(R.string.cancel)) }
            Spacer(Modifier.size(8.dp))
            Button({ Core.act("addFolder", directory.path); Core.act("leaveDirectory", null) }) { Text(stringResource(R.string.use_folder)) }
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
                Text(stringResource(R.string.connecting), Modifier.padding(end = 16.dp), color = Waiting, style = MaterialTheme.typography.bodySmall)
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
        AndroidView(
            factory = { context ->
                TerminalView(context, object : TerminalView.HeldKeys {
                    override fun take() = held.also { held = 0 }
                })
            },
            modifier = Modifier.weight(1f).fillMaxWidth(),
        )
        KeyRow(held, { held = held xor it }, { held.also { held = 0 } })
    }
}

/** What a phone's keyboard lacks. Control and Alt hold for the next key. */
@Composable
private fun KeyRow(held: Int, onHold: (Int) -> Unit, take: () -> Int) {
    val context = LocalContext.current
    val paste = stringResource(R.string.paste)
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(4.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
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
        color = if (isHeld) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.surfaceContainerHigh,
    ) {
        Box(Modifier.height(42.dp).widthIn(min = 44.dp).padding(horizontal = 10.dp), Alignment.Center) {
            Text(label, style = MaterialTheme.typography.labelLarge)
        }
    }
}

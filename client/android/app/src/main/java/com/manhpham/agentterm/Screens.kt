package com.manhpham.agentterm

import android.Manifest
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning

@Composable
fun SectionTitle(text: String) = Text(
    text,
    Modifier.padding(start = 4.dp, top = 24.dp, bottom = 8.dp),
    style = MaterialTheme.typography.titleSmall,
    color = MaterialTheme.colorScheme.onSurfaceVariant,
)

@Composable
fun Question(action: String, question: String, detail: String, onEnd: () -> Unit, onConfirm: () -> Unit) = AlertDialog(
    onDismissRequest = onEnd,
    confirmButton = { TextButton({ onEnd(); onConfirm() }) { Text(action) } },
    dismissButton = { TextButton(onEnd) { Text(stringResource(R.string.cancel)) } },
    title = { Text(question) },
    text = { Text(detail) },
)

private fun forget(computer: Computer) {
    Core.act("forget", computer.id)
    Preferences.forgetComputer(computer.id)
}

/** Asks whether to end the pairing with it. */
@Composable
fun ForgetQuestion(computer: Computer, onEnd: () -> Unit) = Question(
    stringResource(R.string.forget),
    stringResource(R.string.forget_question, computer.name),
    stringResource(R.string.forget_warning, computer.name),
    onEnd,
) { forget(computer) }

@Composable
fun ComputersScreen(state: State) {
    var leaving by remember { mutableStateOf<Computer?>(null) }
    Column(Modifier.fillMaxSize().safeDrawingPadding().imePadding().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
        Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), Arrangement.End) { OptionsButton() }
        Column(Modifier.padding(horizontal = 4.dp)) {
            BigTitle(if (state.computers.isEmpty()) "AgentTerm" else stringResource(R.string.computers))
            if (state.computers.isEmpty()) Text(stringResource(R.string.tagline), color = Palette.Dim)
        }
        if (state.computers.isNotEmpty()) {
            Card(Modifier.padding(top = 16.dp)) {
                state.computers.forEachIndexed { index, computer ->
                    if (index > 0) Line(54.dp)
                    Row(
                        Modifier.fillMaxWidth().clickable { Core.act("connect", computer.id) }.padding(start = 16.dp, top = 6.dp, end = 4.dp, bottom = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icons.Named("computer", Palette.Blue, 24.dp)
                        Text(computer.name, Modifier.weight(1f).padding(horizontal = 14.dp), style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        More { close ->
                            DropdownMenuItem({ Text(stringResource(R.string.forget)) }, { close(); leaving = computer }, leadingIcon = { Icons.Named("remove", Palette.Red) })
                        }
                    }
                }
            }
        }
        SectionTitle(stringResource(R.string.pair_title))
        PairCard(state.isPairing)
    }
    leaving?.let { ForgetQuestion(it) { leaving = null } }
}

@Composable
private fun OptionsButton() = RoundButton("settings", stringResource(R.string.settings)) { Options.isOpen = true }

@Composable
private fun PairCard(isPairing: Boolean) {
    val context = LocalContext.current
    var link by rememberSaveable { mutableStateOf("") }
    Card {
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
    LazyColumn(Modifier.fillMaxSize().safeDrawingPadding(), contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 24.dp)) {
        item {
            Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), Arrangement.spacedBy(10.dp, Alignment.End)) {
                OptionsButton()
                RoundButton("computer", stringResource(R.string.computers)) { Core.act("disconnect", null) }
            }
            Column(Modifier.padding(horizontal = 4.dp)) { BigTitle(state.computer?.name.orEmpty()) }
            if (!state.isConnected) Card(Modifier.padding(top = 12.dp)) {
                Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
                    Surface(Modifier.size(8.dp), CircleShape, Palette.Orange) {}
                    Text(state.message ?: stringResource(R.string.connecting), Modifier.padding(start = 12.dp), color = Palette.Dim)
                }
            }
        }
        if (state.isConnected && Notices.isWanted && !Notices.isAllowed) item { NoticesCard() }
        items(Questions.of(state), key = { "question/${it.id}" }) { QuestionCard(it, Modifier.padding(top = 12.dp)) }
        val places = Folders.of(state)
        if (places.isEmpty() && state.isConnected) {
            item { Text(stringResource(R.string.no_sessions), Modifier.padding(start = 4.dp, top = 20.dp), color = Palette.Dim) }
        }
        items(places, key = { "place/${Folders.keyOf(it.folder)}" }) { PlaceSection(state, it) }
        if (state.isConnected) item {
            Surface(
                Folders::open,
                Modifier.fillMaxWidth().padding(top = 24.dp),
                shape = RoundedCornerShape(CARD),
                color = Color.Transparent,
                border = BorderStroke(1.dp, Palette.Edge),
            ) {
                Row(Modifier.padding(14.dp), Arrangement.Center, Alignment.CenterVertically) {
                    Icons.Named("folder", Palette.Blue, 20.dp, Modifier.padding(end = 0.dp))
                    Text(stringResource(R.string.open_folder), Modifier.padding(start = 10.dp), color = Palette.Blue, style = MaterialTheme.typography.labelLarge)
                }
            }
        }
    }
}

/** A folder: what there is to see of it, its sessions, and what can be started in it. */
@Composable
private fun PlaceSection(state: State, place: Place) {
    val computer = state.current ?: return
    Row(Modifier.fillMaxWidth().padding(start = 4.dp, top = 24.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Icons.Named("folder", Palette.Blue, 20.dp)
        Text(nameOf(place.folder), Modifier.padding(start = 10.dp), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, maxLines = 1)
        val above = place.folder.trimEnd('/').substringBeforeLast('/', "")
        Text(above, Modifier.weight(1f).padding(horizontal = 10.dp), color = Palette.Faint, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.StartEllipsis)
        if (place.sessions.isEmpty()) {
            val label = stringResource(R.string.forget_folder)
            IconButton({ Preferences.forgetFolder(computer, place.folder) }, Modifier.size(28.dp)) { Icons.Named("close", Palette.Dim, 14.dp, label = label) }
        }
    }
    Card {
        val views = state.views.filter { !it.isOfCenter }
        place.sessions.firstOrNull()?.takeIf { views.isNotEmpty() && state.isConnected }?.let { session ->
            Row(
                Modifier.fillMaxWidth().clickable { Pages.showBeside(session.id, views.first().id) }.heightIn(min = 52.dp).padding(horizontal = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icons.Named("layers", Palette.Blue, 22.dp)
                Text(views.joinToString { it.title }, Modifier.weight(1f).padding(horizontal = 14.dp), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Icons.Named("right", Palette.Faint, 16.dp)
            }
            Line(50.dp)
        }
        place.sessions.forEach { session ->
            SessionRow(state, session)
            Line(50.dp)
        }
        LaunchGrid(state) { Folders.start(it, computer, place.folder) }
    }
}

@Composable
private fun SessionRow(state: State, session: Session) {
    var isEnding by remember { mutableStateOf(false) }
    val notice = state.notices.firstOrNull { it.session == session.id }
    Row(
        Modifier.fillMaxWidth().clickable(enabled = state.isConnected) { Core.open(session.id) }.heightIn(min = 56.dp).padding(start = 14.dp, end = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icons.Named(session.icon, Palette.named(session.color) ?: Palette.Dim, 22.dp)
        Column(Modifier.weight(1f).padding(horizontal = 14.dp)) {
            Text(session.title, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
            when {
                notice != null -> Text(notice.title, color = if (notice.isQuestion) Palette.Yellow else Palette.Green, style = MaterialTheme.typography.bodySmall)
                session.isBusy -> Text(stringResource(R.string.is_working), color = Palette.Dim, style = MaterialTheme.typography.bodySmall)
            }
        }
        More { close ->
            DropdownMenuItem({ Text(stringResource(R.string.end_session)) }, { close(); isEnding = true }, leadingIcon = { Icons.Named("close", Palette.Red) })
        }
    }
    if (isEnding) EndQuestion(session) { isEnding = false }
}

@Composable
fun EndQuestion(session: Session, onEnd: () -> Unit) = Question(
    stringResource(R.string.end_session), stringResource(R.string.end_question, session.title), stringResource(R.string.end_warning), onEnd,
) { Core.end(session.id) }

/** The agents there are, then a terminal: in the order a computer's own window has them. */
@Composable
fun launchersOf(state: State) = state.launchers + Launcher(stringResource(R.string.terminal), null)

/** Round buttons that share the width, so that all are in view. */
@Composable
private fun LaunchGrid(state: State, onStart: (Launcher) -> Unit) = Row(Modifier.fillMaxWidth().padding(start = 6.dp, top = 12.dp, end = 6.dp, bottom = 10.dp)) {
    val all = launchersOf(state)
    all.forEach { launcher ->
        val tint = Palette.named(launcher.color) ?: Palette.Dim
        val label = stringResource(R.string.start_here, launcher.title)
        Column(
            Modifier.weight(1f).clip(RoundedCornerShape(10.dp)).clickable(state.isConnected) { onStart(launcher) }.padding(vertical = 4.dp).semantics { contentDescription = label },
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Box(Modifier.size(46.dp).background(tint.copy(alpha = 0.16f), CircleShape), Alignment.Center) { Icons.Named(launcher.icon, tint, 22.dp) }
            // The first word is what fits.
            Text(launcher.title.substringBefore(' '), Modifier.padding(top = 6.dp), color = Palette.Dim, style = MaterialTheme.typography.labelMedium, maxLines = 1)
        }
    }
    // One or two would be far apart.
    repeat(LEAST_PLACES - all.size) { Spacer(Modifier.weight(1f)) }
}

private const val LEAST_PLACES = 5

/** Asked in our words first: the system asks once, and hardly ever again. */
@Composable
private fun NoticesCard() {
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { isAllowed ->
        Notices.checkAllowed()
        Notices.want(isAllowed)
    }
    Card(Modifier.padding(top = 16.dp)) {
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
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).padding(end = 16.dp)) {
            Text(stringResource(R.string.notices))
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

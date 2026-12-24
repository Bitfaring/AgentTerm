package com.manhpham.agentterm

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.manhpham.agentterm.Core.Key
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** What is written and not sent yet, by its computer and session. */
private object Drafts {
    val all = mutableStateMapOf<String, String>()
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun TerminalScreen(state: State) {
    val session = state.sessions.firstOrNull { it.id == state.shown }
    var held by remember { mutableIntStateOf(0) }
    var terminal by remember { mutableStateOf<TerminalView?>(null) }
    val keyboard = LocalSoftwareKeyboardController.current
    val isTyping = WindowInsets.isImeVisible
    // On its side, a phone's keyboard leaves room for little else.
    val isCramped = LocalConfiguration.current.screenHeightDp < 480 && isTyping
    // There is a row for the keys or for the message then: for what is typed in.
    var isWriting by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize().safeDrawingPadding().imePadding()) {
        if (!isCramped) {
            Header(session?.title.orEmpty(), { Core.act("close", null) }, session?.folder) { session?.let { SessionMenu(state, it) } }
            SessionTabs(state)
        }
        if (!state.isConnected) {
            Text(state.message ?: stringResource(R.string.connecting), Modifier.padding(horizontal = 16.dp, vertical = 4.dp), color = Palette.Orange, style = MaterialTheme.typography.bodySmall)
        } else if (state.open != null && !state.isOurs) {
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                val by = state.usedBy ?: stringResource(R.string.another_device)
                Text(stringResource(R.string.used_by, by), Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, color = Palette.Dim)
                TextButton({ Core.act("takeControl", null) }) { Text(stringResource(R.string.use_here)) }
            }
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            AndroidView(
                factory = { context ->
                    TerminalView(context, object : TerminalView.HeldKeys {
                        override fun take() = held.also { held = 0 }
                    }).also { terminal = it }
                },
                modifier = Modifier.fillMaxSize().padding(horizontal = 10.dp, vertical = 6.dp),
            )
            // Over it: a terminal of another size each time something is asked would be in the way.
            Questions.of(state).firstOrNull()?.let { question ->
                QuestionCard(question, Modifier.align(Alignment.TopCenter).widthIn(max = 480.dp).padding(8.dp))
            }
        }
        val question = session?.let { Questions.asked(state, it.id) }
        val isAnswering = question != null && !Questions.isHidden(question)
        val room = if (isCramped) Modifier.verticalScroll(rememberScrollState()).padding(vertical = 4.dp) else Modifier.padding(vertical = 8.dp)
        Column(Modifier.fillMaxWidth().background(Palette.Chrome).then(room), Arrangement.spacedBy(8.dp)) {
            if (!isCramped || !isWriting && !isAnswering) Row(Modifier.padding(horizontal = 10.dp), Arrangement.spacedBy(6.dp)) {
                KeyRow(Modifier.weight(1f), held, { held = held xor it }, { held.also { held = 0 } })
                Surface({ if (isTyping) keyboard?.hide() else terminal?.performClick() }, shape = RoundedCornerShape(10.dp), color = Palette.Raised) {
                    Box(Modifier.size(46.dp, 38.dp), Alignment.Center) { Icons.Named("keyboard", Palette.Text, 22.dp, label = stringResource(R.string.keyboard)) }
                }
            }
            when {
                session == null -> {}
                isAnswering -> QuestionCard(question, Modifier.padding(horizontal = 10.dp))
                !isCramped || isWriting -> {
                    question?.let { HeldBack(it) }
                    val canSend = state.isConnected && state.open == session.id && question == null
                    ComposeBar("${state.current}/${session.id}", session.id, canSend) { isWriting = it }
                }
            }
        }
    }
}

/** What can be started beside a session, seen of its folder, and done with it. */
@Composable
private fun SessionMenu(state: State, session: Session) {
    var isOpen by remember { mutableStateOf(false) }
    var isEnding by remember { mutableStateOf(false) }
    RoundButton("more", stringResource(R.string.more)) { isOpen = true }
    DropdownMenu(isOpen, { isOpen = false }) {
        if (state.isConnected) {
            launchersOf(state).forEach { launcher ->
                DropdownMenuItem(
                    { Text(stringResource(R.string.start_here, launcher.title)) },
                    { isOpen = false; Core.create(launcher.command, launcher.title.takeIf { launcher.command != null }, null) },
                    leadingIcon = { Icons.Named(launcher.icon, Palette.named(launcher.color) ?: Palette.Text) },
                )
            }
            val views = state.views.filter { !it.isOfCenter }
            if (views.isNotEmpty()) HorizontalDivider(Modifier.padding(vertical = 4.dp))
            views.forEach { view ->
                DropdownMenuItem({ Text(view.title) }, { isOpen = false; Pages.show(view.id) }, leadingIcon = { Icons.Named(view.icon, Palette.Blue) })
            }
            HorizontalDivider(Modifier.padding(vertical = 4.dp))
        }
        DropdownMenuItem({ Text(stringResource(R.string.end_session)) }, { isOpen = false; isEnding = true }, leadingIcon = { Icons.Named("close", Palette.Red) })
    }
    if (isEnding) EndQuestion(session) { isEnding = false }
}

/** The sessions of the same folder, when there are others, with a dot on those that have something to tell. */
@Composable
private fun SessionTabs(state: State) {
    val folder = state.sessions.firstOrNull { it.id == state.shown }?.cwd ?: return
    val beside = state.sessions.filter { Folders.keyOf(it.cwd) == Folders.keyOf(folder) }
    if (beside.size < 2) return
    val list = rememberLazyListState()
    val at = beside.indexOfFirst { it.id == state.shown }
    LaunchedEffect(at) { if (at >= 0) list.animateScrollToItem(at) }
    LazyRow(Modifier.fillMaxWidth().padding(bottom = 4.dp), list, PaddingValues(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        items(beside, key = { it.id }) { session ->
            val isChosen = session.id == state.shown
            val notice = state.notices.firstOrNull { it.session == session.id }.takeIf { !isChosen }
            Surface(
                selected = isChosen,
                onClick = { if (!isChosen) Core.open(session.id) },
                shape = RoundedCornerShape(10.dp),
                color = if (isChosen) Palette.Lifted else Palette.Raised,
            ) {
                Row(Modifier.height(34.dp).padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Box {
                        Icons.Named(session.icon, Palette.named(session.color) ?: Palette.Dim, 16.dp)
                        notice?.let { Surface(Modifier.align(Alignment.TopEnd).size(7.dp), CircleShape, if (it.isQuestion) Palette.Yellow else Palette.Green) {} }
                    }
                    Text(
                        session.title,
                        Modifier.padding(start = 8.dp).widthIn(max = 150.dp),
                        color = if (isChosen) Palette.Text else Palette.Dim,
                        style = MaterialTheme.typography.labelLarge,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }
}

/** Why a message is not sent now. */
@Composable
private fun HeldBack(question: Notice) = Row(Modifier.padding(start = 16.dp, end = 10.dp), verticalAlignment = Alignment.CenterVertically) {
    Text(stringResource(R.string.held), Modifier.weight(1f), color = Palette.Yellow, style = MaterialTheme.typography.bodySmall)
    TextButton({ Questions.unhide(question) }) { Text(stringResource(R.string.answer_agent)) }
}

/** Written with all the keyboard does, and sent in one go. */
@Composable
private fun ComposeBar(key: String, session: Int, canSend: Boolean, onFocus: (Boolean) -> Unit) {
    val written = Drafts.all[key].orEmpty()
    val scope = rememberCoroutineScope()
    val send = {
        Drafts.all.remove(key)
        if (written.isNotEmpty()) Core.act("paste", written)
        scope.launch {
            // Apart from the text: agents take a burst that ends in Enter as pasted, and wait.
            if (written.isNotEmpty()) delay(PAUSE_BEFORE_ENTER)
            if (Core.current.open == session) Core.press(Key.ENTER)
        }
        Unit
    }
    Row(Modifier.padding(horizontal = 10.dp), Arrangement.spacedBy(8.dp), Alignment.Bottom) {
        BasicTextField(
            written,
            { Drafts.all[key] = it },
            Modifier.weight(1f).onFocusChanged { onFocus(it.isFocused) },
            textStyle = MaterialTheme.typography.bodyLarge.copy(color = Palette.Text),
            cursorBrush = SolidColor(Palette.Blue),
            keyboardOptions = KeyboardOptions(KeyboardCapitalization.Sentences),
            maxLines = 5,
            decorationBox = { field ->
                Box(Modifier.background(Palette.Panel, RoundedCornerShape(22.dp)).heightIn(min = 44.dp).padding(horizontal = 16.dp, vertical = 10.dp), Alignment.CenterStart) {
                    if (written.isEmpty()) Text(stringResource(R.string.message), color = Palette.Faint)
                    field()
                }
            },
        )
        Surface(send, Modifier.size(44.dp), canSend, CircleShape, if (canSend) Palette.Main else Palette.Raised) {
            Box(contentAlignment = Alignment.Center) { Icons.Named("up", Color.White, 22.dp, label = stringResource(R.string.send)) }
        }
    }
}

private const val PAUSE_BEFORE_ENTER = 80L

/** What a phone's keyboard lacks. Control and Alt hold for the next key. */
@Composable
private fun KeyRow(modifier: Modifier, held: Int, onHold: (Int) -> Unit, take: () -> Int) {
    val context = LocalContext.current
    val paste = stringResource(R.string.paste)
    Row(modifier.horizontalScroll(rememberScrollState()), Arrangement.spacedBy(6.dp)) {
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
        Box(Modifier.height(38.dp).widthIn(min = 46.dp).padding(horizontal = 10.dp), Alignment.Center) {
            Text(label, style = MaterialTheme.typography.labelLarge)
        }
    }
}

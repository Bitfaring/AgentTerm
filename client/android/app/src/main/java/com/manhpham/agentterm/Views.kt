package com.manhpham.agentterm

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.json.JSONArray
import org.json.JSONObject

/** A view of a plugin's: a page here. One of the center is only led to from another. */
data class View(val id: String, val title: String, val icon: String, val isOfCenter: Boolean)

/** What a view holds, from top to bottom. */
sealed interface Part {
    data class Heading(val text: String) : Part
    data class Paragraph(val text: String, val color: Color?) : Part
    data class Line(
        val title: String,
        val detail: String,
        val icon: String,
        val color: Color?,
        val badge: String,
        val depth: Int,
        val isOpen: Boolean?,
        val isChosen: Boolean,
        val action: String?,
        val buttons: List<Act>,
    ) : Part
    data class Buttons(val buttons: List<Act>) : Part
    data class Input(val id: String, val value: String, val revision: Int, val hint: String, val lines: Int) : Part
    data class Toggle(val action: String, val title: String, val detail: String, val isOn: Boolean) : Part
    data class Code(val lines: List<CodeLine>) : Part
}

data class Act(val title: String, val action: String, val isMain: Boolean, val ask: String?)
data class CodeLine(val text: String, val kind: String, val number: Int?)

/** A part this release does not know is left out. */
fun readParts(all: JSONArray): List<Part> = all.list { it }.mapNotNull { json ->
    val kind = json.keys().next()
    val part = json.getJSONObject(kind)
    when (kind) {
        "heading" -> Part.Heading(part.getString("text"))
        "text" -> Part.Paragraph(part.getString("text"), Palette.named(part.text("color")))
        "row" -> Part.Line(
            title = part.getString("title"),
            detail = part.optString("detail"),
            icon = part.optString("icon"),
            color = Palette.named(part.text("color")),
            badge = part.optString("badge"),
            depth = part.getInt("depth"),
            isOpen = if (part.has("isOpen")) part.getBoolean("isOpen") else null,
            isChosen = part.getBoolean("isChosen"),
            action = part.text("action"),
            buttons = if (part.has("buttons")) part.list("buttons", ::readAct) else emptyList(),
        )
        "buttons" -> Part.Buttons(part.list("buttons", ::readAct))
        "input" -> Part.Input(part.getString("id"), part.getString("value"), part.getInt("revision"), part.getString("hint"), part.getInt("lines"))
        "switch" -> Part.Toggle(part.getString("action"), part.getString("title"), part.getString("detail"), part.getBoolean("isOn"))
        "code" -> Part.Code(part.list("lines") { CodeLine(it.getString("text"), it.optString("kind"), if (it.has("number")) it.getInt("number") else null) })
        else -> null
    }
}

private fun readAct(json: JSONObject) =
    Act(json.getString("title"), json.getString("action"), json.getBoolean("isMain"), json.text("ask"))

/** The views that lie over the screen, the one seen last. The others keep what they show. */
object Pages {
    private val open = mutableStateListOf<String>()
    private var heard = 0

    /** What was written, by its field, with the revision it was written over. */
    private val written = mutableStateMapOf<String, Pair<Int, String>>()

    fun shown(state: State): View? {
        if (state.computer == null) return null
        return open.lastOrNull()?.let { id -> state.views.firstOrNull { it.id == id } }
    }

    /** A plugin asked for one: something the user did in another leads to it. */
    fun follow(state: State) {
        val (count, view) = state.revealed ?: return
        if (count == heard) return
        heard = count
        // The user has left the pages since.
        if (open.isNotEmpty()) push(view)
    }

    fun show(view: String) {
        open.clear()
        push(view)
    }

    private fun push(view: String) {
        open.remove(view)
        open.add(view)
        tell()
    }

    fun back() {
        open.removeLastOrNull()
        tell()
    }

    fun close() {
        if (open.isEmpty()) return
        open.clear()
        tell()
    }

    private fun tell() = Core.act("showViews", JSONArray(open.toList()).toString())

    fun text(view: String, input: Part.Input): String =
        written["$view/${input.id}"]?.takeIf { (revision, _) -> revision == input.revision }?.second ?: input.value

    fun write(view: String, input: Part.Input, text: String) {
        written["$view/${input.id}"] = input.revision to text
    }

    /** All that is written in the view goes with what is done in it. */
    fun act(view: String, parts: List<Part>, action: String, isOn: Boolean? = null) {
        val inputs = JSONObject()
        parts.filterIsInstance<Part.Input>().forEach { inputs.put(it.id, text(view, it)) }
        val act = JSONObject().put("view", view).put("action", action).put("isOn", isOn).put("inputs", inputs)
        Core.act("inView", act.toString())
    }
}

@Composable
fun ViewChips(state: State, shown: View?, modifier: Modifier = Modifier) {
    val views = state.views.filter { !it.isOfCenter }
    if (views.isEmpty()) return
    Row(modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        views.forEach { view -> FilterChip(view == shown, { Pages.show(view.id) }, { Text(view.title) }, leadingIcon = { Icons.Named(view.icon, Palette.Text, 18.dp) }) }
    }
}

@Composable
fun ViewMenu(state: State) {
    if (!state.isConnected) return
    var isOpen by remember { mutableStateOf(false) }
    val more = stringResource(R.string.more)
    Box {
        TextButton({ isOpen = true }, Modifier.semantics { contentDescription = more }) { Text("⋮") }
        DropdownMenu(isOpen, { isOpen = false }) {
            // Beside this session: they start in the folder it is in.
            val terminal = Launcher(stringResource(R.string.terminal), null)
            (listOf(terminal) + state.launchers).forEach { launcher ->
                DropdownMenuItem(
                    { Text(launcher.title) },
                    { isOpen = false; Core.create(launcher.command, launcher.title.takeIf { launcher.command != null }, null) },
                    leadingIcon = { Icons.Named(launcher.icon, Palette.named(launcher.color) ?: Palette.Text) },
                )
            }
            state.views.filter { !it.isOfCenter }.forEach { view -> 
                DropdownMenuItem({ Text(view.title) }, { isOpen = false; Pages.show(view.id) }, leadingIcon = { Icons.Named(view.icon, Palette.Dim) })
            }
        }
    }
}

@Composable
fun ViewScreen(state: State, view: View) {
    val parts = state.contents[view.id]
    val back = stringResource(R.string.back)
    var asked by remember(view.id) { mutableStateOf<Act?>(null) }
    val perform = { act: Act -> if (act.ask != null) asked = act else Pages.act(view.id, parts.orEmpty(), act.action) }
    Column(Modifier.fillMaxSize().safeDrawingPadding().imePadding()) {
        Row(Modifier.fillMaxWidth().height(44.dp), verticalAlignment = Alignment.CenterVertically) {
            TextButton({ Pages.back() }, Modifier.semantics { contentDescription = back }) { Text("‹", style = MaterialTheme.typography.titleLarge) }
            Text(view.title, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (!state.isConnected) {
                Text(stringResource(R.string.connecting), Modifier.padding(end = 16.dp), color = Palette.Orange, style = MaterialTheme.typography.bodySmall)
            }
        }
        if (!view.isOfCenter) ViewChips(state, view, Modifier.padding(horizontal = 16.dp))
        LazyColumn(Modifier.weight(1f).fillMaxWidth()) {
            parts?.forEach { part -> part(view.id, parts, part, perform) }
        }
    }
    asked?.let { act ->
        AlertDialog(
            onDismissRequest = { asked = null },
            confirmButton = { TextButton({ asked = null; Pages.act(view.id, parts.orEmpty(), act.action) }) { Text(act.title) } },
            dismissButton = { TextButton({ asked = null }) { Text(stringResource(R.string.cancel)) } },
            text = { Text(act.ask.orEmpty()) },
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
private fun LazyListScope.part(view: String, parts: List<Part>, part: Part, perform: (Act) -> Unit) {
    val inset = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)
    when (part) {
        is Part.Heading -> item {
            Text(part.text, inset.padding(top = 10.dp), style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        is Part.Paragraph -> item { Text(part.text, inset, color = part.color ?: MaterialTheme.colorScheme.onSurface) }
        is Part.Line -> item { LineRow(part, { Pages.act(view, parts, it) }, perform) }
        is Part.Buttons -> item {
            FlowRow(inset, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                part.buttons.forEach { act ->
                    if (act.isMain) MainButton({ perform(act) }) { Text(act.title) } else FilledTonalButton({ perform(act) }) { Text(act.title) }
                }
            }
        }
        is Part.Input -> item {
            OutlinedTextField(
                value = Pages.text(view, part),
                onValueChange = { Pages.write(view, part, it) },
                modifier = inset,
                label = part.hint.takeIf { it.isNotEmpty() }?.let { { Text(it) } },
                singleLine = part.lines <= 1,
                minLines = part.lines.coerceIn(1, 8),
                maxLines = part.lines.coerceIn(1, 16),
            )
        }
        is Part.Toggle -> item {
            Row(inset, verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f).padding(end = 16.dp)) {
                    Text(part.title)
                    if (part.detail.isNotEmpty()) {
                        Text(part.detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                Switch(part.isOn, { Pages.act(view, parts, part.action, it) })
            }
        }
        is Part.Code -> {
            val digits = part.lines.maxOfOrNull { it.number ?: 0 }?.takeIf { it > 0 }?.toString()?.length ?: 0
            items(part.lines) { CodeRow(it, digits) }
        }
    }
}

@Composable
private fun LineRow(line: Part.Line, onAct: (String) -> Unit, perform: (Act) -> Unit) {
    val back = if (line.isChosen) Palette.Chosen else Color.Transparent
    val click = line.action?.let { action -> Modifier.clickable { onAct(action) } } ?: Modifier
    Row(
        Modifier.fillMaxWidth().background(back).then(click).heightIn(min = 48.dp).padding(start = 16.dp + 16.dp * line.depth.coerceAtMost(12)),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        line.isOpen?.let { Icons.Named(if (it) "down" else "right", Palette.Dim, 14.dp, Modifier.padding(end = 6.dp)) }
        if (line.icon.isNotEmpty()) Icons.Named(line.icon, line.color ?: Palette.Dim, 20.dp, Modifier.padding(end = 10.dp))
        Column(Modifier.weight(1f).padding(vertical = 6.dp)) {
            Text(line.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (line.detail.isNotEmpty()) {
                Text(line.detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (line.badge.isNotEmpty()) {
            Text(line.badge, Modifier.padding(horizontal = 12.dp), color = line.color ?: MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.labelLarge)
        }
        if (line.buttons.isNotEmpty()) LineMenu(line.buttons, perform)
    }
}

@Composable
private fun LineMenu(buttons: List<Act>, perform: (Act) -> Unit) {
    var isOpen by remember { mutableStateOf(false) }
    val more = stringResource(R.string.more)
    Box {
        TextButton({ isOpen = true }, Modifier.semantics { contentDescription = more }) { Text("⋮") }
        DropdownMenu(isOpen, { isOpen = false }) {
            buttons.forEach { act -> DropdownMenuItem({ Text(act.title) }, { isOpen = false; perform(act) }) }
        }
    }
}

/** A phone is narrow: a long line goes on below, beside its number. */
@Composable
private fun CodeRow(line: CodeLine, digits: Int) {
    val back = when (line.kind) {
        "added" -> Palette.Green.copy(alpha = 0.16f)
        "removed" -> Palette.Red.copy(alpha = 0.16f)
        else -> Color.Transparent
    }
    Row(Modifier.fillMaxWidth().background(back).padding(horizontal = 8.dp)) {
        if (digits > 0) {
            Text(
                line.number?.toString().orEmpty(),
                Modifier.width((digits * 8 + 8).dp).padding(end = 8.dp),
                color = MaterialTheme.colorScheme.outline,
                fontFamily = FontFamily.Monospace,
                fontSize = 12.sp,
                lineHeight = 18.sp,
                textAlign = TextAlign.End,
            )
        }
        val tint = if (line.kind == "heading") Palette.Blue else MaterialTheme.colorScheme.onSurface
        Text(line.text.replace("\t", "    "), color = tint, fontFamily = FontFamily.Monospace, fontSize = 12.sp, lineHeight = 18.sp)
    }
}

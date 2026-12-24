package com.manhpham.agentterm

import android.content.Context
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalMinimumInteractiveComponentSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** The colors all the apps have, those of the app's icon. */
object Palette {
    val Canvas = Color(TerminalView.BACKGROUND)
    val Chrome = Color(0xFF1A1C23)
    val Panel = Color(0xFF252834)
    val Edge = Color(0xFF2E3240)
    /** Over what is under it: what stands out a little. */
    val Raised = Color(0x1CFFFFFF)
    val Chosen = Color(0x1F85AFFA)
    /** The chosen one of a few. */
    val Lifted = Color(0xFF5A5F70)
    /** Under the main buttons. */
    val Main = Color(0xFF4A74DA)

    val Text = Color(0xFFE6E8F0)
    val Dim = Color(0xFF969BAD)
    val Faint = Color(0xFF6B7082)
    val Red = Color(0xFFF07178)
    val Orange = Color(0xFFE59A70)
    val Yellow = Color(0xFFE8C547)
    val Green = Color(0xFF78D1C4)
    val Blue = Color(0xFF85AFFA)
    val Purple = Color(0xFFC5A5F7)

    /** By the names plugins use. */
    fun named(name: String?): Color? = when (name) {
        null -> null
        "red" -> Red
        "orange" -> Orange
        "yellow" -> Yellow
        "green" -> Green
        "blue" -> Blue
        "purple" -> Purple
        else -> Dim
    }
}

@Composable
fun AgentTermTheme(content: @Composable () -> Unit) {
    val colors = darkColorScheme(
        primary = Palette.Blue,
        onPrimary = Color.White,
        primaryContainer = Palette.Main,
        onPrimaryContainer = Color.White,
        secondaryContainer = Color(0xFF373B4A),
        onSecondaryContainer = Palette.Text,
        background = Palette.Canvas,
        surface = Palette.Canvas,
        surfaceContainer = Palette.Panel,
        surfaceContainerHigh = Palette.Panel,
        surfaceContainerHighest = Palette.Edge,
        onBackground = Palette.Text,
        onSurface = Palette.Text,
        onSurfaceVariant = Palette.Dim,
        outline = Palette.Faint,
        outlineVariant = Palette.Edge,
    )
    MaterialTheme(colorScheme = colors) { Surface(color = colors.background, content = content) }
}

/** The button for what is most likely wanted. */
@Composable
fun MainButton(onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true, content: @Composable RowScope.() -> Unit) = Button(
    onClick,
    modifier,
    enabled,
    RoundedCornerShape(12.dp),
    colors = ButtonDefaults.buttonColors(containerColor = Palette.Main, contentColor = Color.White),
    contentPadding = PaddingValues(horizontal = 20.dp, vertical = 8.dp),
    content = content,
)

/** One beside it. */
@Composable
fun SideButton(onClick: () -> Unit, content: @Composable RowScope.() -> Unit) = Button(
    onClick,
    shape = RoundedCornerShape(12.dp),
    colors = ButtonDefaults.buttonColors(containerColor = Palette.Raised, contentColor = Palette.Text),
    contentPadding = PaddingValues(horizontal = 20.dp, vertical = 8.dp),
    content = content,
)

/** A round button of the bar at the top. */
@Composable
fun RoundButton(icon: String, label: String, onClick: () -> Unit) = Surface(
    onClick,
    Modifier.size(44.dp).semantics { contentDescription = label },
    shape = CircleShape,
    color = Palette.Panel,
    border = BorderStroke(1.dp, Palette.Edge),
) {
    Box(contentAlignment = Alignment.Center) { Icons.Named(icon, if (icon == "left") Palette.Text else Palette.Blue, 22.dp) }
}

/** The top of a page: the way back, what it is, and what can be done with it. */
@Composable
fun Header(title: String, onBack: () -> Unit, detail: String? = null, end: @Composable () -> Unit = {}) = Row(
    Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
    verticalAlignment = Alignment.CenterVertically,
) {
    RoundButton("left", stringResource(R.string.back), onBack)
    Column(Modifier.weight(1f).padding(horizontal = 10.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        detail?.let { Text(it, color = Palette.Dim, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.StartEllipsis) }
    }
    // As wide as the way back, so that the title is in the middle.
    Box(Modifier.size(44.dp)) { end() }
}

/** The large name of a screen that is not a page of another. */
@Composable
fun BigTitle(text: String) =
    Text(text, fontSize = 32.sp, lineHeight = 38.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)

/** What belongs together, in rows. */
@Composable
fun Card(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) =
    Surface(modifier.fillMaxWidth(), RoundedCornerShape(CARD), Palette.Panel) { Column(content = content) }

val CARD = 14.dp

/** Between two rows of a card. [start] is where their text begins. */
@Composable
fun Line(start: Dp = 16.dp) = Box(Modifier.fillMaxWidth().padding(start = start).height(1.dp).background(Palette.Edge))

/** A row of a list that is too long to be a [Card] at once: those that follow each other look like one. */
@Composable
fun CardRow(isFirst: Boolean, isLast: Boolean, modifier: Modifier = Modifier, lineStart: Dp = 16.dp, content: @Composable () -> Unit) {
    val (top, bottom) = (if (isFirst) CARD else 0.dp) to if (isLast) CARD else 0.dp
    Column(modifier.fillMaxWidth().padding(horizontal = 16.dp).clip(RoundedCornerShape(top, top, bottom, bottom)).background(Palette.Panel)) {
        content()
        if (!isLast) Line(lineStart)
    }
}

/** The three dots at the end of a row, and what they offer. */
@Composable
fun More(items: @Composable (close: () -> Unit) -> Unit) {
    var isOpen by remember { mutableStateOf(false) }
    Box {
        IconButton({ isOpen = true }) { Icons.Named("more", Palette.Dim, 20.dp, label = stringResource(R.string.more)) }
        DropdownMenu(isOpen, { isOpen = false }) { items { isOpen = false } }
    }
}

/** One of a few that are all seen. */
@Composable
fun <T> Segments(all: List<T>, chosen: T?, name: @Composable (T) -> String, modifier: Modifier = Modifier, onChoose: (T) -> Unit) =
    Surface(modifier, RoundedCornerShape(12.dp), Palette.Raised) {
        // Each would else be given more height than it shows.
        CompositionLocalProvider(LocalMinimumInteractiveComponentSize provides 0.dp) {
            Row(Modifier.padding(2.dp)) {
                all.forEach { one ->
                    val isChosen = one == chosen
                    Surface(selected = isChosen, onClick = { onChoose(one) }, modifier = Modifier.weight(1f), shape = RoundedCornerShape(10.dp), color = if (isChosen) Palette.Lifted else Color.Transparent) {
                        Box(Modifier.height(34.dp).padding(horizontal = 6.dp), Alignment.Center) {
                            Text(name(one), color = Palette.Text, style = MaterialTheme.typography.labelLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
            }
        }
    }

/** The icons, which the Linux app has too: client/icons. */
object Icons {
    private const val SIDE = 24f
    private const val THICK = 1.8f
    private var paths = emptyMap<String, Path>()

    fun start(context: Context) {
        val lines = context.assets.open("icons.txt").bufferedReader().readLines().filter { !it.startsWith("#") }
        paths = lines.associate { it.substringBefore(' ') to PathParser().parsePathString(it.substringAfter(' ')).toPath() }
    }

    /** One that is not known is shown as a plugin's. [label] is for one that says something by itself. */
    @Composable
    fun Named(name: String, tint: Color, size: Dp = 20.dp, modifier: Modifier = Modifier, label: String? = null) {
        val path = paths[name] ?: paths["puzzle"] ?: return
        val said = if (label == null) modifier else modifier.semantics { contentDescription = label }
        Canvas(said.size(size)) {
            scale(this.size.width / SIDE, pivot = androidx.compose.ui.geometry.Offset.Zero) {
                drawPath(path, tint, style = Stroke(THICK, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }
        }
    }
}

package com.manhpham.agentterm

import android.content.Context
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/** The colors all the apps have, those of the app's icon. */
object Palette {
    val Canvas = Color(TerminalView.BACKGROUND)
    val Chrome = Color(0xFF1A1C23)
    val Panel = Color(0xFF252834)
    val Edge = Color(0xFF2E3240)
    /** Over what is under it: what stands out a little. */
    val Raised = Color(0x1CFFFFFF)
    val Chosen = Color(0x1F85AFFA)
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
    colors = ButtonDefaults.buttonColors(containerColor = Palette.Main, contentColor = Color.White),
    contentPadding = PaddingValues(horizontal = 20.dp, vertical = 8.dp),
    content = content,
)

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

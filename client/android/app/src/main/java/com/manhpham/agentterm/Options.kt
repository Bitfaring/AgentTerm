package com.manhpham.agentterm

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.widget.Toast
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri

private const val PROJECT_PAGE = "https://bitfaring.com/products/agentterm/"
private const val SOURCE = "https://github.com/Bitfaring/AgentTerm"

/** The page of settings, over whichever screen it was opened from. */
object Options {
    var isOpen by mutableStateOf(false)
}

/** [link] is of the web. */
fun browse(context: Context, link: String) {
    try {
        context.startActivity(Intent(Intent.ACTION_VIEW, link.toUri()).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    } catch (_: ActivityNotFoundException) {
        Toast.makeText(context, context.getString(R.string.no_browser, link), Toast.LENGTH_LONG).show()
    }
}

@Composable
fun OptionsScreen(state: State) {
    val context = LocalContext.current
    var leaving by remember { mutableStateOf<Computer?>(null) }
    Column(Modifier.fillMaxSize().safeDrawingPadding()) {
        Header(stringResource(R.string.settings), { Options.isOpen = false })
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 24.dp)) {
            SectionTitle(stringResource(R.string.terminal))
            Card {
                Choice(stringResource(R.string.font_size)) {
                    Surface(shape = RoundedCornerShape(12.dp), color = Palette.Raised) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Step("−", stringResource(R.string.smaller)) { Preferences.changeFontSize(Preferences.fontSize - 1) }
                            Text("%.0f".format(Preferences.fontSize), Modifier.widthIn(min = 28.dp), textAlign = TextAlign.Center)
                            Step("+", stringResource(R.string.larger)) { Preferences.changeFontSize(Preferences.fontSize + 1) }
                        }
                    }
                }
                Line()
                Choice(stringResource(R.string.cursor)) {
                    val names = listOf(R.string.cursor_block, R.string.cursor_underline, R.string.cursor_bar)
                    Segments(Preferences.Cursor.entries, Preferences.cursor, { stringResource(names[it.ordinal]) }, Modifier.width(236.dp), Preferences::changeCursor)
                }
                Line()
                Choice(stringResource(R.string.cursor_blinks)) { Switch(Preferences.blinks, Preferences::changeBlinks) }
            }
            SectionTitle(stringResource(R.string.general))
            Card { NoticesSwitch() }
            state.computer?.let { computer ->
                SectionTitle(computer.name)
                Card { Leading(stringResource(R.string.forget), Palette.Red) { leaving = computer } }
            }
            SectionTitle("AgentTerm ${context.packageManager.getPackageInfo(context.packageName, 0).versionName}")
            Card {
                Leading(stringResource(R.string.project_page), Palette.Blue) { browse(context, PROJECT_PAGE) }
                Line()
                Leading(stringResource(R.string.source), Palette.Blue) { browse(context, SOURCE) }
            }
        }
    }
    leaving?.let { computer ->
        ForgetQuestion(computer) {
            leaving = null
            // Gone when it was forgotten: these settings had it on them.
            if (Core.current.computer == null) Options.isOpen = false
        }
    }
}

/** One line for each. */
@Composable
private fun Choice(title: String, control: @Composable () -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f))
        control()
    }
}

/** A row that does something. */
@Composable
private fun Leading(title: String, color: Color, onClick: () -> Unit) =
    Box(Modifier.fillMaxWidth().clickable(onClick = onClick).heightIn(min = 52.dp).padding(horizontal = 16.dp), Alignment.CenterStart) { Text(title, color = color) }

@Composable
private fun Step(sign: String, label: String, onClick: () -> Unit) = Surface(onClick, Modifier.semantics { contentDescription = label }, color = Color.Transparent) {
    Box(Modifier.size(44.dp, 38.dp), Alignment.Center) { Text(sign, style = MaterialTheme.typography.titleMedium) }
}

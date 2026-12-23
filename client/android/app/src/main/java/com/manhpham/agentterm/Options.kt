package com.manhpham.agentterm

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.widget.Toast
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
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
fun OptionsScreen() {
    val context = LocalContext.current
    val back = stringResource(R.string.back)
    Column(Modifier.fillMaxSize().safeDrawingPadding()) {
        Row(Modifier.fillMaxWidth().height(44.dp), verticalAlignment = Alignment.CenterVertically) {
            TextButton({ Options.isOpen = false }, Modifier.semantics { contentDescription = back }) { Text("‹", style = MaterialTheme.typography.titleLarge) }
            Text(stringResource(R.string.settings), style = MaterialTheme.typography.titleMedium)
        }
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 20.dp)) {
            SectionTitle(stringResource(R.string.terminal))
            Choice(stringResource(R.string.font_size)) {
                val (smaller, larger) = stringResource(R.string.smaller) to stringResource(R.string.larger)
                FilledTonalButton({ Preferences.changeFontSize(Preferences.fontSize - 1) }, Modifier.semantics { contentDescription = smaller }) { Text("−") }
                Text("%.0f".format(Preferences.fontSize), Modifier.padding(horizontal = 16.dp))
                FilledTonalButton({ Preferences.changeFontSize(Preferences.fontSize + 1) }, Modifier.semantics { contentDescription = larger }) { Text("+") }
            }
            Text(stringResource(R.string.cursor), Modifier.padding(top = 12.dp, bottom = 8.dp))
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                val names = listOf(R.string.cursor_block, R.string.cursor_underline, R.string.cursor_bar)
                Preferences.Cursor.entries.forEachIndexed { index, shape ->
                    SegmentedButton(
                        selected = Preferences.cursor == shape,
                        onClick = { Preferences.changeCursor(shape) },
                        shape = SegmentedButtonDefaults.itemShape(index, names.size),
                    ) { Text(stringResource(names[index])) }
                }
            }
            Choice(stringResource(R.string.cursor_blinks)) { Switch(Preferences.blinks, Preferences::changeBlinks) }
            NoticesSwitch()
            SectionTitle(stringResource(R.string.about))
            Text("AgentTerm ${context.packageManager.getPackageInfo(context.packageName, 0).versionName}")
            Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilledTonalButton({ browse(context, PROJECT_PAGE) }) { Text(stringResource(R.string.project_page)) }
                FilledTonalButton({ browse(context, SOURCE) }) { Text(stringResource(R.string.source)) }
            }
        }
    }
}

@Composable
private fun Choice(title: String, control: @Composable () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(top = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f))
        control()
    }
}

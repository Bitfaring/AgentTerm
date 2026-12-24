package com.manhpham.agentterm

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import org.json.JSONObject

/** What waits for the user in sessions that are not on screen. */
object Questions {
    /** Those put away here, and since when they are asked: asked once more, one is shown once more. */
    private val hidden = mutableStateMapOf<String, Double>()

    fun of(state: State): List<Notice> {
        if (!state.isConnected) return emptyList()
        return state.notices.filter { it.isQuestion && (it.session == null || it.session != state.open) && hidden[it.id] != it.since }
    }

    /** What the session asks, which stands where its messages are written. */
    fun asked(state: State, session: Int) = (state.asked + state.notices).firstOrNull { it.isQuestion && it.session == session }

    fun isHidden(notice: Notice) = hidden[notice.id] == notice.since

    fun unhide(notice: Notice) {
        hidden.remove(notice.id)
    }

    fun hide(notice: Notice) {
        hidden[notice.id] = notice.since
    }

    fun answer(notice: Notice, action: String? = null, text: String? = null) =
        Core.act("answer", JSONObject().put("notice", notice.id).put("action", action).put("text", text).toString())
}

/** To be answered without opening the session. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun QuestionCard(notice: Notice, modifier: Modifier = Modifier) {
    var text by remember(notice.id, notice.since) { mutableStateOf("") }
    Surface(modifier.fillMaxWidth(), RoundedCornerShape(16.dp), MaterialTheme.colorScheme.surfaceContainer, border = BorderStroke(1.dp, Palette.Edge)) {
        Column(Modifier.padding(start = 16.dp, top = 4.dp, end = 4.dp, bottom = 12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(notice.title, Modifier.weight(1f), color = Palette.Yellow, fontWeight = FontWeight.SemiBold)
                IconButton({ Questions.hide(notice) }) { Icons.Named("close", Palette.Dim, 16.dp, label = stringResource(R.string.hide)) }
            }
            val open = notice.session?.let { session -> Modifier.clickable { Core.open(session) } } ?: Modifier
            Text(notice.text, open.fillMaxWidth().padding(end = 12.dp, bottom = 8.dp), maxLines = 12, overflow = TextOverflow.Ellipsis)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                notice.buttons.forEachIndexed { index, (title, action) ->
                    if (index == 0) {
                        MainButton({ Questions.answer(notice, action) }) { Text(title) }
                    } else {
                        SideButton({ Questions.answer(notice, action) }) { Text(title) }
                    }
                }
            }
            notice.input?.let { hint ->
                Row(Modifier.padding(end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    OutlinedTextField(text, { text = it }, Modifier.weight(1f), maxLines = 4, label = { Text(hint) })
                    TextButton({ Questions.answer(notice, text = text); text = "" }, enabled = text.isNotBlank()) { Text(stringResource(R.string.send)) }
                }
            }
        }
    }
}

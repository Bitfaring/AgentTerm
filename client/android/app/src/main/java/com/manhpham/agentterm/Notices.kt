package com.manhpham.agentterm

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONObject

/** Tells the user when an agent asks something or is done, and lets them answer right there. */
object Notices {
    private const val ATTENTION = "attention"
    private const val CONNECTION = "connection"
    private const val MOST_BUTTONS = 3
    const val SERVICE_ID = 1

    private lateinit var context: Context
    private lateinit var manager: NotificationManager
    private val settings get() = context.getSharedPreferences("notices", Context.MODE_PRIVATE)

    /** What was told already: not again when the user swiped it away. */
    private val told = HashMap<Int, Double>()

    /** On until the user turns it off. */
    var isWanted by mutableStateOf(true)
        private set
    var isAllowed by mutableStateOf(false)
        private set
    val isOn get() = isWanted && isAllowed

    fun start(app: Context) {
        context = app
        manager = app.getSystemService(NotificationManager::class.java)
        isWanted = settings.getBoolean("isWanted", true)
        manager.createNotificationChannel(
            NotificationChannel(ATTENTION, app.getString(R.string.notices), NotificationManager.IMPORTANCE_HIGH),
        )
        manager.createNotificationChannel(
            NotificationChannel(CONNECTION, app.getString(R.string.connection), NotificationManager.IMPORTANCE_MIN),
        )
        checkAllowed()
        Core.onState = ::follow
    }

    /** The system asks the user, and lets them change it at any time. */
    fun checkAllowed() {
        isAllowed = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
    }

    fun want(wanted: Boolean) {
        isWanted = wanted
        settings.edit().putBoolean("isWanted", wanted).apply()
        follow(Core.current)
    }

    fun follow(state: State) {
        KeepConnected.follow(context, isOn && state.current != null)
        if (state.isConnected || state.current == null) {
            val asking = if (isOn) state.attention.associate { it.session to it.since } else emptyMap()
            manager.activeNotifications
                .filter { it.tag == ATTENTION && it.id !in asking }
                .forEach { manager.cancel(ATTENTION, it.id) }
            told.keys.retainAll(asking.keys)
        }
        if (!isOn) return
        state.attention.filter { told[it.session] != it.since }.forEach { attention ->
            told[attention.session] = attention.since
            manager.notify(ATTENTION, attention.session, attentionNotice(state, attention))
        }
    }

    private fun attentionNotice(state: State, attention: Attention): Notification {
        val folder = state.sessions.firstOrNull { it.id == attention.session }?.cwd?.trimEnd('/')?.substringAfterLast('/')
        val title = listOfNotNull(attention.title, folder).joinToString(" · ")
        val wants = context.getString(attention.label)
        val open = PendingIntent.getActivity(
            context, attention.session,
            Intent(context, MainActivity::class.java).putExtra(MainActivity.SESSION, attention.session),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val hidden = notice(ATTENTION).setContentTitle(attention.title).setContentText(wants).build()
        return notice(ATTENTION)
            .setContentTitle(title)
            .setContentText(attention.text.ifEmpty { wants })
            .setStyle(Notification.BigTextStyle().bigText(attention.text.ifEmpty { wants }).setSummaryText(wants))
            .setContentIntent(open)
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(hidden)
            .apply { actions(attention).forEach { addAction(it) } }
            .build()
    }

    private fun actions(attention: Attention): List<Notification.Action> {
        var number = 0
        fun button(label: String, reply: JSONObject?, input: RemoteInput? = null): Notification.Action {
            val answer = JSONObject().put("session", attention.session).put("since", attention.since).put("reply", reply)
            val intent = Intent(context, AnswerReceiver::class.java)
                // Tells the buttons apart: a new question's never does what an old one's did.
                .setData(Uri.parse("answer:${attention.session}/${attention.since}/${number++}"))
                .putExtra(AnswerReceiver.ANSWER, answer.toString())
            // The system writes the text the user typed into it.
            val change = if (input != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else if (input != null) 0 else PendingIntent.FLAG_IMMUTABLE
            val pending = PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or change)
            val builder = Notification.Action.Builder(null as Icon?, label, pending)
            input?.let { builder.addRemoteInput(it) }
            // Whoever finds the phone locked gives no leave.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) builder.setAuthenticationRequired(true)
            return builder.build()
        }
        val text = { label: Int ->
            val name = context.getString(label)
            button(name, null, RemoteInput.Builder(AnswerReceiver.TEXT).setLabel(name).build())
        }
        return when (attention.wants) {
            "permission" -> listOfNotNull(
                button(context.getString(R.string.allow), JSONObject().put("allow", true)).takeIf { attention.canAllow },
                button(context.getString(R.string.deny), JSONObject().put("allow", false)),
                text(R.string.say_instead),
            )
            "answer" -> when (attention.choices.size) {
                in 1..MOST_BUTTONS -> attention.choices.mapIndexed { index, choice -> button(choice, JSONObject().put("choice", index)) }
                else -> listOf(text(R.string.answer))
            }
            else -> listOf(text(R.string.reply))
        }
    }

    fun answered(session: Int) = manager.cancel(ATTENTION, session)

    /** In place of the buttons, which would do nothing now. */
    fun notSent(session: Int) {
        val open = PendingIntent.getActivity(context, session, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val text = context.getString(R.string.not_sent)
        manager.notify(ATTENTION, session, notice(ATTENTION).setContentTitle(text).setContentText(context.getString(R.string.not_sent_reason)).setContentIntent(open).setAutoCancel(true).build())
        // Told once more when the computer is there again.
        told.remove(session)
    }

    fun connectionNotice(state: State): Notification {
        val open = PendingIntent.getActivity(context, 0, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val off = PendingIntent.getBroadcast(
            context, 0, Intent(context, AnswerReceiver::class.java).setAction(AnswerReceiver.TURN_OFF), PendingIntent.FLAG_IMMUTABLE,
        )
        val name = state.computer?.name.orEmpty()
        val status = if (state.isConnected) context.getString(R.string.connected_to, name) else context.getString(R.string.connecting)
        return notice(CONNECTION)
            .setContentTitle(status)
            .setContentText(context.getString(R.string.connection_reason))
            .setContentIntent(open)
            .setOngoing(true)
            .addAction(Notification.Action.Builder(null as Icon?, context.getString(R.string.turn_off), off).build())
            .build()
    }

    private fun notice(channel: String) = Notification.Builder(context, channel).setSmallIcon(R.drawable.ic_notice).setColor(0xFF7EE787.toInt())
}

/** The buttons of a notification. */
class AnswerReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == TURN_OFF) return Notices.want(false)
        val answer = JSONObject(intent.getStringExtra(ANSWER) ?: return)
        val session = answer.getInt("session")
        RemoteInput.getResultsFromIntent(intent)?.getCharSequence(TEXT)?.let { typed ->
            if (typed.isBlank()) return
            answer.put("reply", JSONObject().put("text", typed.toString()))
        }
        if (!answer.has("reply")) return
        if (Core.current.isConnected) {
            Core.act("reply", answer.toString())
            Notices.answered(session)
        } else {
            Notices.notSent(session)
        }
    }

    companion object {
        const val ANSWER = "answer"
        const val TEXT = "text"
        const val TURN_OFF = "com.manhpham.agentterm.TURN_OFF"
    }
}

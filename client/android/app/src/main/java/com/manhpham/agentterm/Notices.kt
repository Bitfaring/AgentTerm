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

/** Tells the user what the computer's plugins have to say, and lets them answer right there. */
object Notices {
    private const val ATTENTION = "attention"
    private const val ATTENTION_ID = 2
    private const val CONNECTION = "connection"
    private const val MOST_BUTTONS = 3
    const val SERVICE_ID = 1

    private lateinit var context: Context
    private lateinit var manager: NotificationManager
    private val settings get() = context.getSharedPreferences("notices", Context.MODE_PRIVATE)

    /** What was told already: not again when the user swiped it away. */
    private val told = HashMap<String, Double>()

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
            val news = if (isOn) state.notices.associate { tag(it.id) to it.since } else emptyMap()
            manager.activeNotifications
                .filter { it.id == ATTENTION_ID && it.tag !in news }
                .forEach { manager.cancel(it.tag, ATTENTION_ID) }
            told.keys.retainAll(news.keys)
        }
        if (!isOn) return
        state.notices.filter { told[tag(it.id)] != it.since }.forEach { notice ->
            told[tag(notice.id)] = notice.since
            manager.notify(tag(notice.id), ATTENTION_ID, attentionNotice(state, notice))
        }
    }

    private fun tag(notice: String) = "$ATTENTION/$notice"

    /** Leads to the session it is about. Its link tells it apart from the others'. */
    private fun opening(notice: String, session: Int?): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).setData(Uri.parse("notice:" + Uri.encode(notice)))
        session?.let { intent.putExtra(MainActivity.SESSION, it) }
        return PendingIntent.getActivity(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun attentionNotice(state: State, notice: Notice): Notification {
        val folder = state.sessions.firstOrNull { it.id == notice.session }?.folder
        val title = listOfNotNull(notice.title, folder).joinToString(" · ")
        val hidden = notice(ATTENTION).setContentTitle(notice.title).build()
        return notice(ATTENTION)
            .setContentTitle(title)
            .setContentText(notice.text)
            .setStyle(Notification.BigTextStyle().bigText(notice.text))
            .setContentIntent(opening(notice.id, notice.session))
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(hidden)
            .apply { actions(notice).forEach { addAction(it) } }
            .build()
    }

    /** All of its buttons or none: with some left out it would seem that there are no others. */
    private fun actions(notice: Notice): List<Notification.Action> {
        fun button(label: String, action: String?, input: RemoteInput? = null): Notification.Action {
            val answer = JSONObject().put("notice", notice.id).put("action", action)
            val intent = Intent(context, AnswerReceiver::class.java)
                // Tells the buttons apart: a new question's never does what an old one's did.
                .setData(Uri.parse("answer:" + Uri.encode("${notice.id}/${notice.since}/${action ?: "text"}")))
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
        val buttons = notice.buttons.takeIf { it.size <= MOST_BUTTONS }.orEmpty().map { (title, action) -> button(title, action) }
        val text = notice.input?.takeIf { buttons.size < MOST_BUTTONS }?.let {
            button(it, null, RemoteInput.Builder(AnswerReceiver.TEXT).setLabel(it).build())
        }
        return buttons + listOfNotNull(text)
    }

    fun answered(notice: String) = manager.cancel(tag(notice), ATTENTION_ID)

    /** In place of the buttons, which would do nothing now. */
    fun notSent(notice: String) {
        val text = notice(ATTENTION)
            .setContentTitle(context.getString(R.string.not_sent))
            .setContentText(context.getString(R.string.not_sent_reason))
            .setContentIntent(opening(notice, null))
            .setAutoCancel(true)
        manager.notify(tag(notice), ATTENTION_ID, text.build())
        // Told once more when the computer is there again.
        told.remove(tag(notice))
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

    private fun notice(channel: String) = Notification.Builder(context, channel).setSmallIcon(R.drawable.ic_notice).setColor(TerminalView.CURSOR)
}

/** The buttons of a notification. */
class AnswerReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == TURN_OFF) return Notices.want(false)
        val answer = JSONObject(intent.getStringExtra(ANSWER) ?: return)
        val notice = answer.getString("notice")
        RemoteInput.getResultsFromIntent(intent)?.getCharSequence(TEXT)?.let { typed ->
            if (typed.isBlank()) return
            answer.put("text", typed.toString())
        }
        if (!answer.has("action") && !answer.has("text")) return
        if (Core.current.isConnected) {
            Core.act("answer", answer.toString())
            Notices.answered(notice)
        } else {
            Notices.notSent(notice)
        }
    }

    companion object {
        const val ANSWER = "answer"
        const val TEXT = "text"
        const val TURN_OFF = "com.manhpham.agentterm.TURN_OFF"
    }
}

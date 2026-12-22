package com.manhpham.agentterm

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log

/** Keeps the app, and so its connection, alive in the background while the user wants to be told. */
class KeepConnected : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notice = Notices.connectionNotice(Core.current)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(Notices.SERVICE_ID, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } else {
            startForeground(Notices.SERVICE_ID, notice)
        }
        running = this
        // The system may have ended the app and started this again without its window.
        connectToTheLast()
        if (Core.current.computers.isEmpty() || !Notices.isOn) stopSelf()
        return START_STICKY
    }

    override fun onDestroy() {
        running = null
    }

    companion object {
        private var running: KeepConnected? = null
        private var said: String? = null

        fun follow(context: Context, isNeeded: Boolean) {
            val service = running
            if (!isNeeded) {
                service?.stopSelf()
                return
            }
            if (service == null) {
                // Android refuses it to an app that is not on screen; the next time it is will do.
                runCatching { context.startForegroundService(Intent(context, KeepConnected::class.java)) }
                    .onFailure { Log.w("AgentTerm", "The connection is not kept in the background", it) }
                return
            }
            val status = Core.current.status + Core.current.current
            if (status != said) {
                said = status
                val manager = context.getSystemService(android.app.NotificationManager::class.java)
                manager.notify(Notices.SERVICE_ID, Notices.connectionNotice(Core.current))
            }
        }
    }
}

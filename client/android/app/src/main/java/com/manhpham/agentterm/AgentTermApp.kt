package com.manhpham.agentterm

import android.app.Application
import android.os.Build
import android.provider.Settings

/** Starts the core before anything of the app runs: its window, its service, or a notification's button. */
class AgentTermApp : Application() {
    override fun onCreate() {
        super.onCreate()
        val name = Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL
        Core.start(filesDir.path, name)
        Core.refresh()
        Icons.start(this)
        Preferences.start(this)
        Notices.start(this)
    }
}

/** The one used last is what the app is opened for. */
fun connectToTheLast() {
    if (Core.current.status == "idle") Core.current.computers.lastOrNull()?.let { Core.act("connect", it.id) }
}

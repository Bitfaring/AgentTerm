package com.manhpham.agentterm

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.clickable
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

/** A folder of the computer that is looked into. The path is empty where its drives are. */
data class Listing(val path: String, val parent: String?, val folders: List<String>)

/** Choosing the folder to work in, over the computer's screen. */
object Folders {
    var isOpen by mutableStateOf(false)
        private set

    /** What was to start, and waits for a folder. */
    private var wanted: Launcher? = null

    fun open(launcher: Launcher? = null) {
        wanted = launcher
        isOpen = true
        Core.act("listFolders", null)
    }

    fun close() {
        isOpen = false
        wanted = null
        Core.act("endListing", null)
    }

    fun choose(computer: String, folder: String) {
        val launcher = wanted
        close()
        Preferences.workIn(computer, folder)
        launcher?.let { start(it, folder) }
    }

    /** Nothing starts before a folder is chosen. */
    fun start(launcher: Launcher, folder: String?) {
        if (folder == null) open(launcher) else Core.create(launcher.command, launcher.title.takeIf { launcher.command != null }, folder)
    }
}

/** The last part, or all of it where that is a drive. */
fun nameOf(folder: String) = folder.trimEnd('/').substringAfterLast('/').ifEmpty { folder }

@Composable
fun FoldersScreen(state: State) {
    val computer = state.computer ?: return
    val back = stringResource(R.string.back)
    val recent = Preferences.recentOn(computer.id)
    val listing = state.listing
    Column(Modifier.fillMaxSize().safeDrawingPadding()) {
        Row(Modifier.fillMaxWidth().height(44.dp), verticalAlignment = Alignment.CenterVertically) {
            TextButton(Folders::close, Modifier.semantics { contentDescription = back }) { Text("‹", style = MaterialTheme.typography.titleLarge) }
            Text(
                stringResource(R.string.folder_on, computer.name),
                Modifier.weight(1f).padding(end = 16.dp),
                style = MaterialTheme.typography.titleMedium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        LazyColumn(Modifier.weight(1f).fillMaxWidth()) {
            item { Text(stringResource(R.string.folder_why), Modifier.padding(horizontal = 20.dp), color = MaterialTheme.colorScheme.onSurfaceVariant) }
            if (recent.isNotEmpty()) {
                item { ListTitle(stringResource(R.string.recent)) }
                items(recent, key = { "recent/$it" }) { folder ->
                    FolderRow(R.drawable.ic_folder, nameOf(folder), folder, { Folders.choose(computer.id, folder) }) {
                        val forget = stringResource(R.string.forget_folder)
                        TextButton({ Preferences.forgetFolder(computer.id, folder) }, Modifier.semantics { contentDescription = forget }) { Text("✕") }
                    }
                }
            }
            item { ListTitle(if (listing?.path?.isEmpty() == true) stringResource(R.string.drives) else listing?.path ?: stringResource(R.string.folders)) }
            when {
                listing == null -> item { Hint(stringResource(R.string.loading_folders)) }
                else -> {
                    listing.parent?.let { parent ->
                        item(key = "parent") { FolderRow(R.drawable.ic_up, stringResource(R.string.enclosing), null, { Core.act("listFolders", parent) }) }
                    }
                    if (listing.folders.isEmpty()) item { Hint(stringResource(R.string.no_folders)) }
                    items(listing.folders, key = { "in/$it" }) { name ->
                        FolderRow(R.drawable.ic_folder, name, null, { Core.act("lookInto", name) })
                    }
                }
            }
        }
        Row(Modifier.fillMaxWidth().padding(20.dp), horizontalArrangement = Arrangement.End) {
            val path = listing?.path.orEmpty()
            Button({ Folders.choose(computer.id, path) }, Modifier.fillMaxWidth().height(52.dp), enabled = path.isNotEmpty()) {
                Text(stringResource(R.string.open_this), maxLines = 1)
            }
        }
    }
}

@Composable
private fun ListTitle(text: String) = Text(
    text,
    Modifier.padding(start = 20.dp, end = 20.dp, top = 20.dp, bottom = 4.dp),
    style = MaterialTheme.typography.titleSmall,
    color = MaterialTheme.colorScheme.onSurfaceVariant,
    maxLines = 1,
    overflow = TextOverflow.StartEllipsis,
)

@Composable
private fun Hint(text: String) = Text(text, Modifier.padding(horizontal = 20.dp, vertical = 12.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)

@Composable
private fun FolderRow(icon: Int, name: String, detail: String?, onClick: () -> Unit, end: @Composable () -> Unit = {}) {
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).heightIn(min = 52.dp).padding(start = 20.dp, end = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(painterResource(icon), null, Modifier.size(22.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Column(Modifier.weight(1f).padding(horizontal = 14.dp)) {
            Text(name, maxLines = 1, overflow = TextOverflow.Ellipsis)
            detail?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.StartEllipsis)
            }
        }
        end()
    }
}

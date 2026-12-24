package com.manhpham.agentterm

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

/** A folder of the computer that is looked into. The path is empty where its drives are. */
data class Listing(val path: String, val parent: String?, val folders: List<String>)

/** Choosing a folder to work in, over the computer's screen. */
object Folders {
    var isOpen by mutableStateOf(false)
        private set

    fun open() {
        isOpen = true
        Core.act("listFolders", null)
    }

    fun close() {
        isOpen = false
        Core.act("endListing", null)
    }

    fun choose(computer: String, folder: String) {
        close()
        Preferences.workIn(computer, folder)
    }

    fun start(launcher: Launcher, computer: String, folder: String) {
        Preferences.workIn(computer, folder)
        Core.create(launcher.command, launcher.title.takeIf { launcher.command != null }, folder)
    }

    /** Those there are sessions in, as the computer lists them, then the others that were worked in. */
    fun of(state: State): List<Place> {
        val computer = state.current ?: return emptyList()
        val inUse = state.sessions.groupBy { keyOf(it.cwd) }
        val others = Preferences.recentOn(computer).filterNot { keyOf(it) in inUse }
        return inUse.values.map { Place(it.first().cwd, it) } + others.map { Place(it, emptyList()) }
    }

    fun keyOf(folder: String) = folder.trimEnd('/').lowercase()
}

/** A folder, and what runs in it. */
data class Place(val folder: String, val sessions: List<Session>)

/** The last part, or all of it where that is a drive. */
fun nameOf(folder: String) = folder.trimEnd('/').substringAfterLast('/').ifEmpty { folder }

@Composable
fun FoldersScreen(state: State) {
    val computer = state.computer ?: return
    val recent = Preferences.recentOn(computer.id)
    val listing = state.listing
    Column(Modifier.fillMaxSize().safeDrawingPadding()) {
        Header(stringResource(R.string.folder_on, computer.name), Folders::close)
        LazyColumn(Modifier.weight(1f).fillMaxWidth()) {
            item { Text(stringResource(R.string.folder_why), Modifier.padding(horizontal = 20.dp), color = Palette.Dim) }
            if (recent.isNotEmpty()) {
                item { ListTitle(stringResource(R.string.recent)) }
                itemsIndexed(recent, { _, folder -> "recent/$folder" }) { index, folder ->
                    CardRow(index == 0, index == recent.lastIndex, lineStart = FOLDER_TEXT) {
                        FolderRow("folder", nameOf(folder), folder, { Folders.choose(computer.id, folder) }) {
                            val forget = stringResource(R.string.forget_folder)
                            IconButton({ Preferences.forgetFolder(computer.id, folder) }) { Icons.Named("close", Palette.Dim, 16.dp, label = forget) }
                        }
                    }
                }
            }
            item { ListTitle(if (listing?.path?.isEmpty() == true) stringResource(R.string.drives) else listing?.path ?: stringResource(R.string.folders)) }
            if (listing == null) {
                item { Hint(stringResource(R.string.loading_folders)) }
            } else {
                listing.parent?.let { parent ->
                    item(key = "parent") {
                        CardRow(true, listing.folders.isEmpty(), lineStart = FOLDER_TEXT) { FolderRow("up", stringResource(R.string.enclosing), null, { Core.act("listFolders", parent) }) }
                    }
                }
                if (listing.folders.isEmpty()) item { Hint(stringResource(R.string.no_folders)) }
                itemsIndexed(listing.folders, { _, name -> "in/$name" }) { index, name ->
                    CardRow(index == 0 && listing.parent == null, index == listing.folders.lastIndex, lineStart = FOLDER_TEXT) {
                        FolderRow("folder", name, null, { Core.act("lookInto", name) })
                    }
                }
            }
        }
        Row(Modifier.fillMaxWidth().padding(20.dp), horizontalArrangement = Arrangement.End) {
            val path = listing?.path.orEmpty()
            MainButton({ Folders.choose(computer.id, path) }, Modifier.fillMaxWidth().height(52.dp), enabled = path.isNotEmpty()) {
                Text(stringResource(R.string.open_this), maxLines = 1)
            }
        }
    }
}

/** Where the names of folders begin. */
private val FOLDER_TEXT = 50.dp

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
private fun FolderRow(icon: String, name: String, detail: String?, onClick: () -> Unit, end: @Composable () -> Unit = {}) {
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).heightIn(min = 52.dp).padding(start = 14.dp, end = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icons.Named(icon, Palette.Blue, 22.dp)
        Column(Modifier.weight(1f).padding(horizontal = 14.dp)) {
            Text(name, maxLines = 1, overflow = TextOverflow.Ellipsis)
            detail?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.StartEllipsis)
            }
        }
        end()
    }
}

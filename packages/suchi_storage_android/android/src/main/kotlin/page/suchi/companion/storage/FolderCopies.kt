package page.suchi.companion.storage

import java.io.Closeable
import java.io.File
import java.io.IOException

/** A copy stays leased to its engine until Dart finishes staging it or the engine exits. */
class FolderCopies(private val root: File) : Closeable {
    private companion object {
        // Foreground and Workmanager engines share this process. After a process death
        // the map is empty, so the next engine can reclaim all interrupted copies.
        val owners = mutableMapOf<File, FolderCopies>()
    }

    fun cleanOrphans() {
        synchronized(owners) {
            root.listFiles()?.forEach { if (it !in owners) it.delete() }
        }
    }

    fun create(): File = synchronized(owners) {
        if (!root.isDirectory && !root.mkdirs()) throw IOException("folder import store unavailable")
        WritableStorage.requireCapacity(root, NativeIntakeLimits.MAX_DOCUMENT_BYTES)
        File.createTempFile("copy-", ".tmp", root).also { owners[it] = this }
    }

    fun discard(file: File) {
        require(file.canonicalFile.parentFile == root.canonicalFile)
        synchronized(owners) {
            val owner = owners[file] ?: return
            require(owner === this)
            file.delete()
            owners.remove(file)
        }
    }

    override fun close() {
        synchronized(owners) {
            owners.entries.removeAll { (file, owner) ->
                if (owner !== this) return@removeAll false
                file.delete()
                true
            }
        }
    }
}

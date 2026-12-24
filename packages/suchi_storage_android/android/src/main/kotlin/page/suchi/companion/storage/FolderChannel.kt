package page.suchi.companion.storage

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import io.flutter.embedding.engine.plugins.FlutterPlugin.FlutterPluginBinding
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * Reads a user-picked folder through the Storage Access Framework. The app
 * holds a persisted read grant for that tree only; it never asks for broad
 * storage access.
 */
internal class FolderChannel(binding: FlutterPluginBinding) : PluginRegistry.ActivityResultListener {
    private companion object {
        const val CHANNEL_NAME = "page.suchi.companion/folders"
        const val STORE_NAME = "suchi-folder-imports"
        const val PICKER_REQUEST = 4731
        const val MAX_ENTRIES = 10_000
        const val COPY_BUFFER_SIZE = 64 * 1024
    }

    private class FolderAccessLostException : IOException("folder access lost")

    private val context = binding.applicationContext
    private val channel = MethodChannel(binding.binaryMessenger, CHANNEL_NAME)
    private val executor = Executors.newSingleThreadExecutor()
    private val copies = FolderCopies(File(context.filesDir, STORE_NAME))
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingPickResult: MethodChannel.Result? = null

    init {
        executor.execute { copies.cleanOrphans() }
        channel.setMethodCallHandler(::onMethodCall)
    }

    fun attachActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addActivityResultListener(this)
    }

    fun detachActivity(forConfigChange: Boolean) {
        activityBinding?.removeActivityResultListener(this)
        activityBinding = null
        if (!forConfigChange) {
            pendingPickResult?.success(null)
            pendingPickResult = null
        }
    }

    fun close() {
        channel.setMethodCallHandler(null)
        detachActivity(forConfigChange = false)
        // Run after any in-flight copy, including one interrupted by worker teardown.
        executor.execute { copies.close() }
        executor.shutdown()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICKER_REQUEST) return false
        val result = pendingPickResult ?: return true
        pendingPickResult = null
        val tree = data?.data
        if (resultCode != Activity.RESULT_OK || tree == null) {
            result.success(null)
            return true
        }
        try {
            context.contentResolver.takePersistableUriPermission(tree, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } catch (_: SecurityException) {
            result.error("folder_pick_failed", context.getString(R.string.folder_access_failed), null)
            return true
        }
        val name = treeDisplayName(tree) ?: DocumentsContract.getTreeDocumentId(tree).substringAfterLast(':')
        result.success(mapOf("platform_ref" to tree.toString(), "display_name" to name.ifBlank { context.getString(R.string.folder_default_name) }))
        return true
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pick" -> pick(result)
            "list" -> background(result) { list(treeArgument(call), extensionsArgument(call)) }
            "hash" -> background(result) { hash(treeArgument(call), entryArgument(call)) }
            "copy" -> background(result) { copy(treeArgument(call), entryArgument(call)) }
            "discard" -> background(result) { discard(call.argument<String>("path")); null }
            "forget" -> background(result) { forget(call.argument<String>("platform_ref")); null }
            else -> result.notImplemented()
        }
    }

    private fun pick(result: MethodChannel.Result) {
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("folder_pick_unavailable", context.getString(R.string.folder_picker_requires_app), null)
            return
        }
        if (pendingPickResult != null) {
            result.error("folder_pick_busy", context.getString(R.string.folder_picker_busy), null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        pendingPickResult = result
        try {
            activity.startActivityForResult(intent, PICKER_REQUEST)
        } catch (_: ActivityNotFoundException) {
            pendingPickResult = null
            result.error("folder_pick_unavailable", context.getString(R.string.folder_picker_unavailable), null)
        }
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        executor.execute {
            val outcome = try {
                Result.success(work())
            } catch (error: Exception) {
                Result.failure(error)
            }
            context.mainExecutor.execute reply@{
                if (executor.isShutdown) return@reply
                outcome.fold(
                    onSuccess = { result.success(it) },
                    onFailure = { error ->
                        when (error) {
                            is FolderAccessLostException, is SecurityException ->
                                result.error("folder_access_lost", context.getString(R.string.folder_access_lost), null)
                            is IllegalArgumentException ->
                                result.error("bad_folder_request", context.getString(R.string.folder_request_invalid), null)
                            is LowStorageException ->
                                result.error("storage_full", context.getString(R.string.folder_storage_full), mapOf("retryable" to true))
                            is IntakeLimitExceededException ->
                                result.error("payload_too_large", context.getString(R.string.folder_file_too_large), null)
                            else ->
                                result.error("folder_read_failed", context.getString(R.string.folder_read_failed), mapOf("retryable" to true))
                        }
                    },
                )
            }
        }
    }

    private fun treeArgument(call: MethodCall): Uri {
        val tree = Uri.parse(call.argument<String>("platform_ref") ?: throw IllegalArgumentException())
        if (tree.scheme != "content" || !DocumentsContract.isTreeUri(tree)) throw IllegalArgumentException()
        val granted = context.contentResolver.persistedUriPermissions.any { it.uri == tree && it.isReadPermission }
        if (!granted) throw FolderAccessLostException()
        return tree
    }

    private fun extensionsArgument(call: MethodCall): Set<String> =
        call.argument<List<String>>("extensions")?.map { it.lowercase() }?.toSet() ?: throw IllegalArgumentException()

    private fun entryArgument(call: MethodCall): String =
        call.argument<String>("entry_ref")?.takeIf { it.isNotEmpty() } ?: throw IllegalArgumentException()

    private fun list(tree: Uri, extensions: Set<String>): Map<String, Any> {
        val entries = mutableListOf<Map<String, Any>>()
        var hidden = 0
        var unsupported = 0
        var tooLarge = 0
        var truncated = false
        // Depth-first walk; each pending item is (document id, relative path prefix).
        val pending = ArrayDeque(listOf(DocumentsContract.getTreeDocumentId(tree) to ""))
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
        )
        while (pending.isNotEmpty() && !truncated) {
            val (parentId, prefix) = pending.removeFirst()
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parentId)
            val cursor = context.contentResolver.query(children, columns, null, null, null)
                ?: throw FolderAccessLostException()
            cursor.use {
                while (it.moveToNext()) {
                    val id = it.getString(0) ?: continue
                    val name = it.getString(1) ?: continue
                    val relativePath = if (prefix.isEmpty()) name else "$prefix/$name"
                    if (name.startsWith(".")) {
                        hidden++
                        continue
                    }
                    if (it.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR) {
                        pending.addLast(id to relativePath)
                        continue
                    }
                    val extension = "." + name.substringAfterLast('.', "").lowercase()
                    if (extension !in extensions) {
                        unsupported++
                        continue
                    }
                    val size = if (it.isNull(3)) -1L else it.getLong(3)
                    if (size <= 0) {
                        unsupported++
                        continue
                    }
                    if (size > NativeIntakeLimits.MAX_DOCUMENT_BYTES) {
                        tooLarge++
                        continue
                    }
                    if (entries.size >= MAX_ENTRIES) {
                        truncated = true
                        break
                    }
                    entries.add(
                        mapOf(
                            "entry_ref" to DocumentsContract.buildDocumentUriUsingTree(tree, id).toString(),
                            "relative_path" to relativePath,
                            "size" to size,
                            "mtime_ms" to if (it.isNull(4)) 0L else it.getLong(4),
                        ),
                    )
                }
            }
        }
        return mapOf(
            "entries" to entries,
            "skipped" to mapOf(
                "hidden" to hidden,
                "unsupported" to unsupported,
                "too_large" to tooLarge,
                "not_downloaded" to 0,
            ),
            "truncated" to truncated,
        )
    }

    private fun openEntry(tree: Uri, entryRef: String): InputStream {
        val entry = Uri.parse(entryRef)
        // Invariant: entries must belong to the granted tree.
        if (entry.authority != tree.authority ||
            DocumentsContract.getTreeDocumentId(entry) != DocumentsContract.getTreeDocumentId(tree)
        ) {
            throw IllegalArgumentException()
        }
        return context.contentResolver.openInputStream(entry) ?: throw IOException("entry unavailable")
    }

    private fun hash(tree: Uri, entryRef: String): Map<String, Any> {
        val digest = MessageDigest.getInstance("SHA-256")
        val budget = BoundedByteCounter(NativeIntakeLimits.MAX_DOCUMENT_BYTES)
        openEntry(tree, entryRef).use { source ->
            val buffer = ByteArray(COPY_BUFFER_SIZE)
            while (true) {
                val count = source.read(buffer)
                if (count < 0) break
                budget.add(count)
                digest.update(buffer, 0, count)
            }
        }
        return mapOf("sha256" to hex(digest.digest()), "size" to budget.consumed)
    }

    private fun copy(tree: Uri, entryRef: String): Map<String, Any> {
        val digest = MessageDigest.getInstance("SHA-256")
        val budget = BoundedByteCounter(NativeIntakeLimits.MAX_DOCUMENT_BYTES)
        val destination = copies.create()
        try {
            openEntry(tree, entryRef).use { source ->
                FileOutputStream(destination).use { output ->
                    val buffer = ByteArray(COPY_BUFFER_SIZE)
                    while (true) {
                        val count = source.read(buffer)
                        if (count < 0) break
                        budget.add(count)
                        output.write(buffer, 0, count)
                        digest.update(buffer, 0, count)
                    }
                    output.fd.sync()
                }
            }
        } catch (error: Exception) {
            copies.discard(destination)
            throw error
        }
        return mapOf("path" to destination.path, "sha256" to hex(digest.digest()), "size" to budget.consumed)
    }

    private fun discard(path: String?) {
        copies.discard(File(path ?: throw IllegalArgumentException()))
    }

    private fun forget(platformRef: String?) {
        val tree = Uri.parse(platformRef ?: throw IllegalArgumentException())
        try {
            context.contentResolver.releasePersistableUriPermission(tree, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } catch (_: SecurityException) {
            // Already released; forgetting is idempotent.
        }
    }

    private fun treeDisplayName(tree: Uri): String? {
        val document = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        return try {
            context.contentResolver.query(
                document,
                arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { if (it.moveToFirst()) it.getString(0) else null }
        } catch (_: Exception) {
            null
        }
    }

    private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) }
}

package page.suchi.companion.storage

import android.os.StatFs
import io.flutter.embedding.engine.plugins.FlutterPlugin.FlutterPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

internal class StorageChannel(binding: FlutterPluginBinding) {
    private val context = binding.applicationContext
    private val channel = MethodChannel(binding.binaryMessenger, "page.suchi.companion/storage")

    init {
        channel.setMethodCallHandler(::onMethodCall)
    }

    fun close() {
        channel.setMethodCallHandler(null)
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        if (path.isNullOrEmpty()) {
            result.error("bad_storage_path", "Storage path is required.", null)
            return
        }
        try {
            val root = context.filesDir.canonicalFile
            val directory = File(path).canonicalFile
            val contained = directory == root || directory.path.startsWith(root.path + File.separator)
            if (!directory.isDirectory || !contained) {
                result.error(
                    "bad_storage_path",
                    "Storage path must be an app files directory.",
                    null,
                )
                return
            }
            when (call.method) {
                "protectDirectory" -> {
                    // Android backup and device-transfer rules exclude the complete app data tree.
                    result.success(null)
                }
                "availableBytes" -> result.success(WritableStorage.availableBytes(directory))
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            result.error("storage_protection_failed", context.getString(R.string.storage_check_failed), null)
        }
    }
}

class LowStorageException : IOException("minimum free storage reserve unavailable")

object WritableStorage {
    const val MINIMUM_FREE_BYTES = 512L * 1024 * 1024

    fun availableBytes(directory: File): Long = StatFs(directory.path).availableBytes

    fun canWrite(availableBytes: Long, byteCount: Long): Boolean =
        byteCount >= 0 && availableBytes - byteCount >= MINIMUM_FREE_BYTES

    fun requireCapacity(directory: File, byteCount: Long) {
        if (!canWrite(availableBytes(directory), byteCount)) {
            throw LowStorageException()
        }
    }
}

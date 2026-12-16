package page.suchi.companion.storage

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.FlutterPlugin.FlutterPluginBinding
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding

// Workmanager creates its own FlutterEngine. Only the folder picker needs an Activity.
class SuchiStoragePlugin : FlutterPlugin, ActivityAware {
    private var folders: FolderChannel? = null
    private var storage: StorageChannel? = null

    override fun onAttachedToEngine(binding: FlutterPluginBinding) {
        folders = FolderChannel(binding)
        storage = StorageChannel(binding)
    }

    override fun onDetachedFromEngine(binding: FlutterPluginBinding) {
        folders?.close()
        folders = null
        storage?.close()
        storage = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        folders?.attachActivity(binding)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        folders?.detachActivity(forConfigChange = true)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        onAttachedToActivity(binding)
    }

    override fun onDetachedFromActivity() {
        folders?.detachActivity(forConfigChange = false)
    }
}

package com.meteor.kikoeruflutter

import android.app.Activity
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import androidx.activity.result.ActivityResult
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors

internal class DocumentExporter(
    private val activity: FragmentActivity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, DefaultLifecycleObserver {
    private val channel = MethodChannel(messenger, "com.meteor.kikoeruflutter/document_export")
    private val main = Handler(Looper.getMainLooper())
    private val writer = Executors.newSingleThreadExecutor()
    private val session = DocumentSaveSession(writer) { main.post(it) }
    private var pickerRequest: DocumentSaveSession.Request? = null
    private var launcher: ActivityResultLauncher<Intent>? = null
    private var pickerTimeout: Runnable? = null

    init {
        activity.lifecycle.addObserver(this)
        channel.setMethodCallHandler(this)
    }

    override fun onResume(owner: LifecycleOwner) {
        // A missing result must resolve once the app is foregrounded again.
        pickerTimeout?.let { main.postDelayed(it, 5_000L) }
    }

    override fun onPause(owner: LifecycleOwner) {
        // The picker can remain open indefinitely while this activity is paused.
        pickerTimeout?.let(main::removeCallbacks)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "save") {
            result.notImplemented()
            return
        }
        val args = call.arguments as? Map<*, *>
        val name = args?.get("fileName") as? String
        val mime = args?.get("mimeType") as? String
        val bytes = args?.get("bytes") as? ByteArray
        if (name.isNullOrEmpty() || mime.isNullOrEmpty() || bytes == null ||
            activity.isFinishing || activity.isDestroyed
        ) {
            result.success("failed")
            return
        }

        val request = session.begin(bytes) { result.success(it.name.lowercase(Locale.ROOT)) }
            ?: return
        pickerRequest = request
        try {
            // An expired or recreated picker must not deliver a result into a later save.
            val picker = activity.activityResultRegistry.register(
                "document-export-${UUID.randomUUID()}",
                ActivityResultContracts.StartActivityForResult(),
            ) { picked -> onPicked(request, picked) }
            launcher = picker
            pickerTimeout = Runnable {
                if (releasePicker(request)) session.picked(request, false, null)
            }
            picker.launch(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                type = mime
                putExtra(Intent.EXTRA_TITLE, name)
            })
            if (activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) {
                onResume(activity)
            }
        } catch (_: Exception) {
            releasePicker(request)
            session.picked(request, false, null)
        }
    }

    private fun onPicked(request: DocumentSaveSession.Request, result: ActivityResult) {
        if (!releasePicker(request)) return
        if (result.resultCode == Activity.RESULT_CANCELED) {
            session.picked(request, true, null)
            return
        }
        val opener = try {
            val uri = result.data?.data
            if (result.resultCode == Activity.RESULT_OK && uri?.scheme == "content" &&
                DocumentsContract.isDocumentUri(activity, uri)
            ) {
                val resolver = activity.applicationContext.contentResolver
                DocumentSaveSession.StreamOpener { resolver.openOutputStream(uri, "wt") }
            } else null
        } catch (_: Exception) {
            null
        }
        session.picked(request, false, opener)
    }

    private fun releasePicker(request: DocumentSaveSession.Request): Boolean {
        if (pickerRequest !== request) return false
        pickerRequest = null
        pickerTimeout?.let(main::removeCallbacks)
        pickerTimeout = null
        launcher?.unregister()
        launcher = null
        return true
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        activity.lifecycle.removeObserver(this)
        pickerRequest?.let(::releasePicker)
        session.close()
        writer.shutdownNow()
    }
}

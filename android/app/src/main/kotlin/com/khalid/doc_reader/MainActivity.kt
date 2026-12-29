package com.khalid.doc_reader

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.util.Base64
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.UUID

/**
 * Native side of DocReader.
 *
 * Everything document-related that Android itself does well lives here:
 * the system file picker (ACTION_OPEN_DOCUMENT, no storage permission),
 * receiving documents shared/opened from other apps (WhatsApp, Gmail,
 * file managers), copying them into the app's private library so they
 * stay readable offline, sharing, and tiny key/value persistence.
 * Rendering is done in Flutter by the bundled offline engines.
 */
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pendingPickResult: MethodChannel.Result? = null
    private var initialDocument: Map<String, Any?>? = null
    private var initialDocumentConsumed = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel?.setMethodCallHandler { call, result -> onMethodCall(call, result) }
        // Document the app was launched with, if any.
        initialDocument = documentFromIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val document = documentFromIntent(intent) ?: return
        // App was already running: hand the document straight to Flutter.
        channel?.invokeMethod("openedDocument", document)
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickDocuments" -> pickDocuments(result)
            "getInitialDocument" -> {
                if (initialDocumentConsumed) {
                    result.success(null)
                } else {
                    initialDocumentConsumed = true
                    result.success(initialDocument)
                }
            }
            "getState" -> {
                val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
                result.success(prefs.getString(STATE_KEY, null))
            }
            "setState" -> {
                val value = call.argument<String>("value")
                getSharedPreferences(PREFS, MODE_PRIVATE)
                    .edit()
                    .putString(STATE_KEY, value)
                    .apply()
                result.success(null)
            }
            "shareDocument" -> {
                val path = call.argument<String>("path")
                if (path == null) {
                    result.error("no_path", "No file to share", null)
                } else {
                    shareDocument(path, result)
                }
            }
            "deleteDocument" -> {
                val path = call.argument<String>("path")
                result.success(path != null && deleteLibraryFile(path))
            }
            "saveSample" -> {
                val name = call.argument<String>("name")
                val base64 = call.argument<String>("base64")
                if (name == null || base64 == null) {
                    result.error("no_sample", "Missing sample", null)
                } else {
                    result.success(saveSampleToLibrary(name, base64))
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun pickDocuments(result: MethodChannel.Result) {
        if (pendingPickResult != null) {
            result.error("busy", "A picker is already open", null)
            return
        }
        pendingPickResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_MIME_TYPES, SUPPORTED_MIME_TYPES)
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        @Suppress("DEPRECATION")
        startActivityForResult(intent, REQUEST_PICK)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_PICK) return
        val result = pendingPickResult ?: return
        pendingPickResult = null
        if (resultCode != RESULT_OK || data == null) {
            result.success(emptyList<Map<String, Any?>>())
            return
        }
        val uris = mutableListOf<Uri>()
        data.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let { uris.add(it) }
        }
        if (uris.isEmpty()) data.data?.let { uris.add(it) }
        // Copying can be slow for big files: keep it off the UI thread.
        Thread {
            val documents = uris.mapNotNull { copyUriToLibrary(it) }
            runOnUiThread { result.success(documents) }
        }.start()
    }

    /** Extracts (and copies in) a document from a VIEW/SEND intent. */
    private fun documentFromIntent(intent: Intent?): Map<String, Any?>? {
        if (intent == null) return null
        val uri: Uri? = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
                }
            }
            else -> null
        }
        return uri?.let { copyUriToLibrary(it) }
    }

    private fun libraryDir(): File = File(filesDir, "documents").apply { mkdirs() }

    /**
     * Copies [uri] into the private library and returns
     * {path, name, size}. Copying is what makes recents reliable: the
     * temporary URI grant from WhatsApp/Gmail expires, our copy does not.
     */
    private fun copyUriToLibrary(uri: Uri): Map<String, Any?>? {
        return try {
            var displayName: String? = null
            contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (index >= 0 && cursor.moveToFirst()) displayName = cursor.getString(index)
            }
            val name = sanitizeName(displayName ?: uri.lastPathSegment ?: "document")
            val target = File(libraryDir(), "${UUID.randomUUID()}_$name")
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(target).use { output -> input.copyTo(output) }
            } ?: return null
            mapOf("path" to target.absolutePath, "name" to name, "size" to target.length())
        } catch (e: Exception) {
            null
        }
    }

    /** Samples ship embedded (base64) in the Dart code; write once. */
    private fun saveSampleToLibrary(name: String, base64: String): Map<String, Any?>? {
        return try {
            // Reuse the same copy if the sample was already imported.
            val existing = libraryDir().listFiles()?.firstOrNull { it.name.endsWith("_$name") }
            val target = existing ?: File(libraryDir(), "${UUID.randomUUID()}_$name").also { file ->
                file.writeBytes(Base64.decode(base64, Base64.DEFAULT))
            }
            mapOf("path" to target.absolutePath, "name" to name, "size" to target.length())
        } catch (e: Exception) {
            null
        }
    }

    private fun sanitizeName(name: String): String {
        val cleaned = name.substringAfterLast('/').replace(Regex("[\\\\/:*?\"<>|]"), "_").trim()
        return cleaned.ifEmpty { "document" }
    }

    private fun deleteLibraryFile(path: String): Boolean {
        val file = File(path)
        // Only ever delete inside our own library folder.
        val library = libraryDir().canonicalPath
        if (!file.canonicalPath.startsWith(library)) return false
        return file.delete()
    }

    private fun shareDocument(path: String, result: MethodChannel.Result) {
        try {
            val file = File(path)
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val extension = file.extension.lowercase()
            val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
                ?: "application/octet-stream"
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = mime
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(intent, "Share document"))
            result.success(null)
        } catch (e: Exception) {
            result.error("share_failed", e.message, null)
        }
    }

    companion object {
        private const val CHANNEL = "doc_reader/native"
        private const val PREFS = "doc_reader"
        private const val STATE_KEY = "library_state"
        private const val REQUEST_PICK = 4101

        private val SUPPORTED_MIME_TYPES = arrayOf(
            "application/pdf",
            "application/msword",
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            "application/vnd.ms-word.document.macroEnabled.12",
            "application/vnd.ms-powerpoint",
            "application/vnd.openxmlformats-officedocument.presentationml.presentation",
            "application/vnd.ms-powerpoint.presentation.macroEnabled.12",
            "application/vnd.ms-excel",
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            "application/vnd.ms-excel.sheet.macroEnabled.12",
            "text/plain",
            "text/csv",
            "text/tab-separated-values",
            "text/markdown",
            "application/rtf",
            "text/rtf",
        )
    }
}

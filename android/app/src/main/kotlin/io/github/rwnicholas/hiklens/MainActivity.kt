package io.github.rwnicholas.hiklens

import android.content.ContentValues
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    companion object {
        private const val MEDIA_STORE_CHANNEL = "io.github.rwnicholas.hiklens/media_store"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MEDIA_STORE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveImage" -> {
                        val fileName = call.argument<String>("fileName")
                        val mimeType = call.argument<String>("mimeType") ?: "image/jpeg"
                        val bytes = call.argument<ByteArray>("bytes")
                        if (fileName.isNullOrBlank() || bytes == null || bytes.isEmpty()) {
                            result.error("INVALID_ARGS", "fileName and bytes are required", null)
                            return@setMethodCallHandler
                        }
                        try {
                            result.success(saveImageToMediaStore(fileName, mimeType, bytes))
                        } catch (err: Exception) {
                            result.error("SAVE_FAILED", err.message, null)
                        }
                    }
                    "saveVideo" -> {
                        val fileName = call.argument<String>("fileName")
                        val mimeType = call.argument<String>("mimeType") ?: "video/mp4"
                        val sourcePath = call.argument<String>("sourcePath")
                        if (fileName.isNullOrBlank() || sourcePath.isNullOrBlank()) {
                            result.error("INVALID_ARGS", "fileName and sourcePath are required", null)
                            return@setMethodCallHandler
                        }
                        try {
                            result.success(saveVideoToMediaStore(fileName, mimeType, sourcePath))
                        } catch (err: Exception) {
                            result.error("SAVE_FAILED", err.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun saveImageToMediaStore(fileName: String, mimeType: String, bytes: ByteArray): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, fileName)
                put(MediaStore.Images.Media.MIME_TYPE, mimeType)
                put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/HikLens")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
            val resolver = applicationContext.contentResolver
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                ?: error("Could not create MediaStore image entry")
            resolver.openOutputStream(uri)?.use { out ->
                out.write(bytes)
            } ?: error("Could not open MediaStore image output stream")
            values.clear()
            values.put(MediaStore.Images.Media.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return "Pictures/HikLens/$fileName"
        }

        val dir = File(
            applicationContext.getExternalFilesDir(Environment.DIRECTORY_PICTURES),
            "HikLens",
        )
        dir.mkdirs()
        val file = File(dir, fileName)
        FileOutputStream(file).use { it.write(bytes) }
        return file.absolutePath
    }

    private fun saveVideoToMediaStore(fileName: String, mimeType: String, sourcePath: String): String {
        val src = File(sourcePath)
        if (!src.isFile) error("Source recording file does not exist")

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Video.Media.DISPLAY_NAME, fileName)
                put(MediaStore.Video.Media.MIME_TYPE, mimeType)
                put(MediaStore.Video.Media.RELATIVE_PATH, "${Environment.DIRECTORY_MOVIES}/HikLens")
                put(MediaStore.Video.Media.IS_PENDING, 1)
            }
            val resolver = applicationContext.contentResolver
            val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
                ?: error("Could not create MediaStore video entry")
            resolver.openOutputStream(uri)?.use { out ->
                FileInputStream(src).use { input ->
                    input.copyTo(out)
                }
            } ?: error("Could not open MediaStore video output stream")
            values.clear()
            values.put(MediaStore.Video.Media.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return "Movies/HikLens/$fileName"
        }

        val dir = File(
            applicationContext.getExternalFilesDir(Environment.DIRECTORY_MOVIES),
            "HikLens",
        )
        dir.mkdirs()
        val dst = File(dir, fileName)
        src.copyTo(dst, overwrite = true)
        return dst.absolutePath
    }
}

package com.usekube.kubedesk.clipboard

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException

class ClipboardImageProvider : FileProvider()

class ClipboardImagesPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private lateinit var clipboard: ClipboardManager
    private lateinit var channel: MethodChannel

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        clipboard = requireNotNull(context.getSystemService(ClipboardManager::class.java))
        channel = MethodChannel(
            binding.binaryMessenger,
            "com.usekube.kubedesk/clipboard_images",
            StandardMethodCodec.INSTANCE,
            binding.binaryMessenger.makeBackgroundTaskQueue(),
        )
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "readPng" -> result.success(readPng())
                "writePng" -> {
                    val png = call.arguments as? ByteArray
                    if (png == null || png.size > MAX_PNG_BYTES || !png.hasPngSignature()) {
                        result.error("invalid_png", "Expected PNG bytes within the clipboard size limit", null)
                        return
                    }
                    writePng(png)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (error: ClipboardImageError) {
            result.error(error.code, error.message, null)
        } catch (_: IOException) {
            result.error("clipboard_io", "Could not read or write the clipboard image", null)
        } catch (_: SecurityException) {
            result.error("clipboard_access", "The system denied clipboard access", null)
        }
    }

    private fun readPng(): ByteArray? {
        val description = clipboard.primaryClipDescription ?: return null
        val imageClip = description.hasMimeType("image/*")
        if (!imageClip && !description.hasMimeType("text/uri-list")) return null
        val clip = clipboard.primaryClip ?: return null
        val resolver = context.contentResolver
        for (index in 0 until clip.itemCount) {
            val uri = clip.getItemAt(index).uri ?: continue
            if (uri.scheme != "content") continue
            val type = resolver.getType(uri)
            if (type?.startsWith("image/") != true && !(type == null && imageClip)) continue
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
            checkDimensions(bounds)
            if (bounds.outMimeType == "image/png") {
                // Preserve the original bytes so callers can recognize an image they just received.
                return resolver.openInputStream(uri)?.use { input ->
                    val output = PngOutput()
                    val buffer = ByteArray(8192)
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        output.write(buffer, 0, count)
                        if (output.tooLarge) throw ClipboardImageError("image_too_large", "Clipboard PNG exceeds the size limit")
                    }
                    output.toByteArray()
                }
            }
            val bitmap = resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it) }
                ?: throw ClipboardImageError("invalid_image", "Could not decode the clipboard image")
            return try {
                val output = PngOutput()
                val encoded = bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)
                if (output.tooLarge) throw ClipboardImageError("image_too_large", "Clipboard PNG exceeds the size limit")
                if (!encoded) throw ClipboardImageError("invalid_image", "Could not encode the clipboard image")
                output.toByteArray()
            } finally {
                bitmap.recycle()
            }
        }
        return null
    }

    private fun writePng(png: ByteArray) {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(png, 0, png.size, bounds)
        checkDimensions(bounds)
        val dir = File(context.cacheDir, "clipboard-images").apply { mkdirs() }
        val file = File.createTempFile("image-", ".png", dir)
        try {
            file.writeBytes(png)
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.clipboard.images", file)
            clipboard.setPrimaryClip(ClipData.newUri(context.contentResolver, "Image", uri))
        } catch (error: Exception) {
            file.delete()
            throw error
        }
        // The current clip remains readable until it is later replaced or the cache is cleared.
        dir.listFiles()?.filter { it != file }?.forEach { it.delete() }
    }

    private fun checkDimensions(bounds: BitmapFactory.Options) {
        val width = bounds.outWidth
        val height = bounds.outHeight
        if (width <= 0 || height <= 0) {
            throw ClipboardImageError("invalid_image", "Could not decode the clipboard image")
        }
        if (width > 16384 || height > 16384 || width.toLong() * height * 4 > 256L * 1024 * 1024) {
            throw ClipboardImageError("image_too_large", "Clipboard image dimensions exceed the size limit")
        }
    }

    private class ClipboardImageError(val code: String, message: String) : Exception(message)

    private class PngOutput : ByteArrayOutputStream() {
        var tooLarge = false
            private set

        override fun write(bytes: ByteArray, offset: Int, length: Int) {
            tooLarge = tooLarge || length > MAX_PNG_BYTES - size()
            if (!tooLarge) super.write(bytes, offset, length)
        }
    }

    private fun ByteArray.hasPngSignature(): Boolean =
        size >= PNG_SIGNATURE.size && PNG_SIGNATURE.indices.all { this[it] == PNG_SIGNATURE[it] }

    private companion object {
        const val MAX_PNG_BYTES = 8 * 1024 * 1024
        val PNG_SIGNATURE = byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a)
    }
}

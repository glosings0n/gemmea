package com.musantek.juamea

import android.content.ComponentName
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.provider.MediaStore
import android.util.Log
import androidx.core.content.FileProvider
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.musantek.juamea/media_scanner"
    private val NURU_CHANNEL = "com.musantek.juamea/nuru_vision"

    private val mainHandler = Handler(Looper.getMainLooper())
    private val visionExecutor = Executors.newSingleThreadExecutor()
    private var visionClient: NuruVisionIpcClient? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NURU_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "classifyCrop") {
                val bytes = call.argument<ByteArray>("imageBytes")
                if (bytes == null || bytes.isEmpty()) {
                    result.error("BAD_ARGS", "Missing imageBytes", null)
                    return@setMethodCallHandler
                }
                val assetKey = try {
                    FlutterInjector.instance().flutterLoader()
                        .getLookupKeyForAsset("assets/models/sautilm-nuru-agri.tflite")
                } catch (_: Exception) {
                    "flutter_assets/assets/models/sautilm-nuru-agri.tflite"
                }

                visionExecutor.execute {
                    try {
                        val client = synchronized(this) {
                            visionClient ?: NuruVisionIpcClient(applicationContext).also {
                                visionClient = it
                            }
                        }
                        val probs = client.classify(bytes, assetKey)
                        mainHandler.post { result.success(probs) }
                    } catch (e: Exception) {
                        Log.e("JuameaNuru", "Isolated classifyCrop failed: ${e.javaClass.name}: ${e.message}", e)
                        mainHandler.post { result.success(null) }
                    }
                }
            } else {
                result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "scanFile") {
                val path = call.argument<String>("path")
                if (path != null) {
                    try {
                        val file = File(path)
                        // 1. Scan file using Android MediaScannerConnection
                        MediaScannerConnection.scanFile(
                            context,
                            arrayOf(file.absolutePath),
                            arrayOf("application/pdf")
                        ) { _, _ -> }

                        // 2. On Android 10+ (API 29+), also register directly into MediaStore Downloads/Documents
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && file.exists()) {
                            try {
                                val contentValues = ContentValues().apply {
                                    put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
                                    put(MediaStore.MediaColumns.MIME_TYPE, "application/pdf")
                                    put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOCUMENTS + "/Juamea")
                                }
                                val uri = contentResolver.insert(MediaStore.Files.getContentUri("external"), contentValues)
                                uri?.let { u ->
                                    contentResolver.openOutputStream(u)?.use { os ->
                                        file.inputStream().use { isStream ->
                                            isStream.copyTo(os)
                                        }
                                    }
                                }
                            } catch (_: Exception) {}
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("SCAN_ERROR", e.localizedMessage, null)
                    }
                } else {
                    result.error("BAD_ARGS", "Missing path argument", null)
                }
            } else if (call.method == "openFile") {
                val path = call.argument<String>("path")
                if (path != null) {
                    try {
                        val file = File(path)
                        if (file.exists()) {
                            val uri = FileProvider.getUriForFile(
                                context,
                                "${context.packageName}.fileprovider",
                                file
                            )
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/pdf")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            try {
                                startActivity(intent)
                            } catch (e: Exception) {
                                val chooser = Intent.createChooser(intent, "Ouvrir le PDF avec")
                                chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(chooser)
                            }
                            result.success(true)
                        } else {
                            result.error("FILE_NOT_FOUND", "File does not exist: $path", null)
                        }
                    } catch (e: Exception) {
                        result.error("OPEN_ERROR", e.localizedMessage, null)
                    }
                } else {
                    result.error("BAD_ARGS", "Missing path argument", null)
                }
            } else {
                result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        try {
            visionClient?.release()
            visionClient = null
        } catch (_: Exception) {}
        try {
            visionExecutor.shutdownNow()
        } catch (_: Exception) {}
        super.onDestroy()
    }
}

/**
 * IPC client communicating with `NuruVisionService` in `:nuru_vision` via temp file + Messenger.
 * Main process never loads `libtensorflowlite_jni.so`, eliminating native ELF collision with `libLiteRtLm.so`.
 */
private class NuruVisionIpcClient(private val appContext: Context) {
    private val reqIdGen = AtomicInteger(1)
    private val pendingReplies = ConcurrentHashMap<Int, CompletableFuture<List<Double>?>>()
    private val replyThread = HandlerThread("NuruVisionClientReply").apply { start() }
    private val replyMessenger = Messenger(object : Handler(replyThread.looper) {
        override fun handleMessage(msg: Message) {
            if (msg.what != NuruVisionService.MSG_RESULT) {
                super.handleMessage(msg)
                return
            }
            val data = msg.data
            val reqId = data.getInt(NuruVisionService.KEY_REQUEST_ID, -1)
            val future = pendingReplies.remove(reqId) ?: return
            val probs = data.getDoubleArray(NuruVisionService.KEY_PROBS)
            val err = data.getString(NuruVisionService.KEY_ERROR)
            if (probs != null) {
                future.complete(probs.toList())
            } else {
                Log.e("JuameaNuru", "Isolated vision service error for req=$reqId: $err")
                future.complete(null)
            }
        }
    })

    @Volatile
    private var serviceMessenger: Messenger? = null
    @Volatile
    private var isBound = false
    private var bindFuture: CompletableFuture<Messenger>? = null
    private val bindLock = Any()

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            synchronized(bindLock) {
                val messenger = Messenger(service)
                serviceMessenger = messenger
                isBound = true
                bindFuture?.complete(messenger)
                bindFuture = null
            }
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            failAllPending("NuruVisionService disconnected")
        }

        override fun onBindingDied(name: ComponentName?) {
            failAllPending("NuruVisionService binding died")
            synchronized(bindLock) {
                try {
                    if (isBound) appContext.unbindService(this)
                } catch (_: Exception) {}
                isBound = false
                serviceMessenger = null
                bindFuture = null
            }
        }
    }

    private fun failAllPending(reason: String) {
        Log.w("JuameaNuru", reason)
        synchronized(bindLock) {
            serviceMessenger = null
            bindFuture?.completeExceptionally(IllegalStateException(reason))
            bindFuture = null
        }
        for ((id, f) in pendingReplies) {
            if (pendingReplies.remove(id, f)) {
                f.complete(null)
            }
        }
    }

    private fun ensureBound(): Messenger {
        val existing = serviceMessenger
        if (existing != null) return existing

        val future: CompletableFuture<Messenger>
        synchronized(bindLock) {
            val current = serviceMessenger
            if (current != null) return current
            val inFlight = bindFuture
            if (inFlight != null) {
                future = inFlight
            } else {
                val created = CompletableFuture<Messenger>()
                bindFuture = created
                val intent = Intent(appContext, NuruVisionService::class.java)
                val ok = appContext.bindService(intent, connection, Context.BIND_AUTO_CREATE)
                if (!ok) {
                    bindFuture = null
                    throw IllegalStateException("Failed to bind NuruVisionService")
                }
                future = created
            }
        }
        return future.get(10, TimeUnit.SECONDS)
    }

    fun classify(imageBytes: ByteArray, assetKey: String): List<Double>? {
        val reqId = reqIdGen.getAndIncrement()
        val tempFile = File(appContext.cacheDir, "nuru_ipc_${reqId}_${System.nanoTime()}.img")
        val replyFuture = CompletableFuture<List<Double>?>()
        pendingReplies[reqId] = replyFuture
        return try {
            tempFile.writeBytes(imageBytes)
            val target = ensureBound()
            val msg = Message.obtain(null, NuruVisionService.MSG_CLASSIFY).apply {
                replyTo = replyMessenger
                data = Bundle().apply {
                    putInt(NuruVisionService.KEY_REQUEST_ID, reqId)
                    putString(NuruVisionService.KEY_IMAGE_PATH, tempFile.absolutePath)
                    putString(NuruVisionService.KEY_ASSET_KEY, assetKey)
                }
            }
            target.send(msg)
            replyFuture.get(15, TimeUnit.SECONDS)
        } catch (e: Exception) {
            pendingReplies.remove(reqId)
            Log.e("JuameaNuru", "IPC classify failed for req=$reqId: ${e.javaClass.name}: ${e.message}", e)
            null
        } finally {
            pendingReplies.remove(reqId)
            try {
                if (tempFile.exists()) tempFile.delete()
            } catch (_: Exception) {}
        }
    }

    fun release() {
        failAllPending("NuruVisionIpcClient released")
        synchronized(bindLock) {
            if (isBound) {
                try {
                    appContext.unbindService(connection)
                } catch (_: Exception) {}
                isBound = false
            }
            serviceMessenger = null
        }
        try {
            replyThread.quitSafely()
        } catch (_: Exception) {}
    }
}

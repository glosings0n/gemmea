package com.musantek.juamea

import android.app.Service
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Message
import android.os.Messenger
import android.util.Log
import java.io.File

/**
 * Isolated Android process service (`android:process=":nuru_vision"`) hosting
 * SautiLM-Nuru-Agri TFLite INT8 inference.
 *
 * Keeping `libtensorflowlite_jni.so` strictly inside `:nuru_vision` guarantees zero
 * native ELF symbol collision with `libLiteRtLm.so` loaded in the main process
 * (`com.musantek.juamea`) when the farmer uses both leaf scanning and offline chat.
 */
class NuruVisionService : Service() {
    companion object {
        const val TAG = "JuameaNuruService"
        const val MSG_CLASSIFY = 1
        const val MSG_RESULT = 2
        const val KEY_REQUEST_ID = "request_id"
        const val KEY_IMAGE_PATH = "image_path"
        const val KEY_ASSET_KEY = "asset_key"
        const val KEY_PROBS = "probs"
        const val KEY_ERROR = "error"
    }

    private lateinit var workerThread: HandlerThread
    private lateinit var serviceMessenger: Messenger
    private var interpreter: NuruVisionInterpreter? = null
    private var loadedAssetKey: String? = null

    override fun onCreate() {
        super.onCreate()
        workerThread = HandlerThread("NuruVisionWorker").apply { start() }
        val workerHandler = object : Handler(workerThread.looper) {
            override fun handleMessage(msg: Message) {
                if (msg.what != MSG_CLASSIFY) {
                    super.handleMessage(msg)
                    return
                }
                val replyTo = msg.replyTo ?: return
                val data = msg.data
                val requestId = data.getInt(KEY_REQUEST_ID, -1)
                val imagePath = data.getString(KEY_IMAGE_PATH)
                val assetKey = data.getString(KEY_ASSET_KEY) ?: NuruVisionInterpreter.DEFAULT_ASSET_KEY

                val replyBundle = Bundle().apply {
                    putInt(KEY_REQUEST_ID, requestId)
                }

                try {
                    if (imagePath.isNullOrBlank()) {
                        replyBundle.putString(KEY_ERROR, "Missing image_path")
                    } else {
                        val file = File(imagePath)
                        if (!file.exists()) {
                            replyBundle.putString(KEY_ERROR, "Image file not found: $imagePath")
                        } else {
                            val bytes = file.readBytes()
                            val runner = getOrCreateInterpreter(assetKey)
                            val probs = runner.classify(bytes)
                            if (probs != null) {
                                replyBundle.putDoubleArray(KEY_PROBS, probs.toDoubleArray())
                            } else {
                                replyBundle.putString(KEY_ERROR, "NuruVisionInterpreter returned null probabilities")
                            }
                        }
                    }
                } catch (t: Throwable) {
                    Log.e(TAG, "Isolated TFLite classification failed: ${t.javaClass.name}: ${t.message}", t)
                    replyBundle.putString(KEY_ERROR, "${t.javaClass.simpleName}: ${t.message}")
                }

                try {
                    val replyMsg = Message.obtain(null, MSG_RESULT).apply {
                        this.data = replyBundle
                    }
                    replyTo.send(replyMsg)
                } catch (e: Exception) {
                    Log.e(TAG, "Failed to send IPC reply for req=$requestId", e)
                }
            }
        }
        serviceMessenger = Messenger(workerHandler)
        Log.i(TAG, "NuruVisionService started in isolated process :nuru_vision (pid=${android.os.Process.myPid()})")
    }

    private fun getOrCreateInterpreter(assetKey: String): NuruVisionInterpreter {
        val current = interpreter
        if (current != null && loadedAssetKey == assetKey) {
            return current
        }
        current?.close()
        return NuruVisionInterpreter(applicationContext, assetKey).also {
            interpreter = it
            loadedAssetKey = assetKey
        }
    }

    override fun onBind(intent: Intent?): IBinder = serviceMessenger.binder

    override fun onDestroy() {
        try {
            interpreter?.close()
            interpreter = null
        } catch (_: Exception) {}
        try {
            workerThread.quitSafely()
        } catch (_: Exception) {}
        super.onDestroy()
    }
}

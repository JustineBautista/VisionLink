package com.example.visionlink_app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.os.Handler
import android.os.Looper
import com.google.mediapipe.framework.image.BitmapImageBuilder
import android.os.SystemClock
import com.google.mediapipe.tasks.core.BaseOptions
import com.google.mediapipe.tasks.core.Delegate
import com.google.mediapipe.tasks.vision.core.RunningMode
import com.google.mediapipe.tasks.vision.gesturerecognizer.GestureRecognizer
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Finds hands in camera frames with MediaPipe and returns their 21 joints.
 * The app turns the joints into sign-language letters.
 *
 * Channel "visionlink/hands":
 *  - start()  loads the model (assets/gesture_recognizer.task)
 *  - detectJpeg({jpeg, turns}) -> the same, for a JPEG picture turned upright by quarter turns
 *  - detect({width, height, rotation, mirror, y, u, v, yRowStride, uvRowStride, uvPixelStride})
 *      -> list of {landmarks: [x, y, z] * 21 (0..1 in the upright frame), handedness, score}
 *  - stop()
 */
class HandTracker(private val context: Context) : MethodChannel.MethodCallHandler {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var recognizer: GestureRecognizer? = null

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> worker.execute { start(result) }
            "detect" -> worker.execute { detect(call, result) }
            "detectJpeg" -> worker.execute { detect(call, result) }
            "stop" -> worker.execute {
                recognizer?.close()
                recognizer = null
                main.post { result.success(null) }
            }
            else -> result.notImplemented()
        }
    }

    /** Timestamps for VIDEO mode must always increase. */
    private var lastTimestamp = 0L

    private fun create(delegate: Delegate): GestureRecognizer {
        val base = BaseOptions.builder()
            .setModelAssetPath("gesture_recognizer.task")
            .setDelegate(delegate)
            .build()
        val options = GestureRecognizer.GestureRecognizerOptions.builder()
            .setBaseOptions(base)
            // VIDEO mode follows a hand it has found instead of searching the
            // whole picture again every frame, which is several times faster.
            .setRunningMode(RunningMode.VIDEO)
            .setNumHands(1)
            .setMinHandDetectionConfidence(0.5f)
            .setMinHandPresenceConfidence(0.5f)
            .setMinTrackingConfidence(0.5f)
            .build()
        return GestureRecognizer.createFromOptions(context, options)
    }

    private fun start(result: MethodChannel.Result) {
        try {
            if (recognizer == null) {
                // The graphics chip is faster; not every phone supports it.
                recognizer = try {
                    create(Delegate.GPU)
                } catch (e: Throwable) {
                    create(Delegate.CPU)
                }
            }
            main.post { result.success(true) }
        } catch (e: Throwable) {
            main.post { result.error("start_failed", e.message, null) }
        }
    }

    private fun detect(call: MethodCall, result: MethodChannel.Result) {
        val model = recognizer
        if (model == null) {
            main.post { result.error("not_started", "Call start first", null) }
            return
        }
        try {
            val bitmap = if (call.method == "detectJpeg") jpegToBitmap(call) else toUprightBitmap(call)
            lastTimestamp = maxOf(SystemClock.uptimeMillis(), lastTimestamp + 1)
            val found = model.recognizeForVideo(BitmapImageBuilder(bitmap).build(), lastTimestamp)
            val hands = ArrayList<Map<String, Any>>()
            for (i in found.landmarks().indices) {
                val points = ArrayList<Double>(63)
                for (p in found.landmarks()[i]) {
                    points.add(p.x().toDouble())
                    points.add(p.y().toDouble())
                    points.add(p.z().toDouble())
                }
                val side = found.handedness().getOrNull(i)?.firstOrNull()
                hands.add(
                    mapOf(
                        "landmarks" to points,
                        "handedness" to (side?.categoryName() ?: ""),
                        "score" to (side?.score()?.toDouble() ?: 0.0),
                        "imageWidth" to bitmap.width,
                        "imageHeight" to bitmap.height,
                    )
                )
            }
            main.post { result.success(hands) }
        } catch (e: Throwable) {
            main.post { result.error("detect_failed", e.message, null) }
        }
    }

    /** Decodes a JPEG (e.g. a frame from the glasses camera) and turns it upright. */
    private fun jpegToBitmap(call: MethodCall): Bitmap {
        val jpeg = call.argument<ByteArray>("jpeg")!!
        val turns = (call.argument<Int>("turns") ?: 0) % 4
        val raw = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size)
            ?: throw IllegalArgumentException("Not a picture")
        if (turns == 0) return raw
        val matrix = Matrix()
        matrix.postRotate(90f * turns)
        return Bitmap.createBitmap(raw, 0, 0, raw.width, raw.height, matrix, true)
    }

    /** Converts a YUV_420_888 camera frame to an upright (and, for selfies, mirrored) bitmap. */
    private fun toUprightBitmap(call: MethodCall): Bitmap {
        val w = call.argument<Int>("width")!!
        val h = call.argument<Int>("height")!!
        val rotation = call.argument<Int>("rotation") ?: 0
        val mirror = call.argument<Boolean>("mirror") ?: false
        val y = call.argument<ByteArray>("y")!!
        val u = call.argument<ByteArray>("u")!!
        val v = call.argument<ByteArray>("v")!!
        val yRow = call.argument<Int>("yRowStride")!!
        val uvRow = call.argument<Int>("uvRowStride")!!
        val uvPixel = call.argument<Int>("uvPixelStride")!!

        // Half size: the hand model shrinks pictures to ~224 px anyway, and a
        // quarter of the pixels makes this conversion four times faster.
        val ow = w / 2
        val oh = h / 2
        val argb = IntArray(ow * oh)
        for (orow in 0 until oh) {
            val row = orow * 2
            val yBase = row * yRow
            val uvBase = (row shr 1) * uvRow
            val out = orow * ow
            for (ocol in 0 until ow) {
                val col = ocol * 2
                val luma = y[yBase + col].toInt() and 0xff
                val uvIndex = uvBase + (col shr 1) * uvPixel
                val cb = (u[uvIndex].toInt() and 0xff) - 128
                val cr = (v[uvIndex].toInt() and 0xff) - 128
                val r = (luma + 1.402f * cr).toInt().coerceIn(0, 255)
                val g = (luma - 0.344f * cb - 0.714f * cr).toInt().coerceIn(0, 255)
                val b = (luma + 1.772f * cb).toInt().coerceIn(0, 255)
                argb[out + ocol] = (0xff shl 24) or (r shl 16) or (g shl 8) or b
            }
        }
        val raw = Bitmap.createBitmap(argb, ow, oh, Bitmap.Config.ARGB_8888)
        if (rotation == 0 && !mirror) return raw
        val matrix = Matrix()
        matrix.postRotate(rotation.toFloat())
        if (mirror) matrix.postScale(-1f, 1f)
        return Bitmap.createBitmap(raw, 0, 0, ow, oh, matrix, true)
    }

    fun dispose() {
        worker.execute {
            recognizer?.close()
            recognizer = null
        }
        worker.shutdown()
    }
}

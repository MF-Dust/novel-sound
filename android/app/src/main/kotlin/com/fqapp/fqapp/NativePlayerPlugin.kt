package com.fqapp.fqapp

import android.Manifest
import android.app.Activity
import android.app.ForegroundServiceStartNotAllowedException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.AudioTrack
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSourceException
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.HttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.upstream.DefaultBandwidthMeter
import com.example.shortplay.CryptoNative
import com.example.shortplay.HttpBridge
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.EOFException
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

/** 播放器日志 tag：类内与顶层 [buildPlayer] 共用，避免两处字面量漂移。 */
internal const val PLAYER_LOG_TAG = "NativePlayerPlugin"

/**
 * 起播诊断日志开关：只在 debuggable 包上打开，release 的 logcat 不该被每次
 * open 刷一条。由 [NativePlayerPlugin.onAttachedToEngine] 按 ApplicationInfo 设置；
 * 默认关闭也顺带保住 JVM 单测（`android.util.Log` 没有桩）。
 */
@Volatile
internal var playerDiagnosticsEnabled = false

/**
 * Native ExoPlayer host for DRM (CENC) audiobook audio playback.
 * Decrypted plaintext is served to ExoPlayer through a [CryptoDataSource] backed
 * by the C crypto core; events are pushed to Flutter over an EventChannel.
 */
@androidx.annotation.OptIn(UnstableApi::class)
class NativePlayerPlugin internal constructor(
    private val cryptoStream: CryptoStream = JniCryptoStream,
    private val playerFactory: (Context, PlayerBuildOptions) -> ExoPlayer = ::buildPlayer
) : FlutterPlugin,
    MethodChannel.MethodCallHandler,
    ActivityAware,
    PluginRegistry.RequestPermissionsResultListener {

    companion object {
        private const val TAG = PLAYER_LOG_TAG
        private const val POST_NOTIFICATIONS_REQUEST = 7412

        @Volatile private var instance: NativePlayerPlugin? = null

        fun dispatchNotificationAction(action: String) {
            instance?.let { plugin ->
                plugin.handler.post {
                    if (plugin.attachedToEngine) {
                        plugin.methodChannel.invokeMethod(
                            "onNotificationAction",
                            mapOf("action" to action)
                        )
                    }
                }
            }
        }
    }

    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var flutterBinding: FlutterPlugin.FlutterPluginBinding

    @Volatile private var attachedToEngine = false

    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var notificationPermissionRequested = false
    private val players = ConcurrentHashMap<Int, PlayerInstance>()
    private val pendingPlayerIds = ConcurrentHashMap.newKeySet<Int>()
    private val nextId = AtomicInteger(1)
    private val handler = Handler(Looper.getMainLooper())

    private var eventSink: EventChannel.EventSink? = null
    private var noisyReceiverRegistered = false

    private val becomingNoisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (AudioManager.ACTION_AUDIO_BECOMING_NOISY == intent?.action) {
                players.values.forEach { playerInstance ->
                    try {
                        playerInstance.player.pause()
                    } catch (t: Throwable) {
                        Log.w(TAG, "pause on becoming noisy failed: ${t.javaClass.simpleName}")
                    }
                }
                handler.post {
                    if (attachedToEngine) {
                        methodChannel.invokeMethod("onAudioBecomingNoisy", null)
                    }
                }
            }
        }
    }

    private data class PlayerInstance(
        val id: Int,
        val player: ExoPlayer,
        val diagnosticUrl: String? = null,
        var positionUpdater: Runnable? = null
    )

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        attachedToEngine = true
        instance = this
        flutterBinding = binding
        // applicationInfo 在 JVM 单测里是 null（Context 是 mock），这里必须容忍；
        // 生产环境的 applicationContext 由 Flutter 引擎给出，不受影响。
        playerDiagnosticsEnabled =
            ((binding.applicationContext.applicationInfo?.flags ?: 0) and
                ApplicationInfo.FLAG_DEBUGGABLE) != 0
        // The offline-file bridge only serves file:// URLs inside the app's
        // download/cache trees; configure it before any playback can occur.
        HttpBridge.configure(binding.applicationContext)
        methodChannel = MethodChannel(binding.binaryMessenger, "fqapp/native_player")
        methodChannel.setMethodCallHandler(this)
        eventChannel = EventChannel(binding.binaryMessenger, "fqapp/native_player/events")
        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                eventSink = events
            }
            override fun onCancel(arguments: Any?) {
                eventSink = null
            }
        })
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        activityBinding = binding
        binding.addRequestPermissionsResultListener(this)
    }
    override fun onDetachedFromActivityForConfigChanges() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        activity = null
    }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
        activityBinding = binding
        binding.addRequestPermissionsResultListener(this)
    }
    override fun onDetachedFromActivity() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        activity = null
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray): Boolean =
        requestCode == POST_NOTIFICATIONS_REQUEST

    private fun requestNotificationPermissionIfNeeded() {
        val currentActivity = activity ?: return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            currentActivity.applicationInfo.targetSdkVersion < Build.VERSION_CODES.TIRAMISU
        ) {
            return
        }
        if (ContextCompat.checkSelfPermission(
                currentActivity,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED || notificationPermissionRequested
        ) {
            return
        }
        notificationPermissionRequested = true
        try {
            ActivityCompat.requestPermissions(
                currentActivity,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                POST_NOTIFICATIONS_REQUEST
            )
        } catch (error: Throwable) {
            notificationPermissionRequested = false
            Log.w(TAG, "notification permission request failed", error)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        attachedToEngine = false
        if (instance === this) instance = null
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        activity = null
        unregisterNoisyReceiver(binding.applicationContext)
        binding.applicationContext.stopService(
            Intent(binding.applicationContext, ListenKeepAliveService::class.java)
        )
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        players.keys.toList().forEach { id ->
            try {
                disposePlayer(id)
            } catch (error: Throwable) {
                Log.w(TAG, "dispose failed for player $id: ${error.javaClass.simpleName}")
            }
        }
        handler.removeCallbacksAndMessages(null)
        pendingPlayerIds.clear()
        eventSink = null
    }

    private fun registerNoisyReceiver(context: Context) {
        if (!noisyReceiverRegistered) {
            try {
                val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
                context.registerReceiver(becomingNoisyReceiver, filter)
                noisyReceiverRegistered = true
            } catch (t: Throwable) {
                Log.w(TAG, "register noisy receiver failed", t)
            }
        }
    }

    private fun unregisterNoisyReceiver(context: Context) {
        if (noisyReceiverRegistered) {
            try {
                context.unregisterReceiver(becomingNoisyReceiver)
            } catch (t: Throwable) {
                Log.w(TAG, "unregister noisy receiver failed", t)
            }
            noisyReceiverRegistered = false
        }
    }

    /**
     * Required method-call argument. A missing/null argument reports
     * INVALID_ARGUMENT to Dart instead of crashing the plugin on `!!`.
     */
    private fun <T> MethodCall.requiredArgument(name: String, result: MethodChannel.Result): T? {
        val value = argument<T>(name)
        if (value == null) {
            result.error("INVALID_ARGUMENT", "Missing required argument: $name", null)
        }
        return value
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getDiagnosticEnvironment" -> result.success(
                mapOf(
                    "model" to "${Build.MANUFACTURER} ${Build.MODEL}",
                    "system" to "Android ${Build.VERSION.RELEASE} (SDK ${Build.VERSION.SDK_INT})"
                )
            )
            "create" -> {
                val cdnUrl = call.requiredArgument<String>("cdnUrl", result) ?: return
                val keyHex = call.requiredArgument<String>("keyHex", result) ?: return
                val audioOnly = call.argument<Boolean>("audioOnly") == true
                val rateEngine = if (audioOnly) {
                    AudioRateEngine.fromName(call.argument<String>("audioRateEngine"))
                } else {
                    AudioRateEngine.BUILT_IN
                }
                handleCreate(
                    cdnUrl,
                    keyHex,
                    PlayerBuildOptions(audioOnly, rateEngine),
                    call.argument<Number>("startPositionMs")?.toLong()?.coerceAtLeast(0L) ?: 0L,
                    result
                )
            }

            "play" -> {
                val id = call.requiredArgument<Int>("id", result) ?: return
                players[id]?.player?.play()
                result.success(null)
            }

            "pause" -> {
                val id = call.requiredArgument<Int>("id", result) ?: return
                players[id]?.player?.pause()
                result.success(null)
            }

            "seek" -> {
                val id = call.requiredArgument<Int>("id", result) ?: return
                val positionMs =
                    call.requiredArgument<Number>("positionMs", result)?.toLong() ?: return
                players[id]?.player?.seekTo(positionMs)
                result.success(null)
            }

            "setVolume" -> {
                val id = call.requiredArgument<Int>("id", result) ?: return
                val volume = call.requiredArgument<Number>("volume", result)?.toFloat() ?: return
                players[id]?.player?.volume = volume
                result.success(null)
            }

            "setRate" -> {
                val id = call.requiredArgument<Int>("id", result) ?: return
                val rate = call.requiredArgument<Number>("rate", result)?.toFloat() ?: return
                players[id]?.player?.playbackParameters = PlaybackParameters(rate)
                result.success(null)
            }

            "getStatistics" -> {
                val id = call.requiredArgument<Int>("id", result) ?: return
                val readStatistics = { result.success(playbackStatistics(id)) }
                if (Looper.myLooper() == Looper.getMainLooper()) {
                    readStatistics()
                } else {
                    handler.post { readStatistics() }
                }
            }

            "dispose" -> {
                val id = call.requiredArgument<Int>("id", result) ?: return
                disposePlayer(id)
                result.success(null)
            }

            "setKeepScreenOn" -> {
                val on = call.argument<Boolean>("on") ?: false
                handler.post {
                    activity?.window?.let { w ->
                        if (on) {
                            w.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            w.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                    }
                }
                result.success(null)
            }

            "startListenForeground" -> {
                val context = activity ?: flutterBinding.applicationContext
                requestNotificationPermissionIfNeeded()
                val intent = Intent(context, ListenKeepAliveService::class.java).apply {
                    putExtra(ListenKeepAliveService.EXTRA_TITLE, call.argument<String>("title"))
                    putExtra(ListenKeepAliveService.EXTRA_EPISODE, call.argument<String>("episode"))
                    // 通知大图与媒体卡封面用当前作品封面（issue #123）。空串时
                    // 服务退回应用图标。
                    putExtra(
                        ListenKeepAliveService.EXTRA_COVER_URL,
                        call.argument<String>("coverUrl")
                    )
                    putExtra(
                        ListenKeepAliveService.EXTRA_PLAYING,
                        call.argument<Boolean>("playing") ?: true
                    )
                    putExtra(
                        ListenKeepAliveService.EXTRA_HAS_PREV,
                        call.argument<Boolean>("hasPrev") ?: true
                    )
                    putExtra(
                        ListenKeepAliveService.EXTRA_HAS_NEXT,
                        call.argument<Boolean>("hasNext") ?: true
                    )
                    // 进度条与两侧时间全靠这三个值；漏传就等于永远上报 0/0。
                    putExtra(
                        ListenKeepAliveService.EXTRA_POSITION_MS,
                        call.argument<Number>("positionMs")?.toLong() ?: 0L
                    )
                    putExtra(
                        ListenKeepAliveService.EXTRA_DURATION_MS,
                        call.argument<Number>("durationMs")?.toLong() ?: 0L
                    )
                    putExtra(
                        ListenKeepAliveService.EXTRA_SPEED,
                        call.argument<Number>("speed")?.toFloat() ?: 1f
                    )
                }
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        context.startForegroundService(intent)
                    } else {
                        context.startService(intent)
                    }
                    registerNoisyReceiver(context)
                    result.success(null)
                } catch (error: Throwable) {
                    Log.w(TAG, "listen foreground start failed", error)
                    // A swallowed failure used to report success, leaving
                    // Dart believing the keep-alive notification was up while
                    // playback could be frozen by the OEM. Distinguish the
                    // common failure modes so the caller can tell a
                    // background-start ban apart from a permission/state error.
                    // (Dart treats this call as best-effort and catches the
                    // error; see NativePlayer.startListenForeground.)
                    val code = when {
                        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                            error is ForegroundServiceStartNotAllowedException ->
                            "FOREGROUND_SERVICE_NOT_ALLOWED"

                        error is SecurityException -> "FOREGROUND_SERVICE_SECURITY"

                        error is IllegalStateException -> "FOREGROUND_SERVICE_STATE"

                        else -> "FOREGROUND_SERVICE_FAILED"
                    }
                    result.error(
                        code,
                        "Failed to start listen foreground service: ${error.javaClass.simpleName}",
                        null
                    )
                }
            }

            "stopListenForeground" -> {
                val context = activity ?: flutterBinding.applicationContext
                try {
                    context.stopService(Intent(context, ListenKeepAliveService::class.java))
                    unregisterNoisyReceiver(context)
                } catch (error: Throwable) {
                    Log.w(TAG, "listen foreground stop failed", error)
                }
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    private fun playbackStatistics(id: Int): Map<String, Any> {
        val player = players[id]?.player ?: return emptyMap()
        return try {
            val audioFormat = player.audioFormat
            val bandwidthMeter = DefaultBandwidthMeter.getSingletonInstance(
                flutterBinding.applicationContext
            )

            buildMap {
                fun putPositive(key: String, value: Int) {
                    if (value > 0) put(key, value)
                }

                fun putText(key: String, value: String?) {
                    value?.takeIf { it.isNotBlank() }?.let { put(key, it) }
                }

                audioFormat?.let { format ->
                    putText("audioCodec", format.codecs)
                    putText("audioMimeType", format.sampleMimeType)
                    putPositive("audioBitrate", format.bitrate)
                }
                player.totalBufferedDuration.takeIf { it >= 0L }?.let {
                    put("bufferedDurationMs", it)
                }
                bandwidthMeter.bitrateEstimate.takeIf { it > 0L }?.let {
                    put("estimatedBandwidthBps", it)
                }
            }
        } catch (error: Throwable) {
            Log.w(TAG, "read playback statistics failed: ${error.javaClass.simpleName}")
            emptyMap()
        }
    }

    private fun handleCreate(cdnUrl: String, keyHex: String, options: PlayerBuildOptions, startPositionMs: Long, result: MethodChannel.Result) {
        // Note: deferred CDN I/O — see .agents/notes/implemented/bug-fix/2026-09-17-reviewed-runtime-boundaries.md.
        val playerId = nextId.getAndIncrement()
        pendingPlayerIds.add(playerId)
        result.success(mapOf("playerId" to playerId, "textureId" to -1))

        if (keyHex.isEmpty()) {
            handler.post {
                createPlayerWithUri(playerId, cdnUrl, options, startPositionMs)
            }
        } else {
            try {
                cryptoStream.ensureInitialized()
                // Media3 opens and validates the stream on its loader thread.
                // A separate probe repeats all metadata I/O and cannot be
                // cancelled while the native open is still obtaining a handle.
                handler.post {
                    createPlayerWithCrypto(playerId, cdnUrl, keyHex, options, startPositionMs)
                }
            } catch (_: Throwable) {
                failCreation(playerId)
            }
        }
    }

    private fun failCreation(playerId: Int) {
        if (pendingPlayerIds.remove(playerId)) {
            sendEvent(playerId, "error", mapOf("message" to "Player creation failed"))
        }
    }

    private fun createPlayerWithUri(playerId: Int, uri: String, options: PlayerBuildOptions, startPositionMs: Long) {
        createPlayer(playerId, options) { player ->
            player.setMediaItem(MediaItem.fromUri(uri), startPositionMs)
        }
    }

    private fun createPlayerWithCrypto(playerId: Int, cdnUrl: String, keyHex: String, options: PlayerBuildOptions, startPositionMs: Long) {
        cryptoStream.clearHttpStatus(cdnUrl)
        createPlayer(playerId, options, cdnUrl) { player ->
            val dataSourceFactory = DataSource.Factory {
                CryptoDataSource(cdnUrl, keyHex, cryptoStream)
            }
            val mediaSource = ProgressiveMediaSource.Factory(dataSourceFactory)
                .createMediaSource(MediaItem.fromUri("crypto://$cdnUrl"))
            // 起点直接作为 media source 的初始位置：Media3 在时间线就绪后从
            // 这里开始装载，不会先按 0 拉一段再丢掉重开。
            player.setMediaSource(mediaSource, startPositionMs)
        }
    }

    private fun createPlayer(playerId: Int, options: PlayerBuildOptions, diagnosticUrl: String? = null, configure: (ExoPlayer) -> Unit) {
        if (!attachedToEngine || !pendingPlayerIds.remove(playerId)) return
        var player: ExoPlayer? = null
        try {
            player = playerFactory(flutterBinding.applicationContext, options)
            players[playerId] = PlayerInstance(playerId, player, diagnosticUrl)
            setupPlayerListener(playerId, player, diagnosticUrl)
            configure(player)
            player.prepare()
            sendEvent(playerId, "created", -1)
        } catch (_: Throwable) {
            players.remove(playerId)
            try {
                player?.release()
            } catch (releaseError: Throwable) {
                android.util.Log.w(
                    TAG,
                    "player cleanup failed: ${releaseError.javaClass.simpleName}"
                )
            }
            diagnosticUrl?.let(cryptoStream::clearHttpStatus)
            sendEvent(playerId, "error", mapOf("message" to "Player creation failed"))
        }
    }

    private fun setupPlayerListener(playerId: Int, player: ExoPlayer, diagnosticUrl: String?) {
        player.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                when (playbackState) {
                    Player.STATE_BUFFERING -> sendEvent(playerId, "buffering", true)

                    Player.STATE_READY -> {
                        sendEvent(playerId, "buffering", false)
                        // 时长此刻常常还没拿到（C.TIME_UNSET）；真拿到才发，Dart 侧才认。
                        if (player.duration != C.TIME_UNSET) {
                            sendEvent(playerId, "duration", player.duration)
                        }
                    }

                    Player.STATE_ENDED -> {
                        // The periodic updater stops with isPlaying. Publish
                        // the exact end position before saving stop-at-end history.
                        sendEvent(playerId, "position", player.currentPosition)
                        sendEvent(playerId, "completed", true)
                    }

                    Player.STATE_IDLE -> {}
                }
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                sendEvent(playerId, "playing", isPlaying)
                if (isPlaying) {
                    startPositionUpdates(playerId)
                }
            }

            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                // isPlaying becomes false during buffering without a pause.
                // Flutter needs the separate intent to resume after backgrounding.
                sendEvent(playerId, "playWhenReady", playWhenReady)
            }

            override fun onPlayerError(error: PlaybackException) {
                // "Source error" alone loses the difference between a network
                // timeout, an expired URL and a server response. Keep the
                // stable codes for Flutter's user-facing explanation.
                val httpError = generateSequence(error as Throwable) { it.cause }
                    .take(8)
                    .filterIsInstance<HttpDataSource.InvalidResponseCodeException>()
                    .firstOrNull()
                sendEvent(
                    playerId,
                    "error",
                    mapOf(
                        "message" to "Playback failed",
                        "errorCode" to error.errorCode,
                        "httpStatusCode" to (
                            httpError?.responseCode
                                ?: diagnosticUrl?.let(cryptoStream::lastHttpStatus)
                            )
                    )
                )
            }
        })
    }

    private fun startPositionUpdates(playerId: Int) {
        val instance = players[playerId] ?: return
        instance.positionUpdater?.let(handler::removeCallbacks)
        // 时长常常在 STATE_READY 之后才拿到（那一刻上报的是 C.TIME_UNSET），而 STATE_READY
        // 每个媒体项只来一次——所以这里补发「真的拿到了」的时长，否则系统媒体卡片右侧
        // 永远是 00:00。
        var reportedDurationMs = -1L
        val updater = object : Runnable {
            override fun run() {
                val current = players[playerId] ?: return
                val player = current.player
                if (player.isPlaying) {
                    sendEvent(playerId, "position", player.currentPosition)
                    val durationMs = player.duration
                    if (durationMs != C.TIME_UNSET &&
                        durationMs > 0 &&
                        durationMs != reportedDurationMs
                    ) {
                        reportedDurationMs = durationMs
                        sendEvent(playerId, "duration", durationMs)
                    }
                    handler.postDelayed(this, 200)
                } else {
                    current.positionUpdater = null
                }
            }
        }
        instance.positionUpdater = updater
        handler.post(updater)
    }

    private fun sendEvent(playerId: Int, type: String, value: Any) {
        handler.post {
            if (attachedToEngine) {
                eventSink?.success(mapOf("playerId" to playerId, "type" to type, "value" to value))
            }
        }
    }

    private fun disposePlayer(id: Int) {
        // Only a still-pending request may allocate. A queued create callback
        // must stay cancelled even if the platform thread stalls.
        pendingPlayerIds.remove(id)
        val instance = players.remove(id) ?: return
        instance.positionUpdater?.let(handler::removeCallbacks)
        instance.diagnosticUrl?.let(cryptoStream::clearHttpStatus)
        // A throwing release must not abort the remaining teardown steps.
        try {
            instance.player.release()
        } catch (error: Throwable) {
            android.util.Log.w(
                TAG,
                "release failed for player $id: ${error.javaClass.simpleName}"
            )
        }
    }

    internal class CryptoDataSource(
        private val cdnUrl: String,
        private val keyHex: String,
        private val stream: CryptoStream = JniCryptoStream
    ) : BaseDataSource(true) {

        private var streamHandle: Long = 0L
        private var uri: Uri? = null
        private var bytesRemaining: Long = C.LENGTH_UNSET.toLong()
        private var opened = false

        // Reused across read() calls so the hot path doesn't allocate a fresh
        // buffer for every chunk.
        private var readBuffer: ByteArray? = null

        override fun open(dataSpec: DataSpec): Long {
            uri = dataSpec.uri
            transferInitializing(dataSpec)
            // 起播诊断：一次 open 要先探长度再开流，每次 seek 还会重新 open。
            val openedAtMs = System.nanoTime() / 1_000_000
            try {
                streamHandle = stream.open(cdnUrl, keyHex)
                if (streamHandle == 0L) {
                    throw IOException("Failed to open crypto stream")
                }
                val totalSize = stream.size(streamHandle)
                if (totalSize > 0 && dataSpec.position > totalSize) {
                    throw DataSourceException(
                        PlaybackException.ERROR_CODE_IO_READ_POSITION_OUT_OF_RANGE
                    )
                }
                val available = if (totalSize >
                    0
                ) {
                    totalSize - dataSpec.position
                } else {
                    C.LENGTH_UNSET.toLong()
                }
                bytesRemaining = when {
                    dataSpec.length == C.LENGTH_UNSET.toLong() -> available
                    available == C.LENGTH_UNSET.toLong() -> dataSpec.length
                    else -> minOf(available, dataSpec.length)
                }
                if (dataSpec.position > 0 && bytesRemaining != 0L) {
                    if (stream.seek(streamHandle, dataSpec.position) != dataSpec.position) {
                        throw IOException("Crypto stream could not seek to the requested position")
                    }
                }
                opened = true
                transferStarted(dataSpec)
                if (playerDiagnosticsEnabled) {
                    // 只记数字：地址/密钥不能进日志，但「open 花了多久、从哪个偏移、
                    // 总长多少」足够把「转圈」归到开流还是解码/起播门槛。日记账是旁路：
                    // android.util.Log 在 JVM 单测里没有桩会抛，且这里抛出去还会被下面的
                    // catch 当成开流失败，所以单独兜住。
                    try {
                        Log.d(
                            PLAYER_LOG_TAG,
                            "crypto open ${System.nanoTime() / 1_000_000 - openedAtMs}ms " +
                                "at=${dataSpec.position} size=$totalSize remaining=$bytesRemaining"
                        )
                    } catch (_: Throwable) {
                        // 日志不可用不影响播放。
                    }
                }
                return bytesRemaining
            } catch (error: Throwable) {
                close()
                throw error
            }
        }

        override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
            if (length == 0) return 0
            if (bytesRemaining == 0L) return C.RESULT_END_OF_INPUT
            // JNI and the C stream return at most 64 KiB per read. A large
            // extractor request must not retain an equally large scratch array.
            // Note: .agents/notes/implemented/bug-fix/2026-09-17-persistent-data-and-web-cancellation.md
            val boundedLength = minOf(length, 64 * 1024)
            val toRead = if (bytesRemaining != C.LENGTH_UNSET.toLong()) {
                minOf(boundedLength.toLong(), bytesRemaining).toInt()
            } else {
                boundedLength
            }
            var tmp = readBuffer
            if (tmp == null || tmp.size < toRead) {
                tmp = ByteArray(toRead)
                readBuffer = tmp
            }
            val bytesRead = stream.read(streamHandle, tmp, toRead)
            if (bytesRead <= 0) {
                // A known resource/request length must be fulfilled. Reporting
                // an early network failure as EOF can make ExoPlayer mark the
                // episode completed and skip to the next one.
                if (bytesRemaining != C.LENGTH_UNSET.toLong()) {
                    throw EOFException("Crypto stream ended before the expected length")
                }
                return C.RESULT_END_OF_INPUT
            }
            System.arraycopy(tmp, 0, buffer, offset, bytesRead)
            if (bytesRemaining != C.LENGTH_UNSET.toLong()) {
                bytesRemaining -= bytesRead
            }
            bytesTransferred(bytesRead)
            return bytesRead
        }

        override fun getUri(): Uri? = uri

        override fun close() {
            val handle = streamHandle
            streamHandle = 0L
            uri = null
            try {
                if (handle != 0L) stream.close(handle)
            } finally {
                if (opened) {
                    opened = false
                    transferEnded()
                }
            }
        }
    }
}

internal enum class AudioRateEngine(val wireName: String) {
    /** 移植自官方 FFmpeg af_atempo 的 WSOLA，听感对齐番茄官方（issue #129）。 */
    WSOLA("wsola"),
    PLATFORM("platform"),
    BUILT_IN("builtIn");

    companion object {
        /** 缺省/未知取值退回内建 Sonic（与 Dart 侧默认一致，issue #170）。 */
        fun fromName(value: String?): AudioRateEngine = entries.firstOrNull { it.wireName.equals(value, ignoreCase = true) } ?: BUILT_IN
    }
}

/**
 * 建播放器时的固定参数。
 *
 * [audioOnly] 是听书专用播放器：只有这种播放器才能选 [AudioRateEngine.PLATFORM]。
 */
internal data class PlayerBuildOptions(
    val audioOnly: Boolean = false,
    val rateEngine: AudioRateEngine = AudioRateEngine.BUILT_IN
) {
    /** 真正生效的变速引擎。 */
    val effectiveRateEngine: AudioRateEngine
        get() = if (audioOnly) rateEngine else AudioRateEngine.BUILT_IN
}

/**
 * 设备原生输出采样率，等价于官方 TTPlayer 里的 `getNativeOutputSampleRate`。
 */
internal fun nativeOutputSampleRate(): Int = try {
    AudioTrack.getNativeOutputSampleRate(AudioManager.STREAM_MUSIC)
        .takeIf { it > 0 } ?: FALLBACK_SAMPLE_RATE
} catch (_: Throwable) {
    FALLBACK_SAMPLE_RATE
}

private const val FALLBACK_SAMPLE_RATE = 48_000

/**
 * 播放器工厂。变速引擎在 builder 期定型，事后无法改。
 */
internal fun buildPlayer(context: Context, options: PlayerBuildOptions): ExoPlayer {
    val platformRate = options.effectiveRateEngine == AudioRateEngine.PLATFORM
    if (options.audioOnly) {
        Log.i(
            PLAYER_LOG_TAG,
            "audio rate engine=${options.effectiveRateEngine.wireName} platform=$platformRate"
        )
    }
    val wsola = options.effectiveRateEngine == AudioRateEngine.WSOLA
    val factory = if (wsola) {
        object : DefaultRenderersFactory(context) {
            override fun buildAudioSink(context: Context, enableFloatOutput: Boolean, enableAudioTrackPlaybackParams: Boolean): AudioSink =
                DefaultAudioSink.Builder(context)
                    .setAudioProcessorChain(
                        WsolaProcessorChain(nativeOutputSampleRate())
                    )
                    .setEnableFloatOutput(enableFloatOutput)
                    .setEnableAudioTrackPlaybackParams(false)
                    .build()
        }
    } else {
        DefaultRenderersFactory(context)
    }

    val renderers = factory
        .setEnableDecoderFallback(true)
        .setEnableAudioTrackPlaybackParams(platformRate)
    val loadControl = DefaultLoadControl.Builder()
        .setBufferDurationsMs(50_000, 50_000, 800, 5_000)
        .build()
    return ExoPlayer.Builder(context, renderers)
        .setLoadControl(loadControl)
        .build()
}

/** Injectable JNI boundary for creation and DataSource range/error checks on the JVM. */
internal interface CryptoStream {
    fun ensureInitialized()
    fun open(url: String, keyHex: String): Long
    fun size(handle: Long): Long
    fun seek(handle: Long, position: Long): Long
    fun read(handle: Long, buffer: ByteArray, length: Int): Int
    fun close(handle: Long)
    fun lastHttpStatus(url: String): Int? = null
    fun clearHttpStatus(url: String) {}
}

private object JniCryptoStream : CryptoStream {
    override fun ensureInitialized() = CryptoNative.ensureInit()
    override fun open(url: String, keyHex: String) = CryptoNative.nativePlayerStreamOpen(url, keyHex)
    override fun size(handle: Long) = CryptoNative.nativePlayerStreamSize(handle)
    override fun seek(handle: Long, position: Long) = CryptoNative.nativePlayerStreamSeek(handle, position)
    override fun read(handle: Long, buffer: ByteArray, length: Int) = CryptoNative.nativePlayerStreamRead(handle, buffer, length)
    override fun close(handle: Long) = CryptoNative.nativePlayerStreamClose(handle)
    override fun lastHttpStatus(url: String) = com.example.shortplay.HttpBridge.lastHttpStatus(url)
    override fun clearHttpStatus(url: String) = com.example.shortplay.HttpBridge.clearHttpStatus(url)
}

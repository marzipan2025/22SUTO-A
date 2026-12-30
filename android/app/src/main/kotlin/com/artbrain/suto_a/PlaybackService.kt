package com.artbrain.suto_a

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * 화면이 꺼져 있거나 다른 앱을 쓰는 동안에도 재생이 계속되도록 유지하는 포그라운드 서비스.
 * 알림에 현재 읽고 있는 문장을 표시하고, 정지 버튼을 제공한다.
 */
class PlaybackService : Service() {

    companion object {
        const val ACTION_START = "com.artbrain.suto_a.START"
        const val ACTION_UPDATE = "com.artbrain.suto_a.UPDATE"
        const val ACTION_STOP = "com.artbrain.suto_a.STOP"
        const val ACTION_SLEEP = "com.artbrain.suto_a.SLEEP"
        const val EXTRA_TEXT = "text"
        const val EXTRA_PROGRESS = "progress"

        private const val CHANNEL_ID = "suto_a_playback"
        private const val NOTIFICATION_ID = 2201

        /** 알림의 정지 버튼이 눌렸을 때 Flutter 쪽에 알리기 위한 콜백 */
        var onStopRequested: (() -> Unit)? = null
    }

    private var wakeLock: PowerManager.WakeLock? = null

    /** 지금 알림에 적힌 것. SLEEP 은 글을 싣지 않고 오므로 이것을 다시 쓴다. */
    private var lastText = "읽는 중"
    private var lastProgress = ""

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // 앱이 죽은 뒤 시스템이 서비스만 되살린 것이다. 읽어 줄 엔진이 없으므로
        // 그대로 두면 빈 알림이 뜬 채 절전 잠금만 쥐고 있는다.
        if (intent == null) {
            stopSelfSafely()
            return START_NOT_STICKY
        }
        when (intent.action) {
            ACTION_STOP -> {
                onStopRequested?.invoke()
                stopSelfSafely()
                return START_NOT_STICKY
            }
            // 세워 두었고 더 만들 문장도 없다. 알림은 두고(다시 누를 수 있게)
            // CPU 를 놓아 준다. startForegroundService 로 왔으므로 알림은 다시 건다.
            ACTION_SLEEP -> {
                startForegroundCompat(buildNotification(lastText, lastProgress))
                releaseWakeLock()
            }
            else -> {
                lastText = intent.getStringExtra(EXTRA_TEXT) ?: "읽는 중"
                lastProgress = intent.getStringExtra(EXTRA_PROGRESS) ?: ""
                startForegroundCompat(buildNotification(lastText, lastProgress))
                // 문장이 바뀔 때 오는 UPDATE 는 알림 글만 고친다. 잠금을 쥐고
                // 놓는 것은 START 와 SLEEP 의 몫이다 — 세워 둔 채 자리를 옮길
                // 때도 UPDATE 가 오는데, 그때 잠금을 다시 쥐면 놓을 사람이 없다.
                //
                // 다만 이미 쥐고 있던 것이면 시한을 다시 늘린다. 세 시간 넘게
                // 이어 들으면 시한이 다해, 화면이 꺼진 채로 합성이 멎었다.
                if (intent.action != ACTION_UPDATE || wakeLock != null) acquireWakeLock()
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        releaseWakeLock()
        super.onDestroy()
    }

    // ------------------------------------------------------------------ 알림
    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "읽어주기",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "22SUTO-A가 글을 읽는 동안 표시됩니다."
            setShowBadge(false)
        }
        getSystemService(NotificationManager::class.java)
            ?.createNotificationChannel(channel)
    }

    private fun buildNotification(text: String, progress: String): Notification {
        val openIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val stopIntent = PendingIntent.getService(
            this,
            1,
            Intent(this, PlaybackService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        return builder
            .setContentTitle(if (progress.isEmpty()) "22SUTO-A" else "22SUTO-A · $progress")
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setSmallIcon(android.R.drawable.ic_lock_silent_mode_off)
            .setContentIntent(openIntent)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(
                Notification.Action.Builder(null, "정지", stopIntent).build()
            )
            .build()
    }

    private fun startForegroundCompat(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun stopSelfSafely() {
        releaseWakeLock()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }

    // -------------------------------------------------------------- WakeLock
    private fun acquireWakeLock() {
        val lock = wakeLock ?: (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "22SUTO-A::playback")
            .apply { setReferenceCounted(false) } // 여러 번 쥐어도 한 번에 놓인다
            .also { wakeLock = it }
        lock.acquire(3 * 60 * 60 * 1000L) // 소식이 끊긴 지 3시간이면 저절로 놓는 안전장치
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {
        }
        wakeLock = null
    }
}

package app.gentech.gentech_downloads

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

/**
 * L42: foreground service на время активной генерации ответа.
 *
 * Живой баг Tedd: выход на главную посреди генерации замораживал
 * процесс и рвал стрим, приложение показывало прерванный ответ с
 * «Продолжить». Служба держит процесс живым, пока идёт генерация:
 * уведомление «GenTech генерирует ответ», тап открывает приложение.
 * Тип dataSync (передача данных по сети по запросу пользователя),
 * декларация и разрешения — в AndroidManifest через
 * tools/android_patch.py, потому что android/ генерируется в CI.
 * Одна служба и одно уведомление на все параллельные генерации по
 * чатам: счётчик в тексте, спама уведомлениями нет. Служба живёт
 * только пока есть генерации и останавливается сразу после.
 */
class GenerationForegroundService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(
        intent: Intent?,
        flags: Int,
        startId: Int,
    ): Int {
        val count = intent?.getIntExtra(EXTRA_COUNT, 1) ?: 1
        if (count <= 0) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        val notification = buildNotification(count)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (_: Exception) {
            // Не удалось подняться в foreground (ограничения системы):
            // генерация в активном приложении продолжается как раньше,
            // в фоне честно сработает прерванный ответ с «Продолжить».
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int) {
        // Android 15: лимит dataSync исчерпан — система требует
        // остановиться. Генерация при этом не отменяется кодом:
        // дальше работает прежняя страховка прерванного ответа.
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    // L55: Android 15 вызывает именно эту сигнатуру с типом службы
    // для dataSync-лимита; без неё система может убить процесс.
    // Частичный ответ уже периодически сохраняется Dart-стороной,
    // авто-повтора запроса с неизвестным результатом нет — только
    // честное «Продолжить» новым платным запросом по нажатию.
    override fun onTimeout(startId: Int, fgsType: Int) {
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf(startId)
    }

    private fun buildNotification(count: Int): Notification {
        val manager =
            getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Генерация ответа",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description =
                    "Показывается, пока GenTech создаёт ответ. " +
                        "Прогресс сохраняется"
                setShowBadge(false)
            }
            manager.createNotificationChannel(channel)
        }
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val pending = launch?.let {
            it.flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or
                Intent.FLAG_ACTIVITY_CLEAR_TOP
            PendingIntent.getActivity(
                this,
                0,
                it,
                PendingIntent.FLAG_UPDATE_CURRENT or
                    PendingIntent.FLAG_IMMUTABLE,
            )
        }
        // L55: честный текст без обещания, которое Android не
        // гарантирует.
        val text = if (count > 1) {
            "Идёт генераций: $count. GenTech продолжает создавать " +
                "ответы. Прогресс сохраняется."
        } else {
            "GenTech продолжает создавать ответ. Прогресс сохраняется."
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setContentTitle("GenTech генерирует ответ")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(pending)
            .build()
    }

    companion object {
        const val EXTRA_COUNT = "count"
        private const val CHANNEL_ID = "gentech_generation"
        private const val NOTIFICATION_ID = 42042

        fun start(context: Context, count: Int) {
            val intent = Intent(context, GenerationForegroundService::class.java)
                .putExtra(EXTRA_COUNT, count)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            context.stopService(
                Intent(context, GenerationForegroundService::class.java),
            )
        }
    }
}

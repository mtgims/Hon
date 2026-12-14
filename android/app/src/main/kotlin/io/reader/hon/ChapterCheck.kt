package io.reader.hon

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build

/**
 * Checks for new chapters every few hours, with Hon open or not, and posts a notice of what the
 * check found when Hon isn't on screen. Dart decides when (ScheduledChecks in
 * lib/core/background.dart) and checks; this asks Android for the time and shows the notice.
 */
class ChapterCheck : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        HonEngine.check(this) { notice ->
            if (notice != null && !MainActivity.inFront) show(applicationContext, notice)
            jobFinished(params, false)
        }
        return true
    }

    // Android's time is up: Dart stops the check and answers with what it found by then.
    override fun onStopJob(params: JobParameters): Boolean {
        HonEngine.stopCheck()
        return false
    }

    companion object {
        private const val JOB = 1
        private const val ID = 2
        private const val CHANNEL = "chapters"

        /** Every [hours] hours, or none for 0. */
        fun schedule(context: Context, hours: Int) {
            val jobs = context.getSystemService(JobScheduler::class.java)
            if (hours <= 0) return jobs.cancel(JOB)
            val every = hours * 60 * 60 * 1000L
            // Scheduling again would start the wait over at each start of Hon.
            if (jobs.getPendingJob(JOB)?.intervalMillis == every) return
            jobs.schedule(
                JobInfo.Builder(JOB, ComponentName(context, ChapterCheck::class.java))
                    .setPeriodic(every)
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                    .setRequiresBatteryNotLow(true)
                    .setPersisted(true)
                    .build()
            )
        }

        private fun show(context: Context, notice: Map<*, *>) {
            val manager = context.getSystemService(NotificationManager::class.java)
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                manager.createNotificationChannel(
                    NotificationChannel(CHANNEL, notice["channel"] as? String ?: "", NotificationManager.IMPORTANCE_DEFAULT)
                )
                Notification.Builder(context, CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            val lines = (notice["lines"] as? List<*>)?.map { "$it" } ?: emptyList()
            val open = PendingIntent.getActivity(
                context, ID,
                Intent(context, MainActivity::class.java).putExtra("open", "updates").addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            manager.notify(
                ID,
                builder
                    .setSmallIcon(R.drawable.ic_launcher_monochrome)
                    .setContentTitle(notice["title"] as? String ?: "")
                    .setContentText(lines.joinToString(", "))
                    .setStyle(Notification.InboxStyle().also { s -> lines.forEach { s.addLine(it) } })
                    .setContentIntent(open)
                    .setAutoCancel(true)
                    .build(),
            )
        }
    }
}

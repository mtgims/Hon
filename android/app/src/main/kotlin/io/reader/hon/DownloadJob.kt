package io.reader.hon

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import androidx.annotation.RequiresApi

/**
 * KeepRunning's way from Android 14 on: a job the user started. Unlike a data sync service it has
 * no hours a day, Android keeps the CPU awake for it, and one that Android stops (no network, too
 * hot) or that ended with Hon's process starts again by itself.
 */
@RequiresApi(34)
class DownloadJob : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        setNotification(params, KeepRunning.ID, KeepRunning.notice(this), JOB_END_NOTIFICATION_POLICY_REMOVE)
        current = this to params
        // Hon's process ended and Android brought the job back: Dart goes on with the queue, and
        // says so before it's ready when anything is left.
        HonEngine.whenReady(this) { if (KeepRunning.text == null) end() else HonEngine.downloads(running = true) }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        current = null
        // Before Android cuts the network: a request under way would fail its chapter.
        HonEngine.downloads(running = false)
        asked = KeepRunning.text != null && params.stopReason != JobParameters.STOP_REASON_USER
        return asked
    }

    companion object {
        private const val JOB = 2

        // Touched only on the main thread, as KeepRunning's.
        private var current: Pair<DownloadJob, JobParameters>? = null
        private var asked = false

        fun show(context: Context) {
            val jobs = context.getSystemService(JobScheduler::class.java)
            val now = current
            when {
                KeepRunning.text == null -> {
                    end()
                    jobs.cancel(JOB)
                    asked = false
                }
                now != null -> now.first.setNotification(now.second, KeepRunning.ID, KeepRunning.notice(context), JOB_END_NOTIFICATION_POLICY_REMOVE)
                // Refused while Hon is in the background: Dart asks again once it's in front.
                !asked || jobs.getPendingJob(JOB) == null -> asked = jobs.schedule(
                    JobInfo.Builder(JOB, ComponentName(context, DownloadJob::class.java))
                        .setUserInitiated(true)
                        .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                        .build()
                ) == JobScheduler.RESULT_SUCCESS
            }
        }

        private fun end() {
            val (job, params) = current ?: return
            current = null
            job.jobFinished(params, false)
        }
    }
}

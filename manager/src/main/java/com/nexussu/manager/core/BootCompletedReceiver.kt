package com.nexussu.manager.core

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Other half of the daemon's boot-loop protection (see
 * nexussu_daemon.c's check_boot_loop_protection()). The daemon bumps a
 * persistent "consecutive failed boots" counter every time it starts,
 * before running any module code, and auto-enables safe mode once that
 * counter gets too high.
 *
 * For that counter to only count FAILURES, something has to reset it back
 * to 0 on a boot that actually succeeds. This receiver is that something:
 * once BOOT_COMPLETED fires, Android has already finished booting, but a
 * module-induced soft-lockup a few seconds later (the thing this is meant
 * to protect against) could still appear right after. So this waits a
 * short settle period before clearing the counter, rather than clearing it
 * immediately on receipt.
 *
 * Runs with goAsync() + a plain background thread rather than a coroutine
 * or WorkManager, to keep this in line with the rest of the app's direct,
 * blocking RootShell.execute() style and avoid adding a scheduling
 * dependency for one delayed shell command.
 */
class BootCompletedReceiver : BroadcastReceiver() {
    companion object {
        // Long enough that a module crash-looping the system would have
        // already shown itself, short enough the user isn't left wondering
        // why "Safe Mode" still shows as pending for a long time after an
        // ordinary successful boot.
        private const val SETTLE_DELAY_MS = 45_000L
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return

        val pendingResult = goAsync()
        Thread {
            try {
                Thread.sleep(SETTLE_DELAY_MS)
                if (RootShell.isRootAvailable()) {
                    RootShell.clearBootLoopCounter()
                }
            } catch (_: InterruptedException) {
                // Process is being torn down; nothing more we can do.
            } finally {
                pendingResult.finish()
            }
        }.start()
    }
}

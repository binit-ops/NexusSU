package com.nexussu.manager.data

import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

/**
 * Writes an entry to the root-usage audit trail (see AuditLogEntity in
 * AppDatabase.kt). Deliberately a plain fire-and-forget call rather than a
 * suspend function: call sites span a ComponentActivity with no
 * CoroutineScope of its own (SuRequestActivity, which currently does its
 * grant/deny work on a plain Thread), several Composables that already run
 * on their own `scope.launch(Dispatchers.IO)`, and the Superuser screen's
 * bulk payment/govt quick-hide action -- making every one of those either
 * plumb through a suspend call or share a single source of truth for
 * "how do I log this" was more invasive than this is worth. A write that's
 * lost because the process dies in the same instant is an acceptable
 * trade-off for a local history view, not something the rest of the app
 * depends on functioning correctly.
 */
object AuditLogger {
    private val scope = CoroutineScope(Dispatchers.IO)

    fun record(context: Context, uid: Int, packageName: String, appName: String, action: String) {
        val dao = AppDatabase.getDatabase(context.applicationContext).auditLogDao()
        scope.launch {
            try {
                dao.insert(
                    AuditLogEntity(
                        timestamp = System.currentTimeMillis(),
                        uid = uid,
                        packageName = packageName,
                        appName = appName,
                        action = action
                    )
                )
            } catch (e: Exception) {
                // Best-effort; a lost audit entry must never break the
                // grant/deny/revoke/hide action that triggered it.
            }
        }
    }
}

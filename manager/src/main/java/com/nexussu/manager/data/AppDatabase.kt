package com.nexussu.manager.data

import android.content.Context
import androidx.room.*
import kotlinx.coroutines.flow.Flow

@Entity(tableName = "granted_apps")
data class GrantedAppEntity(
    @PrimaryKey val uid: Int,
    val packageName: String,
    val appName: String,
    val isRootGranted: Boolean,
    val isExcluded: Boolean
)

@Dao
interface AppDao {
    @Query("SELECT * FROM granted_apps")
    fun getAllGrantedApps(): Flow<List<GrantedAppEntity>>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insertOrUpdateApp(app: GrantedAppEntity)

    @Query("DELETE FROM granted_apps WHERE uid = :uid")
    suspend fun removeApp(uid: Int)
}

// Root-usage audit trail: a persistent, structured record of every
// grant/deny/revoke/hide decision the user or the su request dialog makes,
// as opposed to LogScreen's raw tail of /data/adb/nexussu/logs.txt (which
// only ever recorded successful su invocations as unstructured text with
// no app name). See AuditLogger for how entries get written.
@Entity(tableName = "audit_log")
data class AuditLogEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val timestamp: Long,
    val uid: Int,
    val packageName: String,
    val appName: String,
    // One of: GRANTED, DENIED, REVOKED, HIDDEN_FROM_APP, UNHIDDEN. Stored
    // as a plain string rather than a Room enum converter to keep this
    // readable directly from adb/sqlite3 without extra tooling, and so a
    // future action type doesn't need a schema migration to add.
    val action: String
)

@Dao
interface AuditLogDao {
    @Query("SELECT * FROM audit_log ORDER BY timestamp DESC LIMIT :limit")
    fun getRecent(limit: Int = 200): Flow<List<AuditLogEntity>>

    @Insert
    suspend fun insert(entry: AuditLogEntity)

    @Query("DELETE FROM audit_log")
    suspend fun clear()
}

@Database(entities = [GrantedAppEntity::class, AuditLogEntity::class], version = 2, exportSchema = false)
abstract class AppDatabase : RoomDatabase() {
    abstract fun appDao(): AppDao
    abstract fun auditLogDao(): AuditLogDao

    companion object {
        @Volatile
        private var INSTANCE: AppDatabase? = null

        fun getDatabase(context: Context): AppDatabase {
            return INSTANCE ?: synchronized(this) {
                val instance = Room.databaseBuilder(
                    context.applicationContext,
                    AppDatabase::class.java,
                    "nexussu_database"
                )
                // Pre-existing policy; the audit log is the kind of
                // regenerable local history that's fine to lose on a
                // schema bump rather than carry hand-written Migrations
                // for (it was already in place for GrantedAppEntity before
                // this version bump added AuditLogEntity).
                .fallbackToDestructiveMigration()
                .build()
                INSTANCE = instance
                instance
            }
        }
    }
}

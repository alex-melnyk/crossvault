package io.alexmelnyk.crossvault_android

/** Per-call options that do not select the store. */
internal data class CallOptions(
    val resetOnError: Boolean = false,
    val migrateFromEncryptedSharedPreferences: Boolean = true,
)

/**
 * One store (one `sharedPreferencesName` and backend).
 *
 * Not thread-safe: every call must run on the store's single executor
 * thread (see [StoreRegistry]).
 */
internal interface Store {
    fun exists(key: String, options: CallOptions): Boolean
    fun get(key: String, options: CallOptions): String?
    fun set(key: String, value: String, options: CallOptions)
    fun delete(key: String, options: CallOptions)
    fun readAll(prefix: String?, options: CallOptions): Map<String, String>
    fun deleteAll(prefix: String?, options: CallOptions)
}

/**
 * The 1.x EncryptedSharedPreferences file of a store, as seen by the
 * migration. Implemented in the `legacy` package, the only code that uses
 * androidx.security:security-crypto.
 */
internal interface LegacySource {
    /** Whether the legacy file holds any user entry. Must not decrypt. */
    fun hasEntries(): Boolean

    /** Whether the legacy file exists at all (also with no entries). */
    fun fileExists(): Boolean

    /** Decrypts every entry. Throws [CrossvaultError] on failure. */
    fun readAll(): Map<String, String>

    /** Deletes the legacy file. Throws [CrossvaultError] on failure. */
    fun deleteFile()
}

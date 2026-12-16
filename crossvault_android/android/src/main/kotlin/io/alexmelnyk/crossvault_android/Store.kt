package io.alexmelnyk.crossvault_android

/** Per-call options that do not select the store. */
internal data class CallOptions(
    val resetOnError: Boolean = false,
    val migrateFromEncryptedSharedPreferences: Boolean = true,
    /** Protection of the value `set` writes; `null` writes a plain value. */
    val requirement: AuthLevel? = null,
    val prompt: PromptTexts = PromptTexts(),
)

/** `CrossvaultAuthentication` values other than `none`. */
internal enum class AuthLevel(val wireName: String, val envelopeVersion: Byte) {
    BIOMETRIC_OR_DEVICE_CREDENTIAL("biometricOrDeviceCredential", 0x02),
    BIOMETRIC_ONLY("biometricOnly", 0x03),
    ;

    companion object {
        /** `null` for `none`; throws invalidArgument for an unknown name. */
        fun fromWire(name: String?): AuthLevel? {
            if (name == null || name == NONE) return null
            return values().firstOrNull { it.wireName == name }
                ?: throw CrossvaultError.invalidArgument("Unknown requireAuthentication \"$name\".")
        }

        fun ofEnvelope(version: Byte): AuthLevel? = values().firstOrNull { it.envelopeVersion == version }

        const val NONE = "none"
    }
}

/** Texts of the BiometricPrompt (`AuthenticationPrompt`). */
internal data class PromptTexts(
    val title: String = "Authentication required",
    val subtitle: String? = null,
    val reason: String = "Unlock your saved data.",
    val cancel: String = "Cancel",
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

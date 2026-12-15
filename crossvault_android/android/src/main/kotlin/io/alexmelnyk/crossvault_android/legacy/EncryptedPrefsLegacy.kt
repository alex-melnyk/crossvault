package io.alexmelnyk.crossvault_android.legacy

import android.content.Context
import android.content.SharedPreferences
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import io.alexmelnyk.crossvault_android.CallOptions
import io.alexmelnyk.crossvault_android.CrossvaultError
import io.alexmelnyk.crossvault_android.ErrorCode
import io.alexmelnyk.crossvault_android.ErrorMapper
import io.alexmelnyk.crossvault_android.LegacySource
import io.alexmelnyk.crossvault_android.Store
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStoreException
import java.security.ProviderException

/**
 * The 1.x format: an EncryptedSharedPreferences file named after the store,
 * with the shared master key `_androidx_security_master_key_`.
 *
 * This file is the only user of androidx.security:security-crypto
 * (deprecated). It serves the migration into the Keystore backend and the
 * opt-in `encryptedSharedPreferences` backend. Removing that backend later
 * means deleting this package, the dependency and its two call sites in
 * [io.alexmelnyk.crossvault_android.StoreRegistry].
 *
 * Every method runs on the store's executor thread only.
 */
internal class EncryptedPrefsLegacy(
    private val context: Context,
    private val name: String,
) : LegacySource, Store {

    private var encrypted: SharedPreferences? = null

    private val file: File
        get() = File(File(context.dataDir, "shared_prefs"), "$name.xml")

    /** The raw (still encrypted) entries, read without the master key. */
    private fun raw(): SharedPreferences = context.getSharedPreferences(name, Context.MODE_PRIVATE)

    private fun open(): SharedPreferences {
        encrypted?.let { return it }
        val prefs = try {
            val masterKey = MasterKey.Builder(context)
                .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
                .build()
            EncryptedSharedPreferences.create(
                context,
                name,
                masterKey,
                EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
                EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
            )
        } catch (e: Exception) {
            throw mapOpenError(e)
        }
        encrypted = prefs
        return prefs
    }

    private fun mapOpenError(e: Exception): CrossvaultError {
        val mapped = ErrorMapper.map(e, "Opening the EncryptedSharedPreferences file \"$name\"")
        if (mapped.code != ErrorCode.KEYSTORE_UNAVAILABLE && mapped.code != ErrorCode.UNKNOWN) {
            return mapped
        }
        val keystore = generateSequence<Throwable>(e) { it.cause }.any {
            it is KeyStoreException || it is ProviderException ||
                it.javaClass.name == "android.security.KeyStoreException"
        }
        if (keystore) return mapped
        // The keyset in the file cannot be decrypted with the master key:
        // the file was restored from a backup or the master key is gone.
        if (e is GeneralSecurityException || e is IOException) {
            return CrossvaultError(
                ErrorCode.KEY_INVALIDATED,
                "The 1.x EncryptedSharedPreferences file \"$name\" cannot be decrypted " +
                    "(its master key is gone, for example after a restore from backup).",
                nativeType = e.javaClass.name,
                cause = e,
            )
        }
        return mapped
    }

    private fun <T> read(operation: String, block: () -> T): T = try {
        block()
    } catch (e: CrossvaultError) {
        throw e
    } catch (e: SecurityException) {
        // EncryptedSharedPreferences wraps decryption failures in a
        // SecurityException ("Could not decrypt value").
        throw CrossvaultError(
            ErrorCode.DATA_CORRUPTED,
            "$operation: a value in the EncryptedSharedPreferences file \"$name\" cannot be decrypted.",
            nativeType = (e.cause ?: e).javaClass.name,
            cause = e,
        )
    } catch (e: Exception) {
        throw ErrorMapper.map(e, operation)
    }

    private fun commit(editor: SharedPreferences.Editor) {
        if (!editor.commit()) {
            throw CrossvaultError(
                ErrorCode.UNKNOWN,
                "Writing the EncryptedSharedPreferences file \"$name\" failed (commit() returned false).",
            )
        }
    }

    // LegacySource

    override fun fileExists(): Boolean = file.exists()

    override fun hasEntries(): Boolean = raw().all.keys.any { it !in KEYSET_ENTRIES }

    override fun readAll(): Map<String, String> = read("Reading the 1.x store") {
        open().all.mapNotNull { (k, v) -> (v as? String)?.let { k to it } }.toMap()
    }

    override fun deleteFile() {
        encrypted = null
        // Clear first: the framework keeps a cached instance per file name
        // that would otherwise still return the old entries.
        raw().edit().clear().commit()
        if (file.exists() && !context.deleteSharedPreferences(name) && file.exists()) {
            throw CrossvaultError(ErrorCode.UNKNOWN, "Deleting the 1.x file \"$name\" failed.")
        }
    }

    // Store: the opt-in encryptedSharedPreferences backend.

    override fun exists(key: String, options: CallOptions): Boolean =
        guard(options) { read("existsKey") { open().contains(key) } }

    override fun get(key: String, options: CallOptions): String? =
        guard(options) { read("getValue") { open().getString(key, null) } }

    override fun set(key: String, value: String, options: CallOptions) =
        guard(options) { read("setValue") { commit(open().edit().putString(key, value)) } }

    override fun delete(key: String, options: CallOptions) =
        guard(options) { read("deleteValue") { commit(open().edit().remove(key)) } }

    override fun readAll(prefix: String?, options: CallOptions): Map<String, String> =
        guard(options) {
            read("readAll") {
                open().all
                    .filterKeys { prefix == null || it.startsWith(prefix) }
                    .mapNotNull { (k, v) -> (v as? String)?.let { k to it } }
                    .toMap()
            }
        }

    override fun deleteAll(prefix: String?, options: CallOptions) =
        guard(options) {
            if (prefix == null) {
                // Works also when the file can no longer be decrypted.
                if (fileExists()) deleteFile()
            } else {
                read("deleteAll") {
                    val prefs = open()
                    val keys = prefs.all.keys.filter { it.startsWith(prefix) }
                    if (keys.isNotEmpty()) {
                        val editor = prefs.edit()
                        keys.forEach { editor.remove(it) }
                        commit(editor)
                    }
                }
            }
        }

    private inline fun <T> guard(options: CallOptions, block: () -> T): T {
        try {
            return block()
        } catch (e: CrossvaultError) {
            if (!e.isUnrecoverable || !options.resetOnError) throw e
            try {
                deleteFile()
            } catch (_: Exception) {
                throw e
            }
            throw e.withStoreReset()
        }
    }

    companion object {
        private val KEYSET_ENTRIES = setOf(
            "__androidx_security_crypto_encrypted_prefs_key_keyset__",
            "__androidx_security_crypto_encrypted_prefs_value_keyset__",
        )
    }
}

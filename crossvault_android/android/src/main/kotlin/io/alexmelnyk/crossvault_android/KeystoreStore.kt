package io.alexmelnyk.crossvault_android

import android.content.SharedPreferences
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import kotlin.io.encoding.Base64
import kotlin.io.encoding.ExperimentalEncodingApi

/**
 * The `keystore` backend: values encrypted with AES-256-GCM under a key in
 * AndroidKeyStore, stored as Base64 in a plain SharedPreferences file.
 * The layout is a stable contract, see STORAGE_LAYOUT.md:
 *
 * entry value = Base64(0x01 ‖ IV (12 bytes) ‖ ciphertext ‖ tag (16 bytes)),
 * AAD = the key as UTF-8.
 *
 * Every method runs on the store's executor thread only.
 */
@OptIn(ExperimentalEncodingApi::class)
internal class KeystoreStore(
    private val name: String,
    private val prefs: SharedPreferences,
    private val cipher: ValueCipher,
    private val legacy: LegacySource,
    private val freeBytes: () -> Long,
) : Store {

    override fun exists(key: String, options: CallOptions): Boolean =
        guard("existsKey", options) {
            migrateIfNeeded(options)
            prefs.contains(key)
        }

    override fun get(key: String, options: CallOptions): String? =
        guard("getValue", options) {
            migrateIfNeeded(options)
            val stored = storedString(key) ?: return@guard null
            open(key, stored)
        }

    override fun set(key: String, value: String, options: CallOptions) =
        guard("setValue", options) {
            migrateIfNeeded(options)
            ensureKeyForWrite()
            val sealed = seal(key, value)
            commit(prefs.edit().putString(key, sealed), sealed.length.toLong())
        }

    override fun delete(key: String, options: CallOptions) =
        guard("deleteValue", options) {
            migrateIfNeeded(options)
            if (prefs.contains(key)) commit(prefs.edit().remove(key), 0)
        }

    override fun readAll(prefix: String?, options: CallOptions): Map<String, String> =
        guard("readAll", options) {
            migrateIfNeeded(options)
            val entries = prefs.all.filterKeys { prefix == null || it.startsWith(prefix) }
            if (entries.isEmpty()) return@guard emptyMap()
            if (!cipher.keyExists()) {
                throw CrossvaultError(
                    ErrorCode.KEY_INVALIDATED,
                    missingKeyMessage(),
                    unreadableKeys = entries.keys.sorted(),
                )
            }
            val result = HashMap<String, String>()
            val failures = LinkedHashMap<String, CrossvaultError>()
            for ((key, raw) in entries) {
                try {
                    val stored = raw as? String
                        ?: throw CrossvaultError.dataCorrupted("The entry is not a string.")
                    result[key] = open(key, stored)
                } catch (e: Exception) {
                    val error = ErrorMapper.map(e, "readAll")
                    // A transient Keystore failure says nothing about the
                    // data; report it as such instead of listing every key.
                    if (error.code == ErrorCode.KEYSTORE_UNAVAILABLE) throw error
                    failures[key] = error
                }
            }
            if (failures.isNotEmpty()) {
                val first = failures.values.firstOrNull { it.code == ErrorCode.KEY_INVALIDATED }
                    ?: failures.values.first()
                throw CrossvaultError(
                    first.code,
                    "readAll: ${failures.size} of ${entries.size} values in store \"$name\" cannot be read.",
                    nativeType = first.nativeType,
                    unreadableKeys = failures.keys.sorted(),
                    cause = first,
                )
            }
            result
        }

    override fun deleteAll(prefix: String?, options: CallOptions) =
        guard("deleteAll", options) {
            if (prefix == null) {
                // The whole store: also the 1.x file and the key, so a store
                // whose key is gone becomes usable again.
                if (options.migrateFromEncryptedSharedPreferences && legacy.fileExists()) {
                    legacy.deleteFile()
                }
                commit(prefs.edit().clear(), 0)
                cipher.deleteKey()
            } else {
                migrateIfNeeded(options)
                val keys = prefs.all.keys.filter { it.startsWith(prefix) }
                if (keys.isNotEmpty()) {
                    val editor = prefs.edit()
                    keys.forEach { editor.remove(it) }
                    commit(editor, 0)
                }
            }
        }

    // Migration from the 1.x EncryptedSharedPreferences file.

    /**
     * Copies every entry of the 1.x file into this store, reads each back,
     * and only then deletes the 1.x file. An entry already present in this
     * store wins. On any failure the 1.x file is kept and the call throws;
     * the next call retries.
     */
    private fun migrateIfNeeded(options: CallOptions) {
        if (!options.migrateFromEncryptedSharedPreferences) return
        if (!legacy.fileExists()) return
        if (!legacy.hasEntries()) {
            legacy.deleteFile()
            return
        }
        val old = legacy.readAll()
        val toWrite = old.filterKeys { !prefs.contains(it) }
        if (toWrite.isNotEmpty()) {
            ensureKeyForWrite()
            val editor = prefs.edit()
            var size = 0L
            for ((key, value) in toWrite) {
                val sealed = seal(key, value)
                size += sealed.length
                editor.putString(key, sealed)
            }
            commit(editor, size)
            try {
                for ((key, value) in toWrite) {
                    val back = storedString(key)?.let { open(key, it) }
                    if (back != value) {
                        throw CrossvaultError.dataCorrupted(
                            "Migration: a value read back from the new store differs from the 1.x value.",
                        )
                    }
                }
            } catch (e: Exception) {
                // Leave no half-migrated entry behind: they would win over
                // the 1.x values on the next attempt.
                val undo = prefs.edit()
                toWrite.keys.forEach { undo.remove(it) }
                undo.commit()
                throw e
            }
        }
        legacy.deleteFile()
    }

    // Encryption.

    private fun ensureKeyForWrite() {
        if (cipher.keyExists()) return
        if (prefs.all.isNotEmpty()) {
            throw CrossvaultError(ErrorCode.KEY_INVALIDATED, missingKeyMessage())
        }
        cipher.createKey()
    }

    private fun missingKeyMessage() =
        "Store \"$name\" has data but its Keystore key is missing " +
            "(restored from a backup, or the key was deleted). Call deleteAll() to start over."

    private fun storedString(key: String): String? = try {
        prefs.getString(key, null)
    } catch (e: ClassCastException) {
        throw CrossvaultError.dataCorrupted("The entry is not a string.", e)
    }

    private fun seal(key: String, value: String): String {
        val sealed = cipher.encrypt(value.toByteArray(Charsets.UTF_8), key.toByteArray(Charsets.UTF_8))
        require(sealed.iv.size == IV_BYTES) { "Unexpected IV length ${sealed.iv.size}" }
        val envelope = ByteArray(1 + IV_BYTES + sealed.ciphertext.size)
        envelope[0] = FORMAT_VERSION
        System.arraycopy(sealed.iv, 0, envelope, 1, IV_BYTES)
        System.arraycopy(sealed.ciphertext, 0, envelope, 1 + IV_BYTES, sealed.ciphertext.size)
        return Base64.Default.encode(envelope)
    }

    private fun open(key: String, stored: String): String {
        val envelope = try {
            Base64.Default.decode(stored)
        } catch (e: IllegalArgumentException) {
            throw CrossvaultError.dataCorrupted("The stored value is not valid Base64.", e)
        }
        if (envelope.size < 1 + IV_BYTES + TAG_BYTES) {
            throw CrossvaultError.dataCorrupted("The stored value is too short.")
        }
        if (envelope[0] != FORMAT_VERSION) {
            throw CrossvaultError.dataCorrupted("Unknown format version ${envelope[0]}.")
        }
        if (!cipher.keyExists()) {
            throw CrossvaultError(ErrorCode.KEY_INVALIDATED, missingKeyMessage())
        }
        val iv = envelope.copyOfRange(1, 1 + IV_BYTES)
        val ciphertext = envelope.copyOfRange(1 + IV_BYTES, envelope.size)
        val plaintext = cipher.decrypt(iv, ciphertext, key.toByteArray(Charsets.UTF_8))
        return Charsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(plaintext))
            .toString()
    }

    // Writes and errors.

    private fun commit(editor: SharedPreferences.Editor, bytes: Long) {
        if (editor.commit()) return
        val full = try {
            freeBytes() < bytes * 2 + LOW_SPACE_BYTES
        } catch (_: Exception) {
            false
        }
        throw CrossvaultError(
            if (full) ErrorCode.STORAGE_FULL else ErrorCode.UNKNOWN,
            "Writing store \"$name\" failed (SharedPreferences.commit() returned false)" +
                if (full) ": the disk is full." else ".",
        )
    }

    private inline fun <T> guard(operation: String, options: CallOptions, block: () -> T): T {
        try {
            return block()
        } catch (e: Exception) {
            val error = ErrorMapper.map(e, "$operation in store \"$name\"")
            if (!error.isUnrecoverable || !options.resetOnError) throw error
            try {
                wipe(options)
            } catch (wipeError: Exception) {
                throw CrossvaultError(
                    error.code,
                    "${error.message} Wiping the store (resetOnError) also failed: ${wipeError.message}",
                    nativeType = error.nativeType,
                    unreadableKeys = error.unreadableKeys,
                    cause = error,
                )
            }
            throw error.withStoreReset()
        }
    }

    /** Deletes everything of this store: entries, key and the 1.x file. */
    private fun wipe(options: CallOptions) {
        if (options.migrateFromEncryptedSharedPreferences && legacy.fileExists()) {
            legacy.deleteFile()
        }
        if (!prefs.edit().clear().commit()) {
            throw CrossvaultError(ErrorCode.UNKNOWN, "SharedPreferences.commit() returned false.")
        }
        cipher.deleteKey()
    }

    companion object {
        const val FORMAT_VERSION: Byte = 0x01
        const val IV_BYTES = 12
        const val TAG_BYTES = 16
        private const val LOW_SPACE_BYTES = 1L shl 20

        fun dataFileName(storeName: String) = "${storeName}_v2"
    }
}

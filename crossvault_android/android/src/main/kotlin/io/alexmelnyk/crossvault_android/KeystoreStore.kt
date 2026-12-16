package io.alexmelnyk.crossvault_android

import android.content.SharedPreferences
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.io.encoding.Base64
import kotlin.io.encoding.ExperimentalEncodingApi

/**
 * The `keystore` backend: values encrypted with AES-256-GCM under a key in
 * AndroidKeyStore, stored as Base64 in a plain SharedPreferences file.
 * The layout is a stable contract, see STORAGE_LAYOUT.md:
 *
 * plain entry = Base64(0x01 ‖ IV (12 bytes) ‖ ciphertext ‖ tag (16 bytes)),
 * AAD = the key as UTF-8.
 *
 * Protected entries (`requireAuthentication`) live in the same file:
 *
 * protected entry = Base64(level ‖ data key id (4) ‖ IV (12) ‖ ciphertext ‖
 * tag (16)), level 0x02 (`biometricOrDeviceCredential`) or 0x03
 * (`biometricOnly`), AAD = level ‖ the key as UTF-8, encrypted with the
 * level's data key: a random AES-256 key, wrapped by an auth-bound Keystore
 * key ([AuthKeys]) and stored in [authPrefs] under the level's name as
 * Base64(0x01 ‖ data key id (4) ‖ IV (12) ‖ wrapped key ‖ tag (16)).
 * Unwrapping (or creating) the data key is the one operation that shows
 * the prompt, so a read, a write or a whole readAll prompts once per level.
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
    private val authPrefs: SharedPreferences,
    private val authKeys: AuthKeys,
    private val authenticator: Authenticator,
    private val random: SecureRandom = SecureRandom(),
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
            val envelope = decodeEnvelope(stored)
            val level = AuthLevel.ofEnvelope(envelope[0])
            if (level == null) {
                open(key, envelope)
            } else {
                // Checked before the prompt: a stale value needs no user.
                if (!envelope.hasKeyId(requireWrappedKey(level).id)) throw replaced(level)
                val dataKey = unlockDataKey(level, options.prompt)
                try {
                    openProtected(key, envelope, level, dataKey)
                } finally {
                    dataKey.key.fill(0)
                }
            }
        }

    override fun set(key: String, value: String, options: CallOptions) =
        guard("setValue", options) {
            migrateIfNeeded(options)
            val level = options.requirement
            val sealed = if (level == null) {
                ensureKeyForWrite()
                seal(key, value)
            } else {
                val dataKey = dataKeyForWrite(level, options.prompt)
                try {
                    sealProtected(key, value, level, dataKey)
                } finally {
                    dataKey.key.fill(0)
                }
            }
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

            // Sort the entries by protection level without decrypting.
            val plain = LinkedHashMap<String, Any?>()
            val protected = LinkedHashMap<AuthLevel, MutableMap<String, ByteArray>>()
            for ((key, raw) in entries) {
                val level = (raw as? String)?.let { envelopeLevel(it) }
                if (level == null) {
                    plain[key] = raw
                } else {
                    protected.getOrPut(level) { LinkedHashMap() }[key] = decodeEnvelope(raw as String)
                }
            }

            if (plain.isNotEmpty() && !cipher.keyExists()) {
                throw CrossvaultError(
                    ErrorCode.KEY_INVALIDATED,
                    missingKeyMessage(),
                    unreadableKeys = plain.keys.sorted(),
                )
            }
            val result = HashMap<String, String>()
            val failures = LinkedHashMap<String, CrossvaultError>()
            val failedLevels = HashSet<AuthLevel>()
            for ((key, raw) in plain) {
                try {
                    val stored = raw as? String
                        ?: throw CrossvaultError.dataCorrupted("The entry is not a string.")
                    result[key] = open(key, decodeEnvelope(stored))
                } catch (e: Exception) {
                    val error = ErrorMapper.map(e, "readAll")
                    // A transient Keystore failure says nothing about the
                    // data; report it as such instead of listing every key.
                    if (error.code == ErrorCode.KEYSTORE_UNAVAILABLE) throw error
                    failures[key] = error
                }
            }

            // Plain values are done; now at most one prompt per level. A
            // cancelled prompt (authFailed) fails the whole call.
            for ((level, all) in protected) {
                val values = LinkedHashMap<String, ByteArray>()
                val dataKey = try {
                    val id = requireWrappedKey(level).id
                    for ((key, envelope) in all) {
                        if (envelope.hasKeyId(id)) {
                            values[key] = envelope
                        } else {
                            failures[key] = replaced(level)
                            failedLevels.add(level)
                        }
                    }
                    if (values.isEmpty()) continue
                    unlockDataKey(level, options.prompt)
                } catch (e: CrossvaultError) {
                    if (!e.isUnrecoverable) throw e
                    all.keys.forEach { failures[it] = e }
                    failedLevels.add(level)
                    continue
                }
                try {
                    for ((key, envelope) in values) {
                        try {
                            result[key] = openProtected(key, envelope, level, dataKey)
                        } catch (e: Exception) {
                            val error = ErrorMapper.map(e, "readAll")
                            if (!error.isUnrecoverable) throw error
                            failures[key] = error
                            failedLevels.add(level)
                        }
                    }
                } finally {
                    dataKey.key.fill(0)
                }
            }

            if (failures.isNotEmpty()) {
                val first = failures.values.firstOrNull { it.code == ErrorCode.KEY_INVALIDATED }
                    ?: failures.values.first()
                val plainFailed = failures.keys.any { it in plain }
                throw CrossvaultError(
                    first.code,
                    "readAll: ${failures.size} of ${entries.size} values in store \"$name\" cannot be read.",
                    nativeType = first.nativeType,
                    unreadableKeys = failures.keys.sorted(),
                    cause = first,
                    levels = if (plainFailed) emptySet() else failedLevels,
                )
            }
            result
        }

    override fun deleteAll(prefix: String?, options: CallOptions) =
        guard("deleteAll", options) {
            if (prefix == null) {
                // The whole store: also the 1.x file and the keys, so a store
                // whose key is gone becomes usable again.
                if (options.migrateFromEncryptedSharedPreferences && legacy.fileExists()) {
                    legacy.deleteFile()
                }
                commit(prefs.edit().clear(), 0)
                cipher.deleteKey()
                deleteLevels(AuthLevel.values().toSet())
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
                    val back = storedString(key)?.let { open(key, decodeEnvelope(it)) }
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

    // Plain values.

    private fun ensureKeyForWrite() {
        if (cipher.keyExists()) return
        if (hasPlainEntries()) {
            throw CrossvaultError(ErrorCode.KEY_INVALIDATED, missingKeyMessage())
        }
        cipher.createKey()
    }

    private fun hasPlainEntries(): Boolean =
        prefs.all.values.any { raw -> (raw as? String)?.let { envelopeLevel(it) } == null }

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

    private fun decodeEnvelope(stored: String): ByteArray {
        val envelope = try {
            Base64.Default.decode(stored)
        } catch (e: IllegalArgumentException) {
            throw CrossvaultError.dataCorrupted("The stored value is not valid Base64.", e)
        }
        if (envelope.isEmpty()) throw CrossvaultError.dataCorrupted("The stored value is empty.")
        return envelope
    }

    /** The protection level of a stored entry; `null` for plain or unreadable entries. */
    private fun envelopeLevel(stored: String): AuthLevel? = try {
        Base64.Default.decode(stored).firstOrNull()?.let { AuthLevel.ofEnvelope(it) }
    } catch (_: IllegalArgumentException) {
        null
    }

    private fun open(key: String, envelope: ByteArray): String {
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
        return decodeUtf8(cipher.decrypt(iv, ciphertext, key.toByteArray(Charsets.UTF_8)))
    }

    private fun decodeUtf8(bytes: ByteArray): String =
        Charsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(bytes))
            .toString()

    // Protected values.

    private class DataKey(val id: ByteArray, val key: ByteArray)

    private class WrappedKey(val id: ByteArray, val iv: ByteArray, val wrapped: ByteArray)

    private fun wrappedKey(level: AuthLevel): WrappedKey? {
        val stored = try {
            authPrefs.getString(level.wireName, null)
        } catch (e: ClassCastException) {
            null
        } ?: return null
        val bytes = try {
            Base64.Default.decode(stored)
        } catch (_: IllegalArgumentException) {
            return null
        }
        if (bytes.size != 1 + KEY_ID_BYTES + IV_BYTES + DATA_KEY_BYTES + TAG_BYTES || bytes[0] != FORMAT_VERSION) {
            return null
        }
        return WrappedKey(
            id = bytes.copyOfRange(1, 1 + KEY_ID_BYTES),
            iv = bytes.copyOfRange(1 + KEY_ID_BYTES, 1 + KEY_ID_BYTES + IV_BYTES),
            wrapped = bytes.copyOfRange(1 + KEY_ID_BYTES + IV_BYTES, bytes.size),
        )
    }

    private fun invalidated(level: AuthLevel, why: String, cause: Throwable? = null) = CrossvaultError(
        ErrorCode.KEY_INVALIDATED,
        "The ${level.wireName} values of store \"$name\" can no longer be read: $why. " +
            "Delete them and write them again.",
        nativeType = (cause as? CrossvaultError)?.nativeType ?: cause?.javaClass?.name,
        cause = cause,
        levels = setOf(level),
    )

    /**
     * The wrapped data key of [level], or `keyInvalidated` when it or its
     * auth key is gone. Never prompts.
     */
    private fun requireWrappedKey(level: AuthLevel): WrappedKey {
        val wrapped = wrappedKey(level)
        if (wrapped == null || !authKeys.exists(level)) {
            throw invalidated(level, "its Keystore key is missing")
        }
        return wrapped
    }

    /** `keyInvalidated` for a value sealed under a replaced data key. */
    private fun replaced(level: AuthLevel) =
        invalidated(level, "it was written under a key that was replaced after an enrollment change")

    /** Unlocks the data key of [level]: one prompt. */
    private fun unlockDataKey(level: AuthLevel, prompt: PromptTexts): DataKey {
        val wrapped = requireWrappedKey(level)
        authenticator.check(level)
        val locked = try {
            authKeys.unwrapCipher(level, wrapped.iv)
        } catch (e: Exception) {
            val error = ErrorMapper.map(e, "Opening the ${level.wireName} key")
            if (error.code == ErrorCode.KEY_INVALIDATED) {
                throw invalidated(level, "the biometric enrollment or the screen lock changed", e)
            }
            throw error
        }
        val unlocked = authenticator.authenticate(locked, level, prompt)
        val key = try {
            unlocked.doFinal(wrapped.wrapped)
        } catch (e: Exception) {
            val error = ErrorMapper.map(e, "Unwrapping the ${level.wireName} key")
            if (error.code == ErrorCode.KEY_INVALIDATED || error.code == ErrorCode.DATA_CORRUPTED) {
                throw invalidated(level, "its wrapped key cannot be opened", e)
            }
            throw error
        }
        return DataKey(wrapped.id, key)
    }

    /**
     * The data key of [level] for a write: one prompt. Starts a new data key
     * (and auth key) when there is none or the old one was invalidated;
     * values written under the old one then read as invalidated.
     */
    private fun dataKeyForWrite(level: AuthLevel, prompt: PromptTexts): DataKey {
        authenticator.check(level)
        val wrapped = wrappedKey(level)
        if (wrapped != null && authKeys.exists(level)) {
            val locked = try {
                authKeys.unwrapCipher(level, wrapped.iv)
            } catch (e: Exception) {
                val error = ErrorMapper.map(e, "Opening the ${level.wireName} key")
                if (error.code != ErrorCode.KEY_INVALIDATED) throw error
                null
            }
            if (locked != null) {
                val unlocked = authenticator.authenticate(locked, level, prompt)
                try {
                    return DataKey(wrapped.id, unlocked.doFinal(wrapped.wrapped))
                } catch (e: Exception) {
                    // A wrapped key that cannot be opened is replaced below,
                    // like an invalidated one.
                    if (!ErrorMapper.map(e, "Unwrapping the ${level.wireName} key").isUnrecoverable) throw e
                }
            }
        }
        return newDataKey(level, prompt)
    }

    private fun newDataKey(level: AuthLevel, prompt: PromptTexts): DataKey {
        authKeys.delete(level)
        authKeys.create(level)
        val id = ByteArray(KEY_ID_BYTES).also { random.nextBytes(it) }
        val key = ByteArray(DATA_KEY_BYTES).also { random.nextBytes(it) }
        val unlocked = authenticator.authenticate(authKeys.wrapCipher(level), level, prompt)
        val wrapped = unlocked.doFinal(key)
        val iv = unlocked.iv
        require(iv.size == IV_BYTES) { "Unexpected IV length ${iv.size}" }
        val entry = ByteArray(1 + KEY_ID_BYTES + IV_BYTES + wrapped.size)
        entry[0] = FORMAT_VERSION
        System.arraycopy(id, 0, entry, 1, KEY_ID_BYTES)
        System.arraycopy(iv, 0, entry, 1 + KEY_ID_BYTES, IV_BYTES)
        System.arraycopy(wrapped, 0, entry, 1 + KEY_ID_BYTES + IV_BYTES, wrapped.size)
        commit(authPrefs.edit().putString(level.wireName, Base64.Default.encode(entry)), entry.size.toLong())
        return DataKey(id, key)
    }

    private fun ByteArray.hasKeyId(id: ByteArray): Boolean =
        size >= 1 + KEY_ID_BYTES && copyOfRange(1, 1 + KEY_ID_BYTES).contentEquals(id)

    private fun aad(level: AuthLevel, key: String): ByteArray =
        byteArrayOf(level.envelopeVersion) + key.toByteArray(Charsets.UTF_8)

    private fun sealProtected(key: String, value: String, level: AuthLevel, dataKey: DataKey): String {
        val gcm = Cipher.getInstance(SOFTWARE_TRANSFORMATION)
        val iv = ByteArray(IV_BYTES).also { random.nextBytes(it) }
        gcm.init(Cipher.ENCRYPT_MODE, SecretKeySpec(dataKey.key, "AES"), GCMParameterSpec(TAG_BYTES * 8, iv))
        gcm.updateAAD(aad(level, key))
        val ciphertext = gcm.doFinal(value.toByteArray(Charsets.UTF_8))
        val envelope = ByteArray(1 + KEY_ID_BYTES + IV_BYTES + ciphertext.size)
        envelope[0] = level.envelopeVersion
        System.arraycopy(dataKey.id, 0, envelope, 1, KEY_ID_BYTES)
        System.arraycopy(iv, 0, envelope, 1 + KEY_ID_BYTES, IV_BYTES)
        System.arraycopy(ciphertext, 0, envelope, 1 + KEY_ID_BYTES + IV_BYTES, ciphertext.size)
        return Base64.Default.encode(envelope)
    }

    private fun openProtected(key: String, envelope: ByteArray, level: AuthLevel, dataKey: DataKey): String {
        if (envelope.size < 1 + KEY_ID_BYTES + IV_BYTES + TAG_BYTES) {
            throw CrossvaultError.dataCorrupted("The stored value is too short.")
                .forLevels(setOf(level))
        }
        if (!envelope.hasKeyId(dataKey.id)) {
            throw invalidated(level, "it was written under a key that was replaced")
        }
        val iv = envelope.copyOfRange(1 + KEY_ID_BYTES, 1 + KEY_ID_BYTES + IV_BYTES)
        val ciphertext = envelope.copyOfRange(1 + KEY_ID_BYTES + IV_BYTES, envelope.size)
        try {
            val gcm = Cipher.getInstance(SOFTWARE_TRANSFORMATION)
            gcm.init(Cipher.DECRYPT_MODE, SecretKeySpec(dataKey.key, "AES"), GCMParameterSpec(TAG_BYTES * 8, iv))
            gcm.updateAAD(aad(level, key))
            return decodeUtf8(gcm.doFinal(ciphertext))
        } catch (e: Exception) {
            throw ErrorMapper.map(e, "Decrypting a ${level.wireName} value").forLevels(setOf(level))
        }
    }

    /** Deletes the protected values, data keys and auth keys of [levels]. */
    private fun deleteLevels(levels: Set<AuthLevel>) {
        val versions = levels.map { it.envelopeVersion }.toSet()
        val doomed = prefs.all.filter { (_, raw) ->
            (raw as? String)?.let { envelopeLevel(it) }?.envelopeVersion in versions
        }.keys
        if (doomed.isNotEmpty()) {
            val editor = prefs.edit()
            doomed.forEach { editor.remove(it) }
            commit(editor, 0)
        }
        val authEditor = authPrefs.edit()
        levels.forEach { authEditor.remove(it.wireName) }
        commit(authEditor, 0)
        levels.forEach { authKeys.delete(it) }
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
                if (error.levels.isEmpty()) wipe(options) else deleteLevels(error.levels)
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

    /** Deletes everything of this store: entries, keys and the 1.x file. */
    private fun wipe(options: CallOptions) {
        if (options.migrateFromEncryptedSharedPreferences && legacy.fileExists()) {
            legacy.deleteFile()
        }
        if (!prefs.edit().clear().commit()) {
            throw CrossvaultError(ErrorCode.UNKNOWN, "SharedPreferences.commit() returned false.")
        }
        cipher.deleteKey()
        deleteLevels(AuthLevel.values().toSet())
    }

    companion object {
        const val FORMAT_VERSION: Byte = 0x01
        const val IV_BYTES = 12
        const val TAG_BYTES = 16
        const val KEY_ID_BYTES = 4
        const val DATA_KEY_BYTES = 32
        private const val LOW_SPACE_BYTES = 1L shl 20
        private const val SOFTWARE_TRANSFORMATION = "AES/GCM/NoPadding"

        fun dataFileName(storeName: String) = "${storeName}_v2"

        fun authFileName(storeName: String) = "${storeName}_v2_auth"
    }
}

package io.alexmelnyk.crossvault_android.fss

import android.content.SharedPreferences
import io.alexmelnyk.crossvault_android.CrossvaultError
import io.alexmelnyk.crossvault_android.ErrorCode
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.io.encoding.Base64
import kotlin.io.encoding.ExperimentalEncodingApi

/** Where flutter_secure_storage kept its data (`FlutterSecureStorageSource`). */
internal data class FssSource(
    val sharedPreferencesName: String = DEFAULT_PREFERENCES_NAME,
    val preferencesKeyPrefix: String = DEFAULT_KEY_PREFIX,
    val storageNamespace: String? = null,
) {
    /** The data file: the namespace wins over the preferences name. */
    val dataFileName: String get() = storageNamespace ?: sharedPreferencesName

    companion object {
        const val DEFAULT_PREFERENCES_NAME = "FlutterSecureStorage"
        const val DEFAULT_KEY_PREFIX = "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg"
    }
}

/** The values read, and the keys that exist but cannot be read. */
internal class FssReadResult(
    val values: Map<String, String>,
    val failures: Map<String, CrossvaultError>,
)

/**
 * Keystore operations on flutter_secure_storage's keys. Implemented with
 * AndroidKeyStore in [AndroidFssKeys]; tests use software keys.
 */
internal interface FssKeys {
    /**
     * Decrypts [data] with the private key of the RSA pair at [alias], with
     * OAEP (SHA-256, MGF1 with SHA-1) or PKCS#1 v1.5 padding. Returns `null`
     * when there is no RSA key at [alias].
     */
    fun rsaDecrypt(alias: String, oaep: Boolean, data: ByteArray): ByteArray?

    /**
     * AES-GCM decrypts [data] (ciphertext and 128-bit tag) with the secret
     * key at [alias]. Returns `null` when there is no secret key at [alias].
     * Throws [FssAuthenticationRequired] when the key needs user
     * authentication.
     */
    fun aesGcmDecrypt(alias: String, iv: ByteArray, data: ByteArray): ByteArray?
}

/** Thrown by [FssKeys] when a key cannot be used without a user prompt. */
internal class FssAuthenticationRequired(cause: Throwable) : Exception(cause.message, cause)

/**
 * The EncryptedSharedPreferences file of flutter_secure_storage 9.x
 * (`encryptedSharedPreferences: true`). Implemented with Jetpack Security.
 */
internal interface FssEncryptedPrefs {
    /** Every decrypted entry of the file [name]. */
    fun readAll(name: String): Map<String, String>

    /** Removes the decrypted entry names [entries] from the file [name]. */
    fun remove(name: String, entries: Collection<String>)
}

/**
 * Reads and deletes flutter_secure_storage's Android data. The formats are
 * described in crossvault/FLUTTER_SECURE_STORAGE_FORMATS.md.
 *
 * Never writes anything except in [delete]. Every key and cipher
 * combination flutter_secure_storage 9.x to 11.x could have used is tried,
 * so the algorithm markers are only a hint.
 */
@OptIn(ExperimentalEncodingApi::class)
internal class FssReader(
    private val packageName: String,
    private val prefs: (String) -> SharedPreferences,
    private val keys: FssKeys,
    private val encrypted: FssEncryptedPrefs,
) {
    /** A value cipher: an AES key and how values are laid out. */
    private class Candidate(val key: ByteArray, val gcm: Boolean, val algorithm: String)

    fun read(source: FssSource): FssReadResult {
        val data = prefs(source.dataFileName).all
        if (data.isEmpty()) return FssReadResult(emptyMap(), emptyMap())
        val entryPrefix = source.preferencesKeyPrefix + "_"

        val plain = data.filter { (name, value) ->
            value is String && name.startsWith(entryPrefix) && !name.endsWith(BACKUP_SUFFIX)
        }
        val espEntries = data.keys.filter { isEncryptedEntry(it, entryPrefix) }
        val hasKeysets = data.keys.any { it in KEYSETS }

        val values = HashMap<String, String>()
        val failures = HashMap<String, CrossvaultError>()

        if (hasKeysets && espEntries.isNotEmpty()) {
            if (plain.isNotEmpty()) {
                throw CrossvaultError(
                    ErrorCode.DATA_CORRUPTED,
                    "The flutter_secure_storage file \"${source.dataFileName}\" mixes " +
                        "EncryptedSharedPreferences entries with plain entries (an interrupted " +
                        "migration); Jetpack Security cannot read it.",
                )
            }
            for ((name, value) in encrypted.readAll(source.dataFileName)) {
                if (name.startsWith(entryPrefix) && !name.endsWith(BACKUP_SUFFIX)) {
                    values[name.removePrefix(entryPrefix)] = value
                }
            }
        }

        if (plain.isNotEmpty()) {
            val candidates = ArrayList<Candidate>()
            val keyErrors = ArrayList<Exception>()
            loadCandidates(source, candidates, keyErrors)
            for ((name, raw) in plain) {
                val key = name.removePrefix(entryPrefix)
                try {
                    values[key] = decrypt(raw as String, candidates, keyErrors)
                } catch (e: CrossvaultError) {
                    failures[key] = e
                }
            }
        }
        return FssReadResult(values, failures)
    }

    fun delete(source: FssSource, keys: Collection<String>) {
        if (keys.isEmpty()) return
        val file = prefs(source.dataFileName)
        val entryPrefix = source.preferencesKeyPrefix + "_"
        val all = file.all
        val plain = keys.map { entryPrefix + it }.filter { all.containsKey(it) }
        if (plain.isNotEmpty()) {
            val editor = file.edit()
            plain.forEach { editor.remove(it) }
            if (!editor.commit()) {
                throw CrossvaultError(
                    ErrorCode.UNKNOWN,
                    "Writing the flutter_secure_storage file \"${source.dataFileName}\" failed.",
                )
            }
        }
        val rest = keys.map { entryPrefix + it }.filter { it !in plain }
        val hasEsp = all.keys.any { it in KEYSETS } && all.keys.any { isEncryptedEntry(it, entryPrefix) }
        if (rest.isNotEmpty() && hasEsp) {
            encrypted.remove(source.dataFileName, rest)
        }
    }

    private fun isEncryptedEntry(name: String, entryPrefix: String): Boolean =
        name !in KEYSETS && !name.startsWith(entryPrefix) &&
            !name.startsWith(MARKER_PREFIX) && !name.endsWith(BACKUP_SUFFIX) &&
            name != BACKUP_STATUS

    // Keys.

    /** The storage cipher named by the algorithm markers, if any. */
    private fun markedStorageAlgorithm(source: FssSource): String? {
        val files = listOf(
            "$CONFIG_FILE:${source.dataFileName}",
            CONFIG_FILE,
            source.dataFileName,
        )
        for (file in files) {
            val value = prefs(file).all[MARKER_STORAGE]
            if (value is String) return value
        }
        return null
    }

    /**
     * Every AES key flutter_secure_storage may have used for this data
     * file, ordered so that the cipher named by the markers comes first.
     */
    private fun loadCandidates(
        source: FssSource,
        out: MutableList<Candidate>,
        errors: MutableList<Exception>,
    ) {
        // (wrapped-key file, alias suffix) pairs: the configured one first,
        // then the one flutter_secure_storage moves keys from when an app
        // starts or stops using storageNamespace.
        val namespace = source.storageNamespace
        val locations = if (namespace != null) {
            listOf("$KEY_FILE:$namespace" to ".$namespace", KEY_FILE to "")
        } else {
            listOf(KEY_FILE to "", "$KEY_FILE:${source.dataFileName}" to ".${source.dataFileName}")
        }
        val found = ArrayList<Candidate>()
        for ((file, suffix) in locations) {
            val entries = prefs(file).all
            val rsaAliases = listOf(
                "$packageName.$OAEP_ALIAS$suffix" to true,
                "$packageName.$PKCS1_ALIAS$suffix" to false,
            )
            for ((entry, gcm, algorithm) in WRAPPED_KEYS) {
                val wrapped = entries[entry] as? String ?: continue
                val bytes = decodeBase64(wrapped) ?: continue
                for ((alias, oaep) in rsaAliases) {
                    try {
                        val key = keys.rsaDecrypt(alias, oaep, bytes) ?: continue
                        if (key.size in AES_KEY_SIZES) {
                            found.add(Candidate(key, gcm, algorithm))
                            break
                        }
                    } catch (e: Exception) {
                        errors.add(e)
                    }
                }
            }
            val appKey = entries[BIOMETRIC_APP_KEY] as? String
            val appKeyIv = entries[BIOMETRIC_IV] as? String
            if (appKey != null && appKeyIv != null) {
                try {
                    val iv = decodeBase64(appKeyIv)
                    val sealed = decodeBase64(appKey)
                    if (iv != null && sealed != null) {
                        val key = keys.aesGcmDecrypt("$packageName.$PKCS1_ALIAS$suffix", iv, sealed)
                        if (key != null && key.size in AES_KEY_SIZES) {
                            found.add(Candidate(key, gcm = true, algorithm = GCM))
                        }
                    }
                } catch (e: Exception) {
                    errors.add(e)
                }
            }
        }
        val marked = markedStorageAlgorithm(source)
        out.addAll(found.filter { it.algorithm == marked })
        out.addAll(found.filter { it.algorithm != marked && it.gcm })
        out.addAll(found.filter { it.algorithm != marked && !it.gcm })
    }

    // Values.

    private fun decrypt(raw: String, candidates: List<Candidate>, keyErrors: List<Exception>): String {
        val bytes = decodeBase64(raw)
            ?: throw CrossvaultError.dataCorrupted("The stored value is not valid Base64.")
        if (candidates.isEmpty()) throw noKeyError(keyErrors)
        for (candidate in candidates) {
            val plaintext = try {
                if (candidate.gcm) gcmDecrypt(candidate.key, bytes) else cbcDecrypt(candidate.key, bytes)
            } catch (_: Exception) {
                null
            } ?: continue
            utf8(plaintext)?.let { return it }
        }
        throw CrossvaultError(
            ErrorCode.DATA_CORRUPTED,
            "No flutter_secure_storage key decrypts this value.",
        )
    }

    private fun noKeyError(errors: List<Exception>): CrossvaultError {
        val auth = errors.firstOrNull { it is FssAuthenticationRequired }
        if (auth != null) {
            return CrossvaultError(
                AUTH_FAILED,
                "The flutter_secure_storage key needs user authentication (biometric cipher); " +
                    "the import does not show a prompt.",
                nativeType = (auth.cause ?: auth).javaClass.name,
                cause = auth,
            )
        }
        val first = errors.firstOrNull()
        return CrossvaultError(
            ErrorCode.KEY_INVALIDATED,
            "No flutter_secure_storage key can be unwrapped: the Keystore key is missing or " +
                "invalidated (for example after a restore from backup)." +
                (first?.let { " Last error: ${it.javaClass.simpleName}: ${it.message}" } ?: ""),
            nativeType = first?.javaClass?.name,
            cause = first,
        )
    }

    companion object {
        const val AUTH_FAILED = "authFailed"

        private const val KEY_FILE = "FlutterSecureKeyStorage"
        private const val CONFIG_FILE = "FlutterSecureStorageConfiguration"
        private const val MARKER_PREFIX = "FlutterSecureSAlgorithm"
        private const val MARKER_STORAGE = "FlutterSecureSAlgorithmStorage"
        private const val BACKUP_SUFFIX = "_BACKUP"
        private const val BACKUP_STATUS = "FlutterSecureStorageBackupStatus"
        private const val OAEP_ALIAS = "FlutterSecureStoragePluginKeyOAEP"
        private const val PKCS1_ALIAS = "FlutterSecureStoragePluginKey"
        private const val BIOMETRIC_APP_KEY = "BVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK"
        private const val BIOMETRIC_IV = "KeyStoreIV1"
        private const val GCM = "AES_GCM_NoPadding"
        private const val CBC = "AES_CBC_PKCS7Padding"

        /** Wrapped-key entry, GCM or CBC, storage-cipher marker name. */
        private val WRAPPED_KEYS = listOf(
            Triple("AESVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK", true, GCM),
            Triple("VGhpcyBpcyB0aGUga2V5IGZvcihBIHNlY3XyZZBzdG9yYWdlIEFFUyBLZXkK", true, GCM),
            Triple("VGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK", false, CBC),
        )

        val KEYSETS = setOf(
            "__androidx_security_crypto_encrypted_prefs_key_keyset__",
            "__androidx_security_crypto_encrypted_prefs_value_keyset__",
        )

        private val AES_KEY_SIZES = setOf(16, 24, 32)

        /** Android `Base64.DEFAULT` output: may contain line breaks. */
        fun decodeBase64(text: String): ByteArray? = try {
            Base64.Default.decode(text.filterNot { it.isWhitespace() })
        } catch (_: IllegalArgumentException) {
            null
        }

        private fun gcmDecrypt(key: ByteArray, data: ByteArray): ByteArray? {
            if (data.size < 12 + 16) return null
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, data, 0, 12))
            return cipher.doFinal(data, 12, data.size - 12)
        }

        private fun cbcDecrypt(key: ByteArray, data: ByteArray): ByteArray? {
            if (data.size < 32 || (data.size - 16) % 16 != 0) return null
            val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(data, 0, 16))
            return cipher.doFinal(data, 16, data.size - 16)
        }

        private fun utf8(bytes: ByteArray): String? = try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes))
                .toString()
        } catch (_: Exception) {
            null
        }
    }
}

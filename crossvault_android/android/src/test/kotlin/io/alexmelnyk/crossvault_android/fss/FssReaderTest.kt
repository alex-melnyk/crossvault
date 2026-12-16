package io.alexmelnyk.crossvault_android.fss

import io.alexmelnyk.crossvault_android.CrossvaultError
import io.alexmelnyk.crossvault_android.FakePrefs
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.SecureRandom
import java.security.spec.MGF1ParameterSpec
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.OAEPParameterSpec
import javax.crypto.spec.PSource
import javax.crypto.spec.SecretKeySpec
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

/**
 * Fixtures are produced here with the same algorithms, key sizes, entry
 * names and Base64 flavour as flutter_secure_storage 9.x to 11.x (see
 * FLUTTER_SECURE_STORAGE_FORMATS.md), with software keys in place of
 * AndroidKeyStore.
 */
class FssReaderTest {
    private val pkg = "com.example.app"
    private val files = HashMap<String, FakePrefs>()
    private val keys = SoftwareKeys()
    private val esp = FakeEncryptedPrefs()
    private val random = SecureRandom()

    private fun prefs(name: String) = files.getOrPut(name) { FakePrefs() }
    private fun reader() = FssReader(pkg, ::prefs, keys, esp)

    // Writers in flutter_secure_storage's formats.

    /** Android `Base64.DEFAULT`: 76-character lines, each ending in "\n". */
    private fun androidBase64(bytes: ByteArray): String =
        Base64.getEncoder().encodeToString(bytes).chunked(76).joinToString("") { "$it\n" }

    private fun randomBytes(size: Int) = ByteArray(size).also { random.nextBytes(it) }

    private fun gcm(key: ByteArray, plaintext: String): ByteArray {
        val iv = randomBytes(12)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
        return iv + cipher.doFinal(plaintext.toByteArray(Charsets.UTF_8))
    }

    private fun cbc(key: ByteArray, plaintext: String): ByteArray {
        val iv = randomBytes(16)
        val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(iv))
        return iv + cipher.doFinal(plaintext.toByteArray(Charsets.UTF_8))
    }

    /** `Cipher.wrap` with flutter_secure_storage's RSA settings. */
    private fun wrap(pair: KeyPair, oaep: Boolean, key: ByteArray): ByteArray {
        val cipher = Cipher.getInstance(if (oaep) "RSA/ECB/OAEPPadding" else "RSA/ECB/PKCS1Padding")
        if (oaep) {
            cipher.init(
                Cipher.ENCRYPT_MODE,
                pair.public,
                OAEPParameterSpec("SHA-256", "MGF1", MGF1ParameterSpec.SHA1, PSource.PSpecified.DEFAULT),
            )
        } else {
            cipher.init(Cipher.ENCRYPT_MODE, pair.public)
        }
        return cipher.doFinal(key)
    }

    private fun put(file: String, name: String, value: String) {
        prefs(file).data[name] = value
    }

    private fun writeValues(file: String, prefix: String, values: Map<String, String>, seal: (String) -> ByteArray) {
        for ((key, value) in values) put(file, "${prefix}_$key", androidBase64(seal(value)))
    }

    private fun markers(file: String, key: String, storage: String) {
        put(file, "FlutterSecureSAlgorithmKey", key)
        put(file, "FlutterSecureSAlgorithmStorage", storage)
    }

    private val values = mapOf(
        "token" to "abc123",
        "empty" to "",
        "ключ 🔑" to "значение 🔐 \u0000 end " + "x".repeat(300),
    )

    private fun read(source: FssSource = FssSource()): FssReadResult = reader().read(source)

    // flutter_secure_storage 10.x / 11.x default: RSA-OAEP + AES-GCM.

    @Test
    fun readsTheV11DefaultFormat() {
        val aes = randomBytes(16)
        val pair = keys.rsa("$pkg.FlutterSecureStoragePluginKeyOAEP")
        put(
            "FlutterSecureKeyStorage",
            "AESVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK",
            androidBase64(wrap(pair, oaep = true, aes)),
        )
        markers(
            "FlutterSecureStorageConfiguration:FlutterSecureStorage",
            "RSA_ECB_OAEPwithSHA_256andMGF1Padding",
            "AES_GCM_NoPadding",
        )
        writeValues("FlutterSecureStorage", FssSource.DEFAULT_KEY_PREFIX, values) { gcm(aes, it) }
        // Entries that are not values.
        put("FlutterSecureStorage", "${FssSource.DEFAULT_KEY_PREFIX}_token_BACKUP", "old")
        put("FlutterSecureStorage", "unrelated", "x")

        val result = read()
        assertEquals(values, result.values)
        assertTrue(result.failures.isEmpty())
    }

    // flutter_secure_storage 9.x default: RSA PKCS#1 + AES-CBC, markers in the data file.

    @Test
    fun readsTheV9DefaultFormat() {
        val aes = randomBytes(16)
        val pair = keys.rsa("$pkg.FlutterSecureStoragePluginKey")
        put(
            "FlutterSecureKeyStorage",
            "VGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK",
            androidBase64(wrap(pair, oaep = false, aes)),
        )
        markers("FlutterSecureStorage", "RSA_ECB_PKCS1Padding", "AES_CBC_PKCS7Padding")
        writeValues("FlutterSecureStorage", FssSource.DEFAULT_KEY_PREFIX, values) { cbc(aes, it) }

        val result = read()
        assertEquals(values, result.values)
        assertTrue(result.failures.isEmpty())
    }

    @Test
    fun readsTheV9GcmFormatWithItsOwnKeyName() {
        val aes = randomBytes(16)
        val pair = keys.rsa("$pkg.FlutterSecureStoragePluginKeyOAEP")
        put(
            "FlutterSecureKeyStorage",
            "VGhpcyBpcyB0aGUga2V5IGZvcihBIHNlY3XyZZBzdG9yYWdlIEFFUyBLZXkK",
            androidBase64(wrap(pair, oaep = true, aes)),
        )
        writeValues("FlutterSecureStorage", FssSource.DEFAULT_KEY_PREFIX, values) { gcm(aes, it) }
        assertEquals(values, read().values)
    }

    @Test
    fun readsAStoreWithoutMarkersWhateverTheCipher() {
        // A 10.x store half re-encrypted: some values CBC, some GCM.
        val cbcKey = randomBytes(16)
        val gcmKey = randomBytes(16)
        val pkcs1 = keys.rsa("$pkg.FlutterSecureStoragePluginKey")
        val oaep = keys.rsa("$pkg.FlutterSecureStoragePluginKeyOAEP")
        put(
            "FlutterSecureKeyStorage",
            "VGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK",
            androidBase64(wrap(pkcs1, oaep = false, cbcKey)),
        )
        put(
            "FlutterSecureKeyStorage",
            "AESVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK",
            androidBase64(wrap(oaep, oaep = true, gcmKey)),
        )
        writeValues("FlutterSecureStorage", FssSource.DEFAULT_KEY_PREFIX, mapOf("a" to "cbc value")) {
            cbc(cbcKey, it)
        }
        writeValues("FlutterSecureStorage", FssSource.DEFAULT_KEY_PREFIX, mapOf("b" to "gcm value")) {
            gcm(gcmKey, it)
        }
        assertEquals(mapOf("a" to "cbc value", "b" to "gcm value"), read().values)
    }

    @Test
    fun readsCustomNameAndPrefix() {
        val aes = randomBytes(16)
        val pair = keys.rsa("$pkg.FlutterSecureStoragePluginKeyOAEP")
        put(
            "FlutterSecureKeyStorage",
            "AESVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK",
            androidBase64(wrap(pair, oaep = true, aes)),
        )
        writeValues("my_prefs", "my_app", mapOf("k" to "v")) { gcm(aes, it) }
        // Entries of another prefix in the same file are not ours.
        writeValues("my_prefs", "other", mapOf("x" to "y")) { gcm(aes, it) }

        val result = read(FssSource(sharedPreferencesName = "my_prefs", preferencesKeyPrefix = "my_app"))
        assertEquals(mapOf("k" to "v"), result.values)
        assertTrue(read().values.isEmpty())
    }

    @Test
    fun readsAStorageNamespace() {
        val aes = randomBytes(16)
        val pair = keys.rsa("$pkg.FlutterSecureStoragePluginKeyOAEP.users")
        put(
            "FlutterSecureKeyStorage:users",
            "AESVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK",
            androidBase64(wrap(pair, oaep = true, aes)),
        )
        writeValues("users", FssSource.DEFAULT_KEY_PREFIX, values) { gcm(aes, it) }

        val source = FssSource(sharedPreferencesName = "ignored", storageNamespace = "users")
        assertEquals(values, read(source).values)
    }

    @Test
    fun findsTheKeyOfANamespaceTheAppStoppedUsing() {
        // flutter_secure_storage moves the key back to the plain file on its
        // next start; before that, it is still in the namespaced file.
        val aes = randomBytes(16)
        val pair = keys.rsa("$pkg.FlutterSecureStoragePluginKeyOAEP.FlutterSecureStorage")
        put(
            "FlutterSecureKeyStorage:FlutterSecureStorage",
            "AESVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK",
            androidBase64(wrap(pair, oaep = true, aes)),
        )
        writeValues("FlutterSecureStorage", FssSource.DEFAULT_KEY_PREFIX, mapOf("k" to "v")) { gcm(aes, it) }
        assertEquals(mapOf("k" to "v"), read().values)
    }

    // Biometric cipher (10.x, 11.x).

    private fun biometricStore(): ByteArray {
        val appKey = randomBytes(32)
        val keystoreKey = keys.aes("$pkg.FlutterSecureStoragePluginKey")
        val iv = randomBytes(16)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(keystoreKey, "AES"), GCMParameterSpec(128, iv))
        put("FlutterSecureKeyStorage", "KeyStoreIV1", androidBase64(iv))
        put(
            "FlutterSecureKeyStorage",
            "BVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK",
            androidBase64(cipher.doFinal(appKey)),
        )
        markers("FlutterSecureStorageConfiguration:FlutterSecureStorage", "AES_GCM_NoPadding", "AES_GCM_NoPadding")
        writeValues("FlutterSecureStorage", FssSource.DEFAULT_KEY_PREFIX, values) { gcm(appKey, it) }
        return appKey
    }

    @Test
    fun readsTheBiometricCipherWhenNoAuthenticationIsNeeded() {
        biometricStore()
        assertEquals(values, read().values)
    }

    @Test
    fun reportsAuthFailedWhenTheBiometricKeyNeedsAPrompt() {
        biometricStore()
        keys.requireAuthentication = true
        val result = read()
        assertTrue(result.values.isEmpty())
        assertEquals(values.keys, result.failures.keys)
        assertTrue(result.failures.values.all { it.code == "authFailed" })
    }

    // Failures.

    @Test
    fun reportsMissingKeyMaterialAsKeyInvalidated() {
        writeValues("FlutterSecureStorage", FssSource.DEFAULT_KEY_PREFIX, mapOf("k" to "v")) {
            gcm(randomBytes(16), it)
        }
        val result = read()
        assertEquals("keyInvalidated", result.failures.getValue("k").code)
    }

    @Test
    fun reportsAValueNoKeyDecrypts() {
        val aes = randomBytes(16)
        val pair = keys.rsa("$pkg.FlutterSecureStoragePluginKeyOAEP")
        put(
            "FlutterSecureKeyStorage",
            "AESVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK",
            androidBase64(wrap(pair, oaep = true, aes)),
        )
        writeValues("FlutterSecureStorage", FssSource.DEFAULT_KEY_PREFIX, mapOf("good" to "v")) { gcm(aes, it) }
        writeValues("FlutterSecureStorage", FssSource.DEFAULT_KEY_PREFIX, mapOf("other" to "v")) {
            gcm(randomBytes(16), it)
        }
        put("FlutterSecureStorage", "${FssSource.DEFAULT_KEY_PREFIX}_notBase64", "%%%")

        val result = read()
        assertEquals(mapOf("good" to "v"), result.values)
        assertEquals("dataCorrupted", result.failures.getValue("other").code)
        assertEquals("dataCorrupted", result.failures.getValue("notBase64").code)
    }

    @Test
    fun anEmptyOrMissingStoreReadsAsEmpty() {
        val result = read()
        assertTrue(result.values.isEmpty())
        assertTrue(result.failures.isEmpty())
        // Reading created no entries anywhere.
        assertTrue(files.values.all { it.data.isEmpty() && it.commits == 0 })
    }

    // EncryptedSharedPreferences (9.x).

    @Test
    fun readsEncryptedSharedPreferences() {
        put("FlutterSecureStorage", FssReader.KEYSETS.first(), "keyset")
        put("FlutterSecureStorage", FssReader.KEYSETS.last(), "keyset")
        put("FlutterSecureStorage", "AT2Fq8encryptedName", "AZ0encryptedValue")
        esp.files["FlutterSecureStorage"] = mutableMapOf(
            "${FssSource.DEFAULT_KEY_PREFIX}_token" to "abc",
            "${FssSource.DEFAULT_KEY_PREFIX}_🔑" to "v",
            "not ours" to "x",
        )
        assertEquals(mapOf("token" to "abc", "🔑" to "v"), read().values)

        reader().delete(FssSource(), listOf("token"))
        assertEquals(setOf("${FssSource.DEFAULT_KEY_PREFIX}_🔑", "not ours"), esp.files.getValue("FlutterSecureStorage").keys)
    }

    @Test
    fun leftoverKeysetsAloneAreIgnored() {
        // 10.x moved every value out but left the keysets behind.
        val aes = randomBytes(16)
        val pair = keys.rsa("$pkg.FlutterSecureStoragePluginKeyOAEP")
        put(
            "FlutterSecureKeyStorage",
            "AESVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK",
            androidBase64(wrap(pair, oaep = true, aes)),
        )
        FssReader.KEYSETS.forEach { put("FlutterSecureStorage", it, "keyset") }
        writeValues("FlutterSecureStorage", FssSource.DEFAULT_KEY_PREFIX, mapOf("k" to "v")) { gcm(aes, it) }
        assertEquals(mapOf("k" to "v"), read().values)
        assertEquals(0, esp.reads)
    }

    @Test
    fun aMixedFileIsAnError() {
        FssReader.KEYSETS.forEach { put("FlutterSecureStorage", it, "keyset") }
        put("FlutterSecureStorage", "AT2Fq8encryptedName", "AZ0encryptedValue")
        put("FlutterSecureStorage", "${FssSource.DEFAULT_KEY_PREFIX}_plain", "AAAA")
        val e = assertFailsWith<CrossvaultError> { read() }
        assertEquals("dataCorrupted", e.code)
    }

    // Delete.

    @Test
    fun deleteRemovesOnlyTheGivenValues() {
        val aes = randomBytes(16)
        val pair = keys.rsa("$pkg.FlutterSecureStoragePluginKeyOAEP")
        val wrapped = androidBase64(wrap(pair, oaep = true, aes))
        put("FlutterSecureKeyStorage", "AESVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK", wrapped)
        writeValues("FlutterSecureStorage", FssSource.DEFAULT_KEY_PREFIX, values) { gcm(aes, it) }

        reader().delete(FssSource(), listOf("token", "empty", "missing"))

        assertEquals(mapOf("ключ 🔑" to values.getValue("ключ 🔑")), read().values)
        assertEquals(wrapped, files.getValue("FlutterSecureKeyStorage").data.values.single())
        assertEquals(0, esp.reads)
    }

    @Test
    fun aFailedCommitIsAnError() {
        put("FlutterSecureStorage", "${FssSource.DEFAULT_KEY_PREFIX}_k", "AAAA")
        prefs("FlutterSecureStorage").failCommits = true
        assertFailsWith<CrossvaultError> { reader().delete(FssSource(), listOf("k")) }
    }

    @Test
    fun decodesAndroidBase64WithLineBreaks() {
        val bytes = randomBytes(200)
        val text = androidBase64(bytes)
        assertTrue(text.contains('\n'))
        assertTrue(bytes.contentEquals(FssReader.decodeBase64(text)))
    }
}

/** Software stand-ins for flutter_secure_storage's AndroidKeyStore keys. */
private class SoftwareKeys : FssKeys {
    private val rsa = HashMap<String, KeyPair>()
    private val aes = HashMap<String, ByteArray>()
    var requireAuthentication = false

    fun rsa(alias: String): KeyPair = rsa.getOrPut(alias) {
        KeyPairGenerator.getInstance("RSA").apply { initialize(2048) }.generateKeyPair()
    }

    fun aes(alias: String): ByteArray = aes.getOrPut(alias) { ByteArray(32).also { SecureRandom().nextBytes(it) } }

    override fun rsaDecrypt(alias: String, oaep: Boolean, data: ByteArray): ByteArray? {
        val pair = rsa[alias] ?: return null
        val cipher = Cipher.getInstance(if (oaep) "RSA/ECB/OAEPPadding" else "RSA/ECB/PKCS1Padding")
        if (oaep) {
            cipher.init(
                Cipher.DECRYPT_MODE,
                pair.private,
                OAEPParameterSpec("SHA-256", "MGF1", MGF1ParameterSpec.SHA1, PSource.PSpecified.DEFAULT),
            )
        } else {
            cipher.init(Cipher.DECRYPT_MODE, pair.private)
        }
        return cipher.doFinal(data)
    }

    override fun aesGcmDecrypt(alias: String, iv: ByteArray, data: ByteArray): ByteArray? {
        val key = aes[alias] ?: return null
        if (requireAuthentication) throw FssAuthenticationRequired(IllegalStateException("needs a prompt"))
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
        return cipher.doFinal(data)
    }
}

private class FakeEncryptedPrefs : FssEncryptedPrefs {
    val files = HashMap<String, MutableMap<String, String>>()
    var reads = 0

    override fun readAll(name: String): Map<String, String> {
        reads++
        return HashMap(files[name] ?: emptyMap())
    }

    override fun remove(name: String, entries: Collection<String>) {
        files[name]?.keys?.removeAll(entries.toSet())
    }
}

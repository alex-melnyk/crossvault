package io.alexmelnyk.crossvault_android

import java.security.KeyStoreException
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class KeystoreStoreTest {
    private val prefs = FakePrefs()
    private val cipher = FakeCipher()
    private var legacy = FakeLegacy()
    private var freeBytes = Long.MAX_VALUE
    private val defaults = CallOptions()
    private val reset = CallOptions(resetOnError = true)

    private fun store() = KeystoreStore(
        "s", prefs, cipher, legacy, { freeBytes }, FakePrefs(), FakeAuthKeys(), FakeAuthenticator(),
    )

    private fun fails(code: String, block: () -> Unit): CrossvaultError {
        val e = assertFailsWith<CrossvaultError> { block() }
        assertEquals(code, e.code, e.message)
        return e
    }

    @Test
    fun roundTripsValues() {
        val s = store()
        assertNull(s.get("k", defaults))
        assertFalse(s.exists("k", defaults))
        s.set("k", "v1", defaults)
        assertEquals("v1", s.get("k", defaults))
        s.set("k", "", defaults)
        assertEquals("", s.get("k", defaults))
        assertTrue(s.exists("k", defaults))
        val unicode = "значение 値 🔐 \u0000 end"
        s.set("ключ/🔑", unicode, defaults)
        assertEquals(unicode, s.get("ключ/🔑", defaults))
        val huge = "ž".repeat(512 * 1024)
        s.set("huge", huge, defaults)
        assertEquals(huge, s.get("huge", defaults))
        s.delete("k", defaults)
        assertNull(s.get("k", defaults))
        s.delete("k", defaults)
        assertEquals(1, cipher.created)
    }

    @Test
    fun storesTheDocumentedEnvelope() {
        store().set("k", "value", defaults)
        val envelope = Base64.getDecoder().decode(prefs.data["k"] as String)
        assertEquals(1, envelope[0].toInt())
        // version + IV + ciphertext (5 bytes) + tag
        assertEquals(1 + 12 + 5 + 16, envelope.size)
    }

    @Test
    fun keyIsBoundToTheValue() {
        val s = store()
        s.set("a", "secret", defaults)
        prefs.data["b"] = prefs.data["a"]
        fails(ErrorCode.DATA_CORRUPTED) { s.get("b", defaults) }
    }

    @Test
    fun corruptedValueThrowsAndKeepsTheFile() {
        val s = store()
        s.set("k", "v", defaults)
        s.set("other", "o", defaults)
        val envelope = Base64.getDecoder().decode(prefs.data["k"] as String)
        envelope[envelope.size - 1] = (envelope[envelope.size - 1] + 1).toByte()
        prefs.data["k"] = Base64.getEncoder().encodeToString(envelope)
        val before = HashMap(prefs.data)

        val e = fails(ErrorCode.DATA_CORRUPTED) { s.get("k", defaults) }
        assertEquals("javax.crypto.AEADBadTagException", e.nativeType)
        assertFalse(e.storeReset)
        assertEquals(before, prefs.data)
        assertTrue(s.exists("k", defaults))

        prefs.data["bad"] = "not base64!"
        fails(ErrorCode.DATA_CORRUPTED) { s.get("bad", defaults) }
        prefs.data["v9"] = Base64.getEncoder().encodeToString(ByteArray(40) { 9 })
        fails(ErrorCode.DATA_CORRUPTED) { s.get("v9", defaults) }
    }

    @Test
    fun resetOnErrorWipesAndStillThrows() {
        val s = store()
        s.set("k", "v", defaults)
        s.set("other", "o", defaults)
        prefs.data["k"] = "AAAA"
        val e = fails(ErrorCode.DATA_CORRUPTED) { s.get("k", reset) }
        assertTrue(e.storeReset)
        assertEquals(true, e.details()!![DetailKey.STORE_RESET])
        assertTrue(prefs.data.isEmpty())
        assertFalse(cipher.keyExists())
        s.set("k", "new", reset)
        assertEquals("new", s.get("k", reset))
    }

    @Test
    fun missingKeyWithDataIsKeyInvalidated() {
        val s = store()
        s.set("a:1", "1", defaults)
        s.set("a:2", "2", defaults)
        s.set("b:1", "3", defaults)
        cipher.deleteKey() // as after a restore from backup

        assertTrue(s.exists("a:1", defaults))
        fails(ErrorCode.KEY_INVALIDATED) { s.get("a:1", defaults) }
        fails(ErrorCode.KEY_INVALIDATED) { s.set("c", "x", defaults) }
        val e = fails(ErrorCode.KEY_INVALIDATED) { s.readAll("a:", defaults) }
        assertEquals(listOf("a:1", "a:2"), e.unreadableKeys)
        assertEquals(listOf("a:1", "a:2"), e.details()!![DetailKey.UNREADABLE_KEYS])
        assertEquals(3, prefs.data.size)

        s.deleteAll(null, defaults)
        s.set("c", "x", defaults)
        assertEquals(mapOf("c" to "x"), s.readAll(null, defaults))
    }

    @Test
    fun readAllListsUnreadableKeys() {
        val s = store()
        s.set("a:1", "1", defaults)
        s.set("a:2", "2", defaults)
        s.set("A:1", "3", defaults)
        assertEquals(mapOf("a:1" to "1", "a:2" to "2"), s.readAll("a:", defaults))
        assertEquals(3, s.readAll(null, defaults).size)

        prefs.data["a:2"] = prefs.data["A:1"]
        val e = fails(ErrorCode.DATA_CORRUPTED) { s.readAll(null, defaults) }
        assertEquals(listOf("a:2"), e.unreadableKeys)
        assertEquals(3, prefs.data.size)
    }

    @Test
    fun deleteAllWithPrefixKeepsOthers() {
        val s = store()
        s.set("a:1", "1", defaults)
        s.set("a:10", "2", defaults)
        s.set("b:1", "3", defaults)
        s.deleteAll("a:1", defaults)
        assertEquals(mapOf("b:1" to "3"), s.readAll(null, defaults))
        assertTrue(cipher.keyExists())
    }

    @Test
    fun failedCommitIsReported() {
        val s = store()
        s.set("k", "v", defaults)
        prefs.failCommits = true
        fails(ErrorCode.UNKNOWN) { s.set("k", "v2", defaults) }
        freeBytes = 10
        fails(ErrorCode.STORAGE_FULL) { s.set("k", "v2", defaults) }
        prefs.failCommits = false
        assertEquals("v", s.get("k", defaults))
    }

    @Test
    fun keystoreFailureIsNeverWiped() {
        val s = store()
        s.set("k", "v", defaults)
        cipher.failWith = KeyStoreException("binder died")
        val e = fails(ErrorCode.KEYSTORE_UNAVAILABLE) { s.get("k", reset) }
        assertFalse(e.storeReset)
        assertEquals("java.security.KeyStoreException", e.nativeType)
        fails(ErrorCode.KEYSTORE_UNAVAILABLE) { s.readAll(null, reset) }
        cipher.failWith = null
        assertEquals("v", s.get("k", defaults))
    }

    @Test
    fun storesNeverShareData() {
        val other = KeystoreStore(
            "t", FakePrefs(), FakeCipher(), FakeLegacy(), { Long.MAX_VALUE },
            FakePrefs(), FakeAuthKeys(), FakeAuthenticator(),
        )
        store().set("k", "main", defaults)
        other.set("k", "other", defaults)
        assertEquals("main", store().get("k", defaults))
        assertEquals("other", other.get("k", defaults))
    }

    // Migration

    @Test
    fun migratesEveryLegacyValueThenDeletesTheFile() {
        legacy = FakeLegacy(mapOf("a" to "1", "b" to "", "c" to "ž"))
        val s = store()
        assertEquals("1", s.get("a", defaults))
        assertNull(legacy.file)
        assertEquals(mapOf("a" to "1", "b" to "", "c" to "ž"), s.readAll(null, defaults))
        assertEquals(1, legacy.reads)
    }

    @Test
    fun migrationKeepsValuesWrittenByTheNewBackend() {
        legacy = FakeLegacy(mapOf("a" to "old", "b" to "1"))
        val s = store()
        s.set("a", "new", CallOptions(migrateFromEncryptedSharedPreferences = false))
        assertEquals("new", s.get("a", defaults))
        assertEquals("1", s.get("b", defaults))
        assertNull(legacy.file)
    }

    @Test
    fun emptyLegacyFileIsDeletedWithoutDecrypting() {
        legacy = FakeLegacy(emptyMap())
        val s = store()
        assertNull(s.get("a", defaults))
        assertNull(legacy.file)
        assertEquals(0, legacy.reads)
        assertEquals(0, cipher.created)
    }

    @Test
    fun noLegacyFileMeansNoLegacyWork() {
        store().set("a", "1", defaults)
        assertEquals(0, legacy.reads)
    }

    @Test
    fun unreadableLegacyFileThrowsAndIsKept() {
        legacy = FakeLegacy(mapOf("a" to "1"))
        legacy.readError = CrossvaultError(ErrorCode.KEY_INVALIDATED, "keyset")
        val s = store()
        fails(ErrorCode.KEY_INVALIDATED) { s.get("a", defaults) }
        fails(ErrorCode.KEY_INVALIDATED) { s.set("x", "1", defaults) }
        assertNotNull(legacy.file)
        assertTrue(prefs.data.isEmpty())

        // Opting out ignores the file.
        assertNull(s.get("a", CallOptions(migrateFromEncryptedSharedPreferences = false)))

        // resetOnError deletes it and reports the reset.
        val e = fails(ErrorCode.KEY_INVALIDATED) { s.get("a", reset) }
        assertTrue(e.storeReset)
        assertNull(legacy.file)
        assertNull(s.get("a", defaults))
    }

    @Test
    fun deleteAllRemovesTheLegacyFile() {
        legacy = FakeLegacy(mapOf("a" to "1"))
        legacy.readError = CrossvaultError(ErrorCode.KEY_INVALIDATED, "keyset")
        val s = store()
        s.deleteAll(null, defaults)
        assertNull(legacy.file)
        s.set("a", "2", defaults)
        assertEquals("2", s.get("a", defaults))
    }

    @Test
    fun failedMigrationWriteKeepsTheLegacyFile() {
        legacy = FakeLegacy(mapOf("a" to "1"))
        val s = store()
        prefs.failCommits = true
        fails(ErrorCode.UNKNOWN) { s.get("a", defaults) }
        assertNotNull(legacy.file)
        prefs.failCommits = false
        assertEquals("1", s.get("a", defaults))
        assertNull(legacy.file)
    }

    @Test
    fun errorDetailsUseTheContractKeys() {
        val e = CrossvaultError(
            ErrorCode.DATA_CORRUPTED,
            "m",
            nativeType = "x.Y",
            unreadableKeys = listOf("k"),
        ).withStoreReset()
        assertEquals(
            mapOf("nativeType" to "x.Y", "unreadableKeys" to listOf("k"), "storeReset" to true),
            e.details(),
        )
        assertNull(CrossvaultError(ErrorCode.UNKNOWN, "m").details())
        assertContentEquals(byteArrayOf(1), byteArrayOf(KeystoreStore.FORMAT_VERSION))
    }
}

package io.alexmelnyk.crossvault_android

import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ProtectedValuesTest {
    private val prefs = FakePrefs()
    private val authPrefs = FakePrefs()
    private val cipher = FakeCipher()
    private val authKeys = FakeAuthKeys()
    private val authenticator = FakeAuthenticator()
    private val texts = PromptTexts(title = "T", subtitle = "S", reason = "R", cancel = "C")
    private val plain = CallOptions()
    private val reading = CallOptions(prompt = texts)
    private val either = CallOptions(requirement = AuthLevel.BIOMETRIC_OR_DEVICE_CREDENTIAL, prompt = texts)
    private val biometric = CallOptions(requirement = AuthLevel.BIOMETRIC_ONLY, prompt = texts)

    private fun store() = KeystoreStore(
        "s", prefs, cipher, FakeLegacy(), { Long.MAX_VALUE }, authPrefs, authKeys, authenticator,
    )

    private fun fails(code: String, block: () -> Unit): CrossvaultError {
        val e = assertFailsWith<CrossvaultError> { block() }
        assertEquals(code, e.code, e.message)
        return e
    }

    private fun envelope(key: String) = Base64.getDecoder().decode(prefs.data[key] as String)

    @Test
    fun protectedWriteAndReadPromptOnceEach() {
        val s = store()
        s.set("token", "secret", biometric)
        assertEquals(1, authenticator.prompts.size)
        assertEquals(AuthLevel.BIOMETRIC_ONLY to texts, authenticator.prompts.single())
        assertEquals(1, authKeys.created)

        assertTrue(s.exists("token", plain))
        assertEquals(1, authenticator.prompts.size)
        assertEquals("secret", s.get("token", reading))
        assertEquals(2, authenticator.prompts.size)

        // A second protected write reuses the data key: one prompt, no new key.
        s.set("token2", "", biometric)
        assertEquals(3, authenticator.prompts.size)
        assertEquals(1, authKeys.created)
        assertEquals("", s.get("token2", reading))
    }

    @Test
    fun plainValuesNeverPrompt() {
        val s = store()
        s.set("a", "1", plain)
        s.set("p", "2", either)
        authenticator.prompts.clear()
        assertEquals("1", s.get("a", reading))
        assertEquals(mapOf("a" to "1"), s.readAll("a", reading))
        s.delete("p", plain)
        s.deleteAll("x", plain)
        assertTrue(authenticator.prompts.isEmpty())
        assertNull(s.get("p", reading))
    }

    @Test
    fun readAllPromptsOncePerLevel() {
        val s = store()
        s.set("plain", "0", plain)
        s.set("e1", "1", either)
        s.set("e2", "2", either)
        s.set("b1", "3", biometric)
        authenticator.prompts.clear()
        assertEquals(
            mapOf("plain" to "0", "e1" to "1", "e2" to "2", "b1" to "3"),
            s.readAll(null, reading),
        )
        assertEquals(
            setOf(AuthLevel.BIOMETRIC_OR_DEVICE_CREDENTIAL, AuthLevel.BIOMETRIC_ONLY),
            authenticator.prompts.map { it.first }.toSet(),
        )
        assertEquals(2, authenticator.prompts.size)
    }

    @Test
    fun cancelledPromptFailsTheCallAndKeepsTheData() {
        val s = store()
        s.set("plain", "0", plain)
        s.set("k", "v", either)
        authenticator.promptError = CrossvaultError(ErrorCode.AUTH_FAILED, "cancelled")
        fails(ErrorCode.AUTH_FAILED) { s.get("k", reading) }
        fails(ErrorCode.AUTH_FAILED) { s.readAll(null, reading) }
        fails(ErrorCode.AUTH_FAILED) { s.set("k", "new", either) }
        fails(ErrorCode.AUTH_FAILED) { s.set("other", "new", either) }
        assertFalse(s.exists("other", plain))
        authenticator.promptError = null
        assertEquals("v", s.get("k", reading))
    }

    @Test
    fun unavailableAuthenticationStoresNothingAndNeverPrompts() {
        val s = store()
        authenticator.checkError = CrossvaultError(ErrorCode.KEYSTORE_UNAVAILABLE, "not enrolled")
        fails(ErrorCode.KEYSTORE_UNAVAILABLE) { s.set("k", "v", biometric) }
        authenticator.checkError = CrossvaultError(ErrorCode.UNSUPPORTED, "not a FragmentActivity")
        fails(ErrorCode.UNSUPPORTED) { s.set("k", "v", either) }
        assertFalse(s.exists("k", plain))
        assertTrue(authenticator.prompts.isEmpty())
        assertEquals(0, authKeys.created)
    }

    @Test
    fun invalidatedKeyIsReportedWithoutAPrompt() {
        val s = store()
        s.set("plain", "0", plain)
        s.set("b", "1", biometric)
        s.set("e", "2", either)
        authKeys.invalidated.add(AuthLevel.BIOMETRIC_ONLY)
        authenticator.prompts.clear()

        fails(ErrorCode.KEY_INVALIDATED) { s.get("b", reading) }
        assertTrue(authenticator.prompts.isEmpty())
        val e = fails(ErrorCode.KEY_INVALIDATED) { s.readAll(null, reading) }
        assertEquals(listOf("b"), e.unreadableKeys)
        assertFalse(e.storeReset)
        // The other level and plain values still work.
        assertEquals("2", s.get("e", reading))
        assertEquals("0", s.get("plain", reading))
        assertTrue(s.exists("b", plain))
    }

    @Test
    fun aWriteAfterInvalidationStartsANewKey() {
        val s = store()
        s.set("old", "1", biometric)
        authKeys.invalidated.add(AuthLevel.BIOMETRIC_ONLY)
        s.set("new", "2", biometric)
        assertEquals(2, authKeys.created)
        assertEquals("2", s.get("new", reading))
        authenticator.prompts.clear()
        // The old value was sealed under the replaced data key.
        fails(ErrorCode.KEY_INVALIDATED) { s.get("old", reading) }
        assertTrue(authenticator.prompts.isEmpty())
        val e = fails(ErrorCode.KEY_INVALIDATED) { s.readAll(null, reading) }
        assertEquals(listOf("old"), e.unreadableKeys)
        s.delete("old", plain)
        assertEquals(mapOf("new" to "2"), s.readAll(null, reading))
    }

    @Test
    fun missingAuthKeyIsInvalidated() {
        val s = store()
        s.set("k", "v", either)
        authKeys.keys.clear()
        fails(ErrorCode.KEY_INVALIDATED) { s.get("k", reading) }
        authPrefs.data.clear()
        fails(ErrorCode.KEY_INVALIDATED) { s.get("k", reading) }
    }

    @Test
    fun resetOnErrorWipesOnlyTheInvalidatedLevel() {
        val s = store()
        s.set("plain", "0", plain)
        s.set("b", "1", biometric)
        s.set("e", "2", either)
        authKeys.invalidated.add(AuthLevel.BIOMETRIC_ONLY)
        val e = fails(ErrorCode.KEY_INVALIDATED) {
            s.get("b", CallOptions(resetOnError = true, prompt = texts))
        }
        assertTrue(e.storeReset)
        assertFalse(s.exists("b", plain))
        assertFalse(authKeys.exists(AuthLevel.BIOMETRIC_ONLY))
        assertNull(authPrefs.data[AuthLevel.BIOMETRIC_ONLY.wireName])
        assertEquals("0", s.get("plain", reading))
        assertEquals("2", s.get("e", reading))
        // The level starts over on the next write.
        s.set("b", "3", biometric)
        assertEquals("3", s.get("b", reading))
    }

    @Test
    fun plainWriteReplacesAProtectedValue() {
        val s = store()
        s.set("k", "protected", biometric)
        s.set("k", "plain", plain)
        authenticator.prompts.clear()
        assertEquals("plain", s.get("k", reading))
        assertTrue(authenticator.prompts.isEmpty())
        assertEquals(1, envelope("k")[0].toInt())
    }

    @Test
    fun storesTheDocumentedEnvelopes() {
        val s = store()
        s.set("k", "value", biometric)
        s.set("e", "value", either)
        val b = envelope("k")
        assertEquals(3, b[0].toInt())
        assertEquals(2, envelope("e")[0].toInt())
        // level + key id + IV + ciphertext (5 bytes) + tag
        assertEquals(1 + 4 + 12 + 5 + 16, b.size)
        val wrapped = Base64.getDecoder().decode(authPrefs.data["biometricOnly"] as String)
        assertEquals(1, wrapped[0].toInt())
        assertEquals(1 + 4 + 12 + 32 + 16, wrapped.size)
        assertContentEquals(wrapped.copyOfRange(1, 5), b.copyOfRange(1, 5))
        assertTrue(authPrefs.data.containsKey("biometricOrDeviceCredential"))
    }

    @Test
    fun protectedValuesAreBoundToTheirKeyAndLevel() {
        val s = store()
        s.set("a", "secret", biometric)
        prefs.data["b"] = prefs.data["a"]
        fails(ErrorCode.DATA_CORRUPTED) { s.get("b", reading) }
        val tampered = envelope("a")
        tampered[tampered.size - 1] = (tampered[tampered.size - 1] + 1).toByte()
        prefs.data["a"] = Base64.getEncoder().encodeToString(tampered)
        fails(ErrorCode.DATA_CORRUPTED) { s.get("a", reading) }
    }

    @Test
    fun onlyProtectedEntriesDoNotNeedThePlainKey() {
        val s = store()
        s.set("p", "1", either)
        assertFalse(cipher.keyExists())
        s.set("a", "2", plain)
        assertEquals("2", s.get("a", reading))
        assertEquals("1", s.get("p", reading))
    }

    @Test
    fun deleteAllRemovesTheAuthKeys() {
        val s = store()
        s.set("b", "1", biometric)
        s.set("e", "2", either)
        s.deleteAll(null, plain)
        assertTrue(authKeys.keys.isEmpty())
        assertTrue(authPrefs.data.isEmpty())
        assertTrue(prefs.data.isEmpty())
        s.deleteAll("x", plain)
    }

    @Test
    fun authLevelWireNames() {
        assertNull(AuthLevel.fromWire(null))
        assertNull(AuthLevel.fromWire("none"))
        assertEquals(AuthLevel.BIOMETRIC_ONLY, AuthLevel.fromWire("biometricOnly"))
        assertEquals(
            AuthLevel.BIOMETRIC_OR_DEVICE_CREDENTIAL,
            AuthLevel.fromWire("biometricOrDeviceCredential"),
        )
        fails(ErrorCode.INVALID_ARGUMENT) { AuthLevel.fromWire("faceId") }
        assertNull(AuthLevel.ofEnvelope(1))
    }

    @Test
    fun promptErrorsMapToContractCodes() {
        for (code in listOf(
            PromptErrors.ERROR_USER_CANCELED,
            PromptErrors.ERROR_NEGATIVE_BUTTON,
            PromptErrors.ERROR_CANCELED,
            PromptErrors.ERROR_LOCKOUT,
            PromptErrors.ERROR_LOCKOUT_PERMANENT,
            PromptErrors.ERROR_TIMEOUT,
            PromptErrors.ERROR_UNABLE_TO_PROCESS,
            PromptErrors.ERROR_VENDOR,
        )) {
            assertEquals(ErrorCode.AUTH_FAILED, PromptErrors.map(code, "x").code, "code $code")
        }
        for (code in listOf(
            PromptErrors.ERROR_HW_UNAVAILABLE,
            PromptErrors.ERROR_NO_SPACE,
            PromptErrors.ERROR_NO_BIOMETRICS,
            PromptErrors.ERROR_HW_NOT_PRESENT,
            PromptErrors.ERROR_NO_DEVICE_CREDENTIAL,
            PromptErrors.ERROR_SECURITY_UPDATE_REQUIRED,
        )) {
            assertEquals(ErrorCode.KEYSTORE_UNAVAILABLE, PromptErrors.map(code, null).code, "code $code")
        }
        assertEquals(
            ErrorCode.KEYSTORE_UNAVAILABLE,
            PromptErrors.unavailable(11, AuthLevel.BIOMETRIC_ONLY).code,
        )
    }

    @Test
    fun authenticatorsFollowTheApiLevel() {
        val strong = PromptErrors.BIOMETRIC_STRONG_FLAG
        val credential = PromptErrors.DEVICE_CREDENTIAL_FLAG
        assertEquals(strong, PromptErrors.authenticators(AuthLevel.BIOMETRIC_ONLY, 34))
        assertEquals(strong or credential, PromptErrors.authenticators(AuthLevel.BIOMETRIC_OR_DEVICE_CREDENTIAL, 30))
        // API 24-29 cannot unlock a CryptoObject with the device credential.
        assertEquals(strong, PromptErrors.authenticators(AuthLevel.BIOMETRIC_OR_DEVICE_CREDENTIAL, 29))
    }

    @Test
    fun availabilityFromCanAuthenticate() {
        assertEquals(Availability.BIOMETRIC, PromptErrors.availability(0, 0))
        assertEquals(Availability.BIOMETRIC, PromptErrors.availability(0, null))
        assertEquals(Availability.DEVICE_CREDENTIAL, PromptErrors.availability(11, 0))
        assertEquals(Availability.NONE, PromptErrors.availability(11, null))
        assertEquals(Availability.NONE, PromptErrors.availability(12, 14))
    }

    @Test
    fun unrecoverableKeyMapsToKeyInvalidated() {
        assertEquals(
            ErrorCode.KEY_INVALIDATED,
            ErrorMapper.map(java.security.UnrecoverableKeyException("x"), "t").code,
        )
    }
}

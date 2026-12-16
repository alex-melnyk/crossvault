package io.alexmelnyk.crossvault_android.fss

import android.content.Context
import io.alexmelnyk.crossvault_android.CallOptions
import io.alexmelnyk.crossvault_android.legacy.EncryptedPrefsLegacy
import java.security.KeyStore
import java.security.PrivateKey
import java.security.spec.MGF1ParameterSpec
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.OAEPParameterSpec
import javax.crypto.spec.PSource

/** flutter_secure_storage's keys in AndroidKeyStore. */
internal class AndroidFssKeys : FssKeys {
    private val keyStore: KeyStore by lazy {
        KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
    }

    override fun rsaDecrypt(alias: String, oaep: Boolean, data: ByteArray): ByteArray? {
        if (!keyStore.containsAlias(alias)) return null
        val key = keyStore.getKey(alias, null) as? PrivateKey ?: return null
        val cipher = rsaCipher(if (oaep) "RSA/ECB/OAEPPadding" else "RSA/ECB/PKCS1Padding")
        if (oaep) {
            cipher.init(
                Cipher.DECRYPT_MODE,
                key,
                OAEPParameterSpec("SHA-256", "MGF1", MGF1ParameterSpec.SHA1, PSource.PSpecified.DEFAULT),
            )
        } else {
            cipher.init(Cipher.DECRYPT_MODE, key)
        }
        return cipher.doFinal(data)
    }

    override fun aesGcmDecrypt(alias: String, iv: ByteArray, data: ByteArray): ByteArray? {
        if (!keyStore.containsAlias(alias)) return null
        val key = keyStore.getKey(alias, null) as? SecretKey ?: return null
        try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
            return cipher.doFinal(data)
        } catch (e: Exception) {
            val needsUser = generateSequence<Throwable>(e) { it.cause }.any {
                it.javaClass.name == USER_NOT_AUTHENTICATED
            }
            if (needsUser) throw FssAuthenticationRequired(e)
            throw e
        }
    }

    /**
     * The provider flutter_secure_storage uses for its Keystore RSA keys,
     * or the default selection when the device has no such provider.
     */
    private fun rsaCipher(transformation: String): Cipher = try {
        Cipher.getInstance(transformation, "AndroidKeyStoreBCWorkaround")
    } catch (_: Exception) {
        Cipher.getInstance(transformation)
    }

    private companion object {
        const val ANDROID_KEYSTORE = "AndroidKeyStore"
        const val USER_NOT_AUTHENTICATED = "android.security.keystore.UserNotAuthenticatedException"
    }
}

/**
 * flutter_secure_storage 9.x EncryptedSharedPreferences files, through the
 * same Jetpack Security reader crossvault uses for its own 1.x files.
 */
internal class AndroidFssEncryptedPrefs(private val context: Context) : FssEncryptedPrefs {
    override fun readAll(name: String): Map<String, String> =
        EncryptedPrefsLegacy(context, name).readAll()

    override fun remove(name: String, entries: Collection<String>) {
        val file = EncryptedPrefsLegacy(context, name)
        entries.forEach { file.delete(it, CallOptions()) }
    }
}

package io.alexmelnyk.crossvault_android

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** The result of one encryption: the IV and `ciphertext ‖ tag`. */
internal class Sealed(val iv: ByteArray, val ciphertext: ByteArray)

/**
 * AES-GCM with one key per store. Implementations throw the raw native
 * exceptions; [KeystoreStore] maps them with [ErrorMapper].
 */
internal interface ValueCipher {
    fun keyExists(): Boolean
    fun createKey()
    fun deleteKey()
    fun encrypt(plaintext: ByteArray, aad: ByteArray): Sealed
    fun decrypt(iv: ByteArray, ciphertext: ByteArray, aad: ByteArray): ByteArray
}

/**
 * AES-256-GCM key in AndroidKeyStore, StrongBox-backed when the device has
 * StrongBox, otherwise TEE (or software on devices without either).
 */
internal class KeystoreCipher(
    private val alias: String,
    private val strongBoxAvailable: Boolean,
) : ValueCipher {

    private val keyStore: KeyStore by lazy {
        KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
    }

    override fun keyExists(): Boolean = keyStore.containsAlias(alias)

    override fun createKey() {
        if (strongBoxAvailable && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try {
                generate(strongBox = true)
                return
            } catch (e: Exception) {
                // StrongBoxUnavailableException or a ProviderException from a
                // StrongBox that cannot hold AES-256: fall back to the TEE.
                deleteKeyQuietly()
            }
        }
        generate(strongBox = false)
    }

    private fun generate(strongBox: Boolean) {
        val builder = KeyGenParameterSpec.Builder(
            alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .setUserAuthenticationRequired(false)
        if (strongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            builder.setIsStrongBoxBacked(true)
        }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(builder.build())
        generator.generateKey()
    }

    override fun deleteKey() {
        if (keyStore.containsAlias(alias)) keyStore.deleteEntry(alias)
    }

    private fun deleteKeyQuietly() {
        try {
            deleteKey()
        } catch (_: Exception) {
        }
    }

    private fun key(): SecretKey {
        return keyStore.getKey(alias, null) as? SecretKey
            ?: throw CrossvaultError(
                ErrorCode.KEY_INVALIDATED,
                "The Keystore key $alias is missing.",
            )
    }

    override fun encrypt(plaintext: ByteArray, aad: ByteArray): Sealed {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key())
        cipher.updateAAD(aad)
        val ciphertext = cipher.doFinal(plaintext)
        return Sealed(cipher.iv, ciphertext)
    }

    override fun decrypt(iv: ByteArray, ciphertext: ByteArray, aad: ByteArray): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(TAG_BITS, iv))
        cipher.updateAAD(aad)
        return cipher.doFinal(ciphertext)
    }

    companion object {
        const val ANDROID_KEYSTORE = "AndroidKeyStore"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val TAG_BITS = 128

        fun aliasFor(storeName: String) = "crossvault:$storeName"
    }
}

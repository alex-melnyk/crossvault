package io.alexmelnyk.crossvault_android

import android.content.SharedPreferences
import java.security.KeyStoreException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** In-memory SharedPreferences with a switch to make commit() fail. */
internal class FakePrefs : SharedPreferences {
    val data = LinkedHashMap<String, Any?>()
    var failCommits = false
    var commits = 0

    override fun getAll(): MutableMap<String, *> = LinkedHashMap(data)
    override fun getString(key: String, defValue: String?): String? =
        if (data.containsKey(key)) data[key] as String? else defValue
    override fun getStringSet(key: String, defValues: MutableSet<String>?): MutableSet<String>? =
        throw UnsupportedOperationException()
    override fun getInt(key: String, defValue: Int): Int = throw UnsupportedOperationException()
    override fun getLong(key: String, defValue: Long): Long = throw UnsupportedOperationException()
    override fun getFloat(key: String, defValue: Float): Float = throw UnsupportedOperationException()
    override fun getBoolean(key: String, defValue: Boolean): Boolean =
        throw UnsupportedOperationException()
    override fun contains(key: String): Boolean = data.containsKey(key)
    override fun registerOnSharedPreferenceChangeListener(
        listener: SharedPreferences.OnSharedPreferenceChangeListener?,
    ) = Unit
    override fun unregisterOnSharedPreferenceChangeListener(
        listener: SharedPreferences.OnSharedPreferenceChangeListener?,
    ) = Unit

    override fun edit(): SharedPreferences.Editor = Editor()

    inner class Editor : SharedPreferences.Editor {
        private val puts = LinkedHashMap<String, Any?>()
        private val removes = LinkedHashSet<String>()
        private var clear = false

        override fun putString(key: String, value: String?) = apply { puts[key] = value }
        override fun putStringSet(key: String, values: MutableSet<String>?) = apply { puts[key] = values }
        override fun putInt(key: String, value: Int) = apply { puts[key] = value }
        override fun putLong(key: String, value: Long) = apply { puts[key] = value }
        override fun putFloat(key: String, value: Float) = apply { puts[key] = value }
        override fun putBoolean(key: String, value: Boolean) = apply { puts[key] = value }
        override fun remove(key: String) = apply { removes.add(key) }
        override fun clear() = apply { clear = true }
        override fun apply() {
            commit()
        }

        override fun commit(): Boolean {
            if (failCommits) return false
            commits++
            if (clear) data.clear()
            removes.forEach { data.remove(it) }
            data.putAll(puts)
            return true
        }
    }
}

/** Software AES-256-GCM with the same contract as [KeystoreCipher]. */
internal class FakeCipher : ValueCipher {
    var key: SecretKey? = null
    var failWith: Exception? = null
    var created = 0

    override fun keyExists() = key != null

    override fun createKey() {
        failWith?.let { throw it }
        created++
        key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
    }

    override fun deleteKey() {
        key = null
    }

    private fun requireKey(): SecretKey {
        failWith?.let { throw it }
        return key ?: throw KeyStoreException("no key")
    }

    override fun encrypt(plaintext: ByteArray, aad: ByteArray): Sealed {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, requireKey())
        cipher.updateAAD(aad)
        val ct = cipher.doFinal(plaintext)
        return Sealed(cipher.iv, ct)
    }

    override fun decrypt(iv: ByteArray, ciphertext: ByteArray, aad: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, requireKey(), GCMParameterSpec(128, iv))
        cipher.updateAAD(aad)
        return cipher.doFinal(ciphertext)
    }
}

/** A 1.x file with plain entries, or one that cannot be decrypted. */
internal class FakeLegacy(entries: Map<String, String>? = null) : LegacySource {
    var file: MutableMap<String, String>? = entries?.toMutableMap()
    var readError: CrossvaultError? = null
    var reads = 0

    override fun fileExists() = file != null
    override fun hasEntries() = file?.isNotEmpty() == true
    override fun readAll(): Map<String, String> {
        reads++
        readError?.let { throw it }
        return HashMap(file ?: emptyMap())
    }

    override fun deleteFile() {
        file = null
    }
}

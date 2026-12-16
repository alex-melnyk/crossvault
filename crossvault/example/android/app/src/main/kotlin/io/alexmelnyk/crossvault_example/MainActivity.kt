package io.alexmelnyk.crossvault_example

import android.content.Context
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import android.util.Base64

// A FlutterFragmentActivity: crossvault shows its BiometricPrompt (values
// saved with requireAuthentication) on a FragmentActivity.
class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, TEST_CHANNEL)
            .setMethodCallHandler { call, result ->
                try {
                    val name = call.argument<String>("name")!!
                    result.success(handle(call.method, name, call))
                } catch (e: Exception) {
                    result.error("hook", e.toString(), null)
                }
            }
    }

    /**
     * Hooks for the Android integration tests
     * (integration_test/android_test.dart). They touch the store files the
     * way an upgrade from 1.x, a restore from backup or a damaged file would.
     * The layout is in crossvault/STORAGE_LAYOUT.md.
     */
    private fun handle(method: String, name: String, call: io.flutter.plugin.common.MethodCall): Any? {
        val dataPrefs = getSharedPreferences("${name}_v2", Context.MODE_PRIVATE)
        return when (method) {
            // Writes entries the way crossvault 1.x did.
            "writeLegacy" -> {
                val values = call.argument<Map<String, String>>("values")!!
                val editor = legacyPrefs(name).edit()
                values.forEach { (k, v) -> editor.putString(k, v) }
                check(editor.commit())
                null
            }
            "legacyFileExists" -> legacyFile(name).exists()
            "dataKeys" -> ArrayList(dataPrefs.all.keys)
            "keyExists" -> keyStore().containsAlias("crossvault:$name")
            "deleteKey" -> {
                keyStore().deleteEntry("crossvault:$name")
                null
            }
            // Flips one byte of the GCM tag of a stored value.
            "corruptValue" -> {
                val key = call.argument<String>("key")!!
                val bytes = Base64.decode(dataPrefs.getString(key, null)!!, Base64.NO_WRAP)
                bytes[bytes.size - 1] = (bytes[bytes.size - 1].toInt() xor 1).toByte()
                check(dataPrefs.edit().putString(key, Base64.encodeToString(bytes, Base64.NO_WRAP)).commit())
                null
            }
            else -> throw IllegalArgumentException("Unknown hook $method")
        }
    }

    private fun legacyFile(name: String) = File(File(dataDir, "shared_prefs"), "$name.xml")

    private fun legacyPrefs(name: String) = EncryptedSharedPreferences.create(
        this,
        name,
        MasterKey.Builder(this).setKeyScheme(MasterKey.KeyScheme.AES256_GCM).build(),
        EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
        EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
    )

    private fun keyStore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    companion object {
        const val TEST_CHANNEL = "crossvault_example/test_hooks"
    }
}

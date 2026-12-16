package io.alexmelnyk.crossvault_android

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import io.alexmelnyk.crossvault_android.legacy.EncryptedPrefsLegacy
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * One [StoreHolder] per `sharedPreferencesName` for the whole process, so
 * every engine and isolate shares the same stores and the same thread.
 */
internal object StoreRegistry {
    private val holders = HashMap<String, StoreHolder>()

    fun get(context: Context, name: String): StoreHolder = synchronized(holders) {
        holders.getOrPut(name) { StoreHolder(context.applicationContext, name) }
    }
}

/**
 * The stores of one `sharedPreferencesName`. All their work runs on
 * [executor], one operation at a time, never on the main thread.
 */
internal class StoreHolder(private val context: Context, val name: String) {

    val executor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "crossvault-$name").apply { isDaemon = true }
    }

    private val legacy: EncryptedPrefsLegacy by lazy(LazyThreadSafetyMode.NONE) {
        EncryptedPrefsLegacy(context, name)
    }

    private val keystore: KeystoreStore by lazy(LazyThreadSafetyMode.NONE) {
        KeystoreStore(
            name = name,
            prefs = context.getSharedPreferences(KeystoreStore.dataFileName(name), Context.MODE_PRIVATE),
            cipher = KeystoreCipher(KeystoreCipher.aliasFor(name), hasStrongBox(context)),
            legacy = legacy,
            freeBytes = { context.dataDir.usableSpace },
            authPrefs = context.getSharedPreferences(KeystoreStore.authFileName(name), Context.MODE_PRIVATE),
            authKeys = KeystoreAuthKeys(name),
            authenticator = BiometricAuthenticator(context),
        )
    }

    /** Call on [executor] only. */
    fun store(backend: String): Store = when (backend) {
        BACKEND_KEYSTORE -> keystore
        BACKEND_ENCRYPTED_SHARED_PREFERENCES -> legacy
        else -> throw CrossvaultError.invalidArgument("Unknown Android backend \"$backend\".")
    }

    companion object {
        const val BACKEND_KEYSTORE = "keystore"
        const val BACKEND_ENCRYPTED_SHARED_PREFERENCES = "encryptedSharedPreferences"

        private fun hasStrongBox(context: Context): Boolean =
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                context.packageManager.hasSystemFeature(PackageManager.FEATURE_STRONGBOX_KEYSTORE)
    }
}

package io.alexmelnyk.crossvault_android

import android.app.Activity
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_STRONG
import androidx.biometric.BiometricManager.Authenticators.DEVICE_CREDENTIAL
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import java.lang.ref.WeakReference
import java.security.KeyStore
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Shows the system prompt that unlocks one cipher operation.
 *
 * [authenticate] blocks the calling thread (a store's executor, never the
 * main thread) until the user answers.
 */
internal interface Authenticator {
    /**
     * Throws `unsupported` when no prompt can be shown in this app (the
     * activity is not a FragmentActivity), `authFailed` when none can be
     * shown now (no activity), `keystoreUnavailable` when the device cannot
     * meet [level]. Never prompts.
     */
    fun check(level: AuthLevel)

    /** Returns [cipher] once the user authenticated. */
    fun authenticate(cipher: Cipher, level: AuthLevel, texts: PromptTexts): Cipher
}

/**
 * The Keystore keys that wrap the data key of each protection level of a
 * store. Implementations throw the raw native exceptions.
 */
internal interface AuthKeys {
    fun exists(level: AuthLevel): Boolean
    fun create(level: AuthLevel)
    fun delete(level: AuthLevel)

    /** A cipher initialized for wrapping, not yet authenticated. */
    fun wrapCipher(level: AuthLevel): Cipher

    /** A cipher initialized for unwrapping, not yet authenticated. */
    fun unwrapCipher(level: AuthLevel, iv: ByteArray): Cipher
}

/** `AuthenticationAvailability` wire names. */
internal object Availability {
    const val NONE = "none"
    const val DEVICE_CREDENTIAL = "deviceCredential"
    const val BIOMETRIC = "biometric"
}

/** Maps BiometricPrompt and BiometricManager results to contract errors. */
internal object PromptErrors {
    // BiometricPrompt.ERROR_* values (androidx.biometric), as literals so
    // that this mapping is testable on the JVM.
    const val ERROR_HW_UNAVAILABLE = 1
    const val ERROR_UNABLE_TO_PROCESS = 2
    const val ERROR_TIMEOUT = 3
    const val ERROR_NO_SPACE = 4
    const val ERROR_CANCELED = 5
    const val ERROR_LOCKOUT = 7
    const val ERROR_VENDOR = 8
    const val ERROR_LOCKOUT_PERMANENT = 9
    const val ERROR_USER_CANCELED = 10
    const val ERROR_NO_BIOMETRICS = 11
    const val ERROR_HW_NOT_PRESENT = 12
    const val ERROR_NEGATIVE_BUTTON = 13
    const val ERROR_NO_DEVICE_CREDENTIAL = 14
    const val ERROR_SECURITY_UPDATE_REQUIRED = 15

    // BiometricManager.BIOMETRIC_* results.
    const val BIOMETRIC_SUCCESS = 0

    private val UNAVAILABLE = setOf(
        ERROR_HW_UNAVAILABLE,
        ERROR_NO_SPACE,
        ERROR_NO_BIOMETRICS,
        ERROR_HW_NOT_PRESENT,
        ERROR_NO_DEVICE_CREDENTIAL,
        ERROR_SECURITY_UPDATE_REQUIRED,
    )

    /** An error reported by `onAuthenticationError`. */
    fun map(code: Int, message: CharSequence?): CrossvaultError {
        val text = "Authentication failed: ${message ?: "error $code"} (BiometricPrompt error $code)."
        return CrossvaultError(
            if (code in UNAVAILABLE) ErrorCode.KEYSTORE_UNAVAILABLE else ErrorCode.AUTH_FAILED,
            text,
            nativeType = "androidx.biometric.BiometricPrompt",
        )
    }

    /** A `canAuthenticate` result other than success, for a write or read. */
    fun unavailable(status: Int, level: AuthLevel): CrossvaultError = CrossvaultError(
        ErrorCode.KEYSTORE_UNAVAILABLE,
        "requireAuthentication ${level.wireName} is not available on this device " +
            "(BiometricManager.canAuthenticate returned $status): no screen lock or no enrolled " +
            "Class 3 biometric.",
        nativeType = "androidx.biometric.BiometricManager",
    )

    /** The `Authenticators` flags a prompt and a key use for [level]. */
    fun authenticators(level: AuthLevel, sdk: Int): Int =
        if (level == AuthLevel.BIOMETRIC_OR_DEVICE_CREDENTIAL && sdk >= Build.VERSION_CODES.R) {
            BIOMETRIC_STRONG_FLAG or DEVICE_CREDENTIAL_FLAG
        } else {
            BIOMETRIC_STRONG_FLAG
        }

    /** The availability answer for two `canAuthenticate` results. */
    fun availability(biometricStatus: Int, credentialStatus: Int?): String = when {
        biometricStatus == BIOMETRIC_SUCCESS -> Availability.BIOMETRIC
        credentialStatus == BIOMETRIC_SUCCESS -> Availability.DEVICE_CREDENTIAL
        else -> Availability.NONE
    }

    // BiometricManager.Authenticators values.
    const val BIOMETRIC_STRONG_FLAG = 0x000F
    const val DEVICE_CREDENTIAL_FLAG = 0x8000
}

/**
 * The activity of the most recently attached engine, for the prompt. Shared
 * by every engine in the process, like the stores.
 */
internal object ActivityHolder {
    @Volatile
    private var current: WeakReference<Activity>? = null

    var activity: Activity?
        get() = current?.get()
        set(value) {
            current = value?.let { WeakReference(it) }
        }

    /** Clears the activity if it is still [activity]. */
    fun clear(activity: Activity?) {
        if (this.activity === activity) this.activity = null
    }
}

/**
 * [Authenticator] with androidx BiometricPrompt and a CryptoObject.
 *
 * Needs the host activity to be a FragmentActivity (FlutterFragmentActivity).
 */
internal class BiometricAuthenticator(private val context: Context) : Authenticator {
    private val main = Handler(Looper.getMainLooper())

    override fun check(level: AuthLevel) {
        fragmentActivity()
        val status = BiometricManager.from(context)
            .canAuthenticate(PromptErrors.authenticators(level, Build.VERSION.SDK_INT))
        if (status != BiometricManager.BIOMETRIC_SUCCESS) {
            throw PromptErrors.unavailable(status, level)
        }
    }

    fun availability(): String {
        val manager = BiometricManager.from(context)
        val biometric = manager.canAuthenticate(BIOMETRIC_STRONG)
        // A device credential can unlock a CryptoObject from API 30 only.
        val credential = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            manager.canAuthenticate(DEVICE_CREDENTIAL)
        } else {
            null
        }
        return PromptErrors.availability(biometric, credential)
    }

    private fun fragmentActivity(): FragmentActivity {
        val activity = ActivityHolder.activity
            ?: throw CrossvaultError(
                ErrorCode.AUTH_FAILED,
                "No activity is in the foreground to show the authentication prompt. " +
                    "Retry when the app is visible.",
            )
        return activity as? FragmentActivity
            ?: throw CrossvaultError(
                ErrorCode.UNSUPPORTED,
                "requireAuthentication needs a FragmentActivity to show BiometricPrompt, but " +
                    "${activity.javaClass.name} is not one. Make MainActivity extend " +
                    "io.flutter.embedding.android.FlutterFragmentActivity.",
            )
    }

    override fun authenticate(cipher: Cipher, level: AuthLevel, texts: PromptTexts): Cipher {
        check(level)
        val activity = fragmentActivity()
        val done = CountDownLatch(1)
        var unlocked: Cipher? = null
        var failure: CrossvaultError? = null
        main.post {
            try {
                val callback = object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                        unlocked = result.cryptoObject?.cipher
                        if (unlocked == null) {
                            failure = CrossvaultError(ErrorCode.AUTH_FAILED, "BiometricPrompt returned no cipher.")
                        }
                        done.countDown()
                    }

                    override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                        failure = PromptErrors.map(errorCode, errString)
                        done.countDown()
                    }
                }
                val authenticators = PromptErrors.authenticators(level, Build.VERSION.SDK_INT)
                val info = BiometricPrompt.PromptInfo.Builder()
                    .setTitle(texts.title)
                    .setSubtitle(texts.subtitle)
                    .setDescription(texts.reason)
                    .setAllowedAuthenticators(authenticators)
                    .setConfirmationRequired(false)
                    .apply {
                        if (authenticators and DEVICE_CREDENTIAL == 0) setNegativeButtonText(texts.cancel)
                    }
                    .build()
                BiometricPrompt(activity, ContextCompat.getMainExecutor(activity), callback)
                    .authenticate(info, BiometricPrompt.CryptoObject(cipher))
            } catch (e: Exception) {
                failure = CrossvaultError(
                    ErrorCode.AUTH_FAILED,
                    "Cannot show the authentication prompt: ${e.message ?: e.javaClass.simpleName}",
                    nativeType = e.javaClass.name,
                    cause = e,
                )
                done.countDown()
            }
        }
        if (!done.await(PROMPT_TIMEOUT_MINUTES, TimeUnit.MINUTES)) {
            throw CrossvaultError(ErrorCode.AUTH_FAILED, "The authentication prompt got no answer.")
        }
        failure?.let { throw it }
        return unlocked!!
    }

    private companion object {
        const val PROMPT_TIMEOUT_MINUTES = 10L
    }
}

/**
 * AES-256-GCM keys in AndroidKeyStore that need user authentication for
 * every use: `crossvault:<store>:<level>`. Not StrongBox-backed.
 */
internal class KeystoreAuthKeys(private val storeName: String) : AuthKeys {
    private val keyStore: KeyStore by lazy {
        KeyStore.getInstance(KeystoreCipher.ANDROID_KEYSTORE).apply { load(null) }
    }

    private fun alias(level: AuthLevel) = aliasFor(storeName, level)

    override fun exists(level: AuthLevel): Boolean = keyStore.containsAlias(alias(level))

    override fun create(level: AuthLevel) {
        val builder = KeyGenParameterSpec.Builder(
            alias(level),
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .setUserAuthenticationRequired(true)
            // biometricOnly follows the enrolled set, like .biometryCurrentSet.
            .setInvalidatedByBiometricEnrollment(level == AuthLevel.BIOMETRIC_ONLY)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val types = if (level == AuthLevel.BIOMETRIC_ONLY) {
                KeyProperties.AUTH_BIOMETRIC_STRONG
            } else {
                KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL
            }
            builder.setUserAuthenticationParameters(0, types)
        } else {
            // Every use needs a biometric (API 24-29 cannot unlock a
            // CryptoObject with the device credential).
            @Suppress("DEPRECATION")
            builder.setUserAuthenticationValidityDurationSeconds(-1)
        }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KeystoreCipher.ANDROID_KEYSTORE)
        generator.init(builder.build())
        generator.generateKey()
    }

    override fun delete(level: AuthLevel) {
        if (keyStore.containsAlias(alias(level))) keyStore.deleteEntry(alias(level))
    }

    private fun key(level: AuthLevel): SecretKey =
        keyStore.getKey(alias(level), null) as? SecretKey
            ?: throw CrossvaultError(ErrorCode.KEY_INVALIDATED, "The Keystore key ${alias(level)} is missing.")

    override fun wrapCipher(level: AuthLevel): Cipher =
        Cipher.getInstance(KeystoreCipher.TRANSFORMATION).apply { init(Cipher.ENCRYPT_MODE, key(level)) }

    override fun unwrapCipher(level: AuthLevel, iv: ByteArray): Cipher =
        Cipher.getInstance(KeystoreCipher.TRANSFORMATION).apply {
            init(Cipher.DECRYPT_MODE, key(level), GCMParameterSpec(KeystoreCipher.TAG_BITS, iv))
        }

    companion object {
        fun aliasFor(storeName: String, level: AuthLevel) = "crossvault:$storeName:${level.wireName}"
    }
}

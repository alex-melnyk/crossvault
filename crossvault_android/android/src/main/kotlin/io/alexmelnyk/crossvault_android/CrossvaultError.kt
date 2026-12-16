package io.alexmelnyk.crossvault_android

import java.io.IOException
import java.nio.charset.CharacterCodingException
import java.security.GeneralSecurityException
import java.security.KeyStoreException
import java.security.ProviderException
import java.security.UnrecoverableKeyException
import javax.crypto.AEADBadTagException
import javax.crypto.BadPaddingException
import javax.crypto.IllegalBlockSizeException

/**
 * Error codes sent over the channel. They must match the names of
 * `CrossvaultErrorCode` in crossvault_platform_interface.
 */
internal object ErrorCode {
    const val AUTH_FAILED = "authFailed"
    const val KEYSTORE_UNAVAILABLE = "keystoreUnavailable"
    const val KEY_INVALIDATED = "keyInvalidated"
    const val DATA_CORRUPTED = "dataCorrupted"
    const val STORAGE_FULL = "storageFull"
    const val INVALID_ARGUMENT = "invalidArgument"
    const val UNSUPPORTED = "unsupported"
    const val UNKNOWN = "unknown"
}

/** Error detail keys, see `CrossvaultChannel.detail*`. */
internal object DetailKey {
    const val NATIVE_TYPE = "nativeType"
    const val UNREADABLE_KEYS = "unreadableKeys"
    const val STORE_RESET = "storeReset"
}

/**
 * A failure reported to Dart as `result.error(code, message, details)`.
 *
 * [levels]: for `keyInvalidated` / `dataCorrupted` of protected values only,
 * the protection levels affected; `resetOnError` then wipes those levels
 * instead of the whole store. Empty for everything else.
 */
internal class CrossvaultError(
    val code: String,
    message: String,
    val nativeType: String? = null,
    val unreadableKeys: List<String>? = null,
    val storeReset: Boolean = false,
    cause: Throwable? = null,
    val levels: Set<AuthLevel> = emptySet(),
) : Exception(message, cause) {

    /** Whether the store can never be read again, so `resetOnError` applies. */
    val isUnrecoverable: Boolean
        get() = code == ErrorCode.KEY_INVALIDATED || code == ErrorCode.DATA_CORRUPTED

    fun withStoreReset(): CrossvaultError = CrossvaultError(
        code = code,
        message = if (levels.isEmpty()) {
            "$message The store was wiped because resetOnError is true."
        } else {
            "$message The protected values of this level were wiped because resetOnError is true."
        },
        nativeType = nativeType,
        unreadableKeys = unreadableKeys,
        storeReset = true,
        cause = cause,
        levels = levels,
    )

    /** This error, scoped to the protected values of [levels]. */
    fun forLevels(levels: Set<AuthLevel>): CrossvaultError = CrossvaultError(
        code = code,
        message = message ?: code,
        nativeType = nativeType,
        unreadableKeys = unreadableKeys,
        storeReset = storeReset,
        cause = cause,
        levels = levels,
    )

    fun details(): Map<String, Any>? {
        val details = HashMap<String, Any>()
        nativeType?.let { details[DetailKey.NATIVE_TYPE] = it }
        unreadableKeys?.let { details[DetailKey.UNREADABLE_KEYS] = ArrayList(it) }
        if (storeReset) details[DetailKey.STORE_RESET] = true
        return details.ifEmpty { null }
    }

    companion object {
        fun invalidArgument(message: String) = CrossvaultError(ErrorCode.INVALID_ARGUMENT, message)

        fun dataCorrupted(message: String, cause: Throwable? = null) = CrossvaultError(
            ErrorCode.DATA_CORRUPTED,
            message,
            nativeType = cause?.javaClass?.name,
            cause = cause,
        )
    }
}

/** Maps native exceptions to [CrossvaultError]s. */
internal object ErrorMapper {
    private const val KEY_PERMANENTLY_INVALIDATED =
        "android.security.keystore.KeyPermanentlyInvalidatedException"
    private const val ANDROID_KEYSTORE_EXCEPTION = "android.security.KeyStoreException"
    private const val USER_NOT_AUTHENTICATED =
        "android.security.keystore.UserNotAuthenticatedException"
    private const val STRONGBOX_UNAVAILABLE =
        "android.security.keystore.StrongBoxUnavailableException"

    /**
     * Maps [error] thrown while using the Keystore key or decoding a stored
     * value. Class names are compared as strings so that classes added in
     * later API levels never have to be loaded on older devices.
     */
    fun map(error: Throwable, context: String): CrossvaultError {
        if (error is CrossvaultError) return error
        val chain = generateSequence(error) { it.cause }.take(8).toList()
        chain.firstOrNull { it.javaClass.name == KEY_PERMANENTLY_INVALIDATED }?.let {
            return CrossvaultError(
                ErrorCode.KEY_INVALIDATED,
                "$context: the Keystore key was permanently invalidated.",
                nativeType = it.javaClass.name,
                cause = error,
            )
        }
        chain.firstOrNull { it.javaClass.name == USER_NOT_AUTHENTICATED }?.let {
            return CrossvaultError(
                ErrorCode.AUTH_FAILED,
                "$context: the Keystore key needs user authentication first.",
                nativeType = it.javaClass.name,
                cause = error,
            )
        }
        chain.firstOrNull { it is UnrecoverableKeyException }?.let {
            return CrossvaultError(
                ErrorCode.KEY_INVALIDATED,
                "$context: the Keystore key cannot be recovered.",
                nativeType = it.javaClass.name,
                cause = error,
            )
        }
        chain.firstOrNull {
            it is AEADBadTagException || it is BadPaddingException ||
                it is IllegalBlockSizeException || it is CharacterCodingException
        }?.let {
            return CrossvaultError(
                ErrorCode.DATA_CORRUPTED,
                "$context: the stored value cannot be decrypted.",
                nativeType = it.javaClass.name,
                cause = error,
            )
        }
        val keystoreFailure = chain.firstOrNull {
            it is KeyStoreException || it is ProviderException ||
                it.javaClass.name == ANDROID_KEYSTORE_EXCEPTION ||
                it.javaClass.name == STRONGBOX_UNAVAILABLE ||
                it is GeneralSecurityException
        }
        if (keystoreFailure != null) {
            return CrossvaultError(
                ErrorCode.KEYSTORE_UNAVAILABLE,
                "$context: Android Keystore failed: ${keystoreFailure.message ?: keystoreFailure.javaClass.simpleName}",
                nativeType = keystoreFailure.javaClass.name,
                cause = error,
            )
        }
        if (error is IOException) {
            return CrossvaultError(
                ErrorCode.UNKNOWN,
                "$context: I/O error: ${error.message}",
                nativeType = error.javaClass.name,
                cause = error,
            )
        }
        return CrossvaultError(
            ErrorCode.UNKNOWN,
            "$context: ${error.message ?: error.javaClass.simpleName}",
            nativeType = error.javaClass.name,
            cause = error,
        )
    }
}

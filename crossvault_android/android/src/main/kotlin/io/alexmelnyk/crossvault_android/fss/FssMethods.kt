package io.alexmelnyk.crossvault_android.fss

import android.content.Context
import android.os.Handler
import io.alexmelnyk.crossvault_android.CrossvaultError
import io.alexmelnyk.crossvault_android.ErrorMapper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel.Result
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * The `fssReadAll` and `fssDelete` methods (`FlutterSecureStorageChannel`
 * in crossvault_platform_interface). They run on their own background
 * thread, one at a time.
 */
internal object FssMethods {
    private const val READ_ALL = "fssReadAll"
    private const val DELETE = "fssDelete"

    private const val ARG_SHARED_PREFERENCES_NAME = "fssSharedPreferencesName"
    private const val ARG_PREFERENCES_KEY_PREFIX = "fssPreferencesKeyPrefix"
    private const val ARG_STORAGE_NAMESPACE = "fssStorageNamespace"
    private const val ARG_KEYS = "fssKeys"

    private val executor: ExecutorService by lazy {
        Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "crossvault-fss").apply { isDaemon = true }
        }
    }

    fun handles(method: String): Boolean = method == READ_ALL || method == DELETE

    fun handle(context: Context, call: MethodCall, result: Result, main: Handler) {
        val method = call.method
        val source: FssSource
        val keys: List<String>
        try {
            source = FssSource(
                sharedPreferencesName = string(call, ARG_SHARED_PREFERENCES_NAME)
                    ?: FssSource.DEFAULT_PREFERENCES_NAME,
                preferencesKeyPrefix = string(call, ARG_PREFERENCES_KEY_PREFIX)
                    ?: FssSource.DEFAULT_KEY_PREFIX,
                storageNamespace = string(call, ARG_STORAGE_NAMESPACE)?.ifEmpty { null },
            )
            keys = if (method == DELETE) stringList(call, ARG_KEYS) else emptyList()
        } catch (e: CrossvaultError) {
            result.error(e.code, e.message, e.details())
            return
        }
        val app = context.applicationContext
        executor.execute {
            val outcome: Any? = try {
                val reader = FssReader(
                    packageName = app.packageName,
                    prefs = { name -> app.getSharedPreferences(name, Context.MODE_PRIVATE) },
                    keys = AndroidFssKeys(),
                    encrypted = AndroidFssEncryptedPrefs(app),
                )
                if (method == READ_ALL) {
                    toChannel(reader.read(source))
                } else {
                    reader.delete(source, keys)
                    null
                }
            } catch (e: Throwable) {
                ErrorMapper.map(e, method)
            }
            main.post {
                if (outcome is CrossvaultError) {
                    result.error(outcome.code, outcome.message, outcome.details())
                } else {
                    result.success(outcome)
                }
            }
        }
    }

    private fun toChannel(read: FssReadResult): Map<String, Any> = hashMapOf(
        "values" to HashMap(read.values),
        "failures" to HashMap(
            read.failures.mapValues { (_, e) -> hashMapOf("code" to e.code, "message" to e.message) },
        ),
    )

    private fun string(call: MethodCall, name: String): String? {
        val value = call.argument<Any?>(name) ?: return null
        return value as? String
            ?: throw CrossvaultError.invalidArgument("\"$name\" must be a String.")
    }

    private fun stringList(call: MethodCall, name: String): List<String> {
        val value = call.argument<Any?>(name) as? List<*>
            ?: throw CrossvaultError.invalidArgument("\"$name\" must be a list of strings.")
        return value.map {
            it as? String ?: throw CrossvaultError.invalidArgument("\"$name\" must be a list of strings.")
        }
    }
}

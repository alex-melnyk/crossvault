package io.alexmelnyk.crossvault_android

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.alexmelnyk.crossvault_android.fss.FssMethods
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import java.util.concurrent.RejectedExecutionException

/**
 * The `crossvault` method channel on Android. See `CrossvaultChannel` in
 * crossvault_platform_interface for the contract and STORAGE_LAYOUT.md for
 * the files and keys.
 *
 * Calls are parsed on the main thread, run on the store's own background
 * thread (one per `sharedPreferencesName`, shared by every engine in the
 * process) and answered on the main thread.
 *
 * The plugin tracks the engine's activity for the BiometricPrompt of
 * protected values (`requireAuthentication`); the activity must be a
 * FragmentActivity (FlutterFragmentActivity).
 */
class CrossvaultAndroidPlugin : FlutterPlugin, MethodCallHandler, ActivityAware {
    private var channel: MethodChannel? = null
    private lateinit var context: Context
    private val mainHandler = Handler(Looper.getMainLooper())
    private var binding: ActivityPluginBinding? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        this.binding = binding
        ActivityHolder.activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        ActivityHolder.clear(binding?.activity)
        binding = null
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        if (FssMethods.handles(call.method)) {
            FssMethods.handle(context, call, result, mainHandler)
            return
        }
        if (call.method !in METHODS) {
            result.notImplemented()
            return
        }
        val request = try {
            Request.parse(call)
        } catch (e: CrossvaultError) {
            reply(result, e)
            return
        }
        if (call.method == AUTHENTICATION_AVAILABILITY) {
            // Cheap and never prompts: answered on the main thread.
            try {
                result.success(BiometricAuthenticator(context).availability())
            } catch (e: Exception) {
                reply(result, ErrorMapper.map(e, call.method))
            }
            return
        }
        val holder = StoreRegistry.get(context, request.storeName)
        try {
            holder.executor.execute {
                val outcome: Any? = try {
                    Success(run(holder, call.method, request))
                } catch (e: CrossvaultError) {
                    e
                } catch (e: Throwable) {
                    ErrorMapper.map(e, call.method)
                }
                mainHandler.post {
                    when (outcome) {
                        is Success -> result.success(outcome.value)
                        is CrossvaultError -> reply(result, outcome)
                    }
                }
            }
        } catch (e: RejectedExecutionException) {
            reply(result, ErrorMapper.map(e, call.method))
        }
    }

    private class Success(val value: Any?)

    private fun run(holder: StoreHolder, method: String, request: Request): Any? {
        if (request.options.requirement != null && request.backend != StoreHolder.BACKEND_KEYSTORE) {
            throw CrossvaultError.invalidArgument("requireAuthentication needs the keystore backend.")
        }
        val store = holder.store(request.backend)
        val options = request.options
        return when (method) {
            EXISTS_KEY -> store.exists(request.requireKey(), options)
            GET_VALUE -> store.get(request.requireKey(), options)
            SET_VALUE -> store.set(request.requireKey(), request.requireValue(), options).let { null }
            DELETE_VALUE -> store.delete(request.requireKey(), options).let { null }
            READ_ALL -> HashMap(store.readAll(request.keyPrefix, options))
            DELETE_ALL -> store.deleteAll(request.keyPrefix, options).let { null }
            else -> throw CrossvaultError(ErrorCode.UNKNOWN, "Unexpected method $method")
        }
    }

    private fun reply(result: Result, error: CrossvaultError) {
        result.error(error.code, error.message, error.details())
    }

    /** The parsed arguments of one call. */
    private class Request(
        val key: String?,
        val value: String?,
        val keyPrefix: String?,
        val storeName: String,
        val backend: String,
        val options: CallOptions,
    ) {
        fun requireKey(): String = key ?: throw CrossvaultError.invalidArgument("\"key\" is required.")
        fun requireValue(): String =
            value ?: throw CrossvaultError.invalidArgument("\"value\" is required.")

        companion object {
            private val VALID_NAME = Regex("^[A-Za-z0-9._-]+$")

            fun parse(call: MethodCall): Request {
                val key = stringArg(call, ARG_KEY)
                if (key != null && key.isEmpty()) {
                    throw CrossvaultError.invalidArgument("\"key\" must not be empty.")
                }
                val name = stringArg(call, ARG_SHARED_PREFERENCES_NAME) ?: DEFAULT_STORE_NAME
                if (!VALID_NAME.matches(name)) {
                    throw CrossvaultError.invalidArgument(
                        "sharedPreferencesName \"$name\" must use only letters, digits, \".\", \"_\" and \"-\".",
                    )
                }
                val defaults = PromptTexts()
                return Request(
                    key = key,
                    value = stringArg(call, ARG_VALUE),
                    keyPrefix = stringArg(call, ARG_KEY_PREFIX),
                    storeName = name,
                    backend = stringArg(call, ARG_BACKEND) ?: StoreHolder.BACKEND_KEYSTORE,
                    options = CallOptions(
                        resetOnError = boolArg(call, ARG_RESET_ON_ERROR) ?: false,
                        migrateFromEncryptedSharedPreferences =
                            boolArg(call, ARG_MIGRATE_FROM_ESP) ?: true,
                        requirement = AuthLevel.fromWire(stringArg(call, ARG_REQUIRE_AUTHENTICATION)),
                        prompt = PromptTexts(
                            title = nonEmpty(stringArg(call, ARG_PROMPT_TITLE)) ?: defaults.title,
                            subtitle = nonEmpty(stringArg(call, ARG_PROMPT_SUBTITLE)),
                            reason = nonEmpty(stringArg(call, ARG_PROMPT_REASON)) ?: defaults.reason,
                            cancel = nonEmpty(stringArg(call, ARG_PROMPT_CANCEL)) ?: defaults.cancel,
                        ),
                    ),
                )
            }

            private fun nonEmpty(value: String?): String? = value?.ifEmpty { null }

            private fun stringArg(call: MethodCall, name: String): String? {
                val value = call.argument<Any?>(name) ?: return null
                return value as? String
                    ?: throw CrossvaultError.invalidArgument("\"$name\" must be a String.")
            }

            private fun boolArg(call: MethodCall, name: String): Boolean? {
                val value = call.argument<Any?>(name) ?: return null
                return value as? Boolean
                    ?: throw CrossvaultError.invalidArgument("\"$name\" must be a bool.")
            }
        }
    }

    private companion object {
        const val CHANNEL = "crossvault"

        const val EXISTS_KEY = "existsKey"
        const val GET_VALUE = "getValue"
        const val SET_VALUE = "setValue"
        const val DELETE_VALUE = "deleteValue"
        const val READ_ALL = "readAll"
        const val DELETE_ALL = "deleteAll"
        const val AUTHENTICATION_AVAILABILITY = "authenticationAvailability"
        val METHODS = setOf(
            EXISTS_KEY, GET_VALUE, SET_VALUE, DELETE_VALUE, READ_ALL, DELETE_ALL,
            AUTHENTICATION_AVAILABILITY,
        )

        const val ARG_KEY = "key"
        const val ARG_VALUE = "value"
        const val ARG_KEY_PREFIX = "keyPrefix"
        const val ARG_SHARED_PREFERENCES_NAME = "sharedPreferencesName"
        const val ARG_RESET_ON_ERROR = "resetOnError"
        const val ARG_BACKEND = "backend"
        const val ARG_MIGRATE_FROM_ESP = "migrateFromEncryptedSharedPreferences"
        const val ARG_REQUIRE_AUTHENTICATION = "requireAuthentication"
        const val ARG_PROMPT_TITLE = "promptTitle"
        const val ARG_PROMPT_SUBTITLE = "promptSubtitle"
        const val ARG_PROMPT_REASON = "promptReason"
        const val ARG_PROMPT_CANCEL = "promptCancel"

        const val DEFAULT_STORE_NAME = "crossvault_secure_storage"
    }
}

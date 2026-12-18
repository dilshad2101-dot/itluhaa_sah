package com.itluha.sah
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import java.io.File
import java.io.FileInputStream

import ai.quranlab.tajweedformer.TajweedClient
import ai.quranlab.tajweedformer.TajweedError
import ai.quranlab.tajweedformer.TajweedEvent
import ai.quranlab.tajweedformer.TajweedModel
import ai.quranlab.tajweedformer.TajweedSession
import ai.quranlab.tajweedformer.TajweedSessionOptions
import android.os.Bundle
import android.view.WindowManager
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.collect

private object QuranLabClientHolder {
    @Volatile
    private var instance: TajweedClient? = null

    fun get(activity: MainActivity): TajweedClient =
        instance ?: synchronized(this) {
            instance ?: (
                TajweedClient.current
                    ?: TajweedClient(
                        activity.applicationContext,
                        BuildConfig.QURANLAB_KEY
                    )
                ).also { instance = it }
        }
}

class MainActivity : FlutterActivity(), EventChannel.StreamHandler {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    // HUSARY_STORAGE_BRIDGE_V1
    private val husaryFolderRequestCode = 7341
    private var husaryFolderResult: MethodChannel.Result? = null

    private val scope = MainScope()
    private var eventSink: EventChannel.EventSink? = null
    private var model: TajweedModel? = null
    private var activeSession: TajweedSession? = null
    private var takeJob: Job? = null
    private var starting = false

    private val methodChannelName = "com.itluha.sah/quranlab"
    private val eventChannelName = "com.itluha.sah/quranlab/events"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.itluha.sah/husary_storage"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "pickFolder" -> {
                    if (husaryFolderResult != null) {
                        result.error("picker_busy", "اختيار المجلد مفتوح بالفعل", null)
                    } else {
                        husaryFolderResult = result
                        try {
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                                addFlags(
                                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
                                )
                            }
                            startActivityForResult(intent, husaryFolderRequestCode)
                        } catch (e: Exception) {
                            husaryFolderResult = null
                            result.error("folder_picker_failed", e.message, null)
                        }
                    }
                }
                "getFolder" -> {
                    result.success(
                        getSharedPreferences("husary_storage", MODE_PRIVATE)
                            .getString("tree_uri", null)
                    )
                }
                "copyFile" -> {
                    try {
                        val name = call.argument<String>("name")
                        val sourcePath = call.argument<String>("sourcePath")
                        val treeText = getSharedPreferences(
                            "husary_storage", MODE_PRIVATE
                        ).getString("tree_uri", null)

                        if (name.isNullOrBlank() || sourcePath.isNullOrBlank() ||
                            treeText.isNullOrBlank()) {
                            result.error(
                                "missing_arguments",
                                "اسم الملف أو مساره أو مجلد الحفظ مفقود",
                                null
                            )
                        } else {
                            val source = File(sourcePath)
                            if (!source.isFile || source.length() <= 0L) {
                                result.error(
                                    "source_missing",
                                    "ملف التنزيل غير موجود أو فارغ",
                                    sourcePath
                                )
                            } else {
                                val treeUri = Uri.parse(treeText)
                                val rootId = DocumentsContract.getTreeDocumentId(treeUri)
                                val rootDocumentUri =
                                    DocumentsContract.buildDocumentUriUsingTree(
                                        treeUri, rootId
                                    )
                                val childrenUri =
                                    DocumentsContract.buildChildDocumentsUriUsingTree(
                                        treeUri, rootId
                                    )

                                fun findChild(fileName: String): Uri? {
                                    var found: Uri? = null
                                    contentResolver.query(
                                        childrenUri,
                                        arrayOf(
                                            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                                            DocumentsContract.Document.COLUMN_DISPLAY_NAME
                                        ),
                                        null, null, null
                                    )?.use { cursor ->
                                        val idCol = cursor.getColumnIndex(
                                            DocumentsContract.Document.COLUMN_DOCUMENT_ID
                                        )
                                        val nameCol = cursor.getColumnIndex(
                                            DocumentsContract.Document.COLUMN_DISPLAY_NAME
                                        )
                                        while (cursor.moveToNext()) {
                                            if (idCol >= 0 && nameCol >= 0 &&
                                                cursor.getString(nameCol) == fileName) {
                                                found =
                                                    DocumentsContract.buildDocumentUriUsingTree(
                                                        treeUri,
                                                        cursor.getString(idCol)
                                                    )
                                                break
                                            }
                                        }
                                    }
                                    return found
                                }

                                val suffix = System.currentTimeMillis()
                                val tempName = ".$name.pending.$suffix"
                                val backupName = ".$name.backup.$suffix"

                                var tempUri: Uri? = null
                                var backupUri: Uri? = null
                                var oldMoved = false
                                var newInstalled = false

                                try {
                                    tempUri = DocumentsContract.createDocument(
                                        contentResolver,
                                        rootDocumentUri,
                                        "audio/mpeg",
                                        tempName
                                    ) ?: throw Exception(
                                        "تعذر إنشاء الملف المؤقت في مجلد الحفظ"
                                    )

                                    var copiedBytes = 0L
                                    FileInputStream(source).use { input ->
                                        val output = contentResolver.openOutputStream(
                                            tempUri, "w"
                                        ) ?: throw Exception(
                                            "تعذر فتح الملف المؤقت للكتابة"
                                        )
                                        output.use {
                                            copiedBytes = input.copyTo(it)
                                        }
                                    }

                                    if (copiedBytes != source.length() ||
                                        copiedBytes <= 0L) {
                                        throw Exception(
                                            "لم يكتمل نسخ ملف الصوت؛ احتفظنا بالملف القديم"
                                        )
                                    }

                                    val oldUri = findChild(name)
                                    if (oldUri != null) {
                                        backupUri = DocumentsContract.renameDocument(
                                            contentResolver,
                                            oldUri,
                                            backupName
                                        ) ?: throw Exception(
                                            "مزود التخزين لا يدعم نقل الملف القديم بأمان"
                                        )
                                        oldMoved = true
                                    }

                                    val installedUri =
                                        DocumentsContract.renameDocument(
                                            contentResolver,
                                            tempUri,
                                            name
                                        ) ?: throw Exception(
                                            "تعذر تثبيت الملف الجديد بالاسم الأصلي"
                                        )

                                    newInstalled = true
                                    tempUri = null

                                    if (oldMoved && backupUri != null) {
                                        try {
                                            DocumentsContract.deleteDocument(
                                                contentResolver,
                                                backupUri!!
                                            )
                                            backupUri = null
                                        } catch (_: Exception) {
                                            // نحتفظ بالنسخة الاحتياطية إذا تعذر حذفها.
                                        }
                                    }

                                    result.success(installedUri.toString())
                                } catch (e: Exception) {
                                    if (newInstalled) {
                                        // لا نحذف الملف الجديد بعد نجاح تثبيته.
                                    } else {
                                        if (tempUri != null) {
                                            try {
                                                DocumentsContract.deleteDocument(
                                                    contentResolver,
                                                    tempUri!!
                                                )
                                            } catch (_: Exception) {
                                            }
                                        }

                                        if (oldMoved && backupUri != null) {
                                            try {
                                                val restored =
                                                    DocumentsContract.renameDocument(
                                                        contentResolver,
                                                        backupUri!!,
                                                        name
                                                    )
                                                if (restored != null) {
                                                    backupUri = null
                                                }
                                            } catch (_: Exception) {
                                            }
                                        }
                                    }
                                    throw e
                                }
                            }
                        }
                    } catch (e: Exception) {
                        result.error("copy_failed", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }


        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            methodChannelName
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "initialize" -> initializeSdk(result)
                "start" -> startRecitation(result)
                "stop" -> stopRecitation(result)
                "diagnose" -> diagnoseSdk(result)
                else -> result.notImplemented()
            }
        }

        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            eventChannelName
        ).setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun emit(data: Map<String, Any?>) {
        runOnUiThread { eventSink?.success(data) }
    }

    private fun initializeSdk(result: MethodChannel.Result) {
        scope.launch {
            try {
                val client = QuranLabClientHolder.get(this@MainActivity)

                emit(mapOf("type" to "status", "message" to "تهيئة محرك Quran Lab"))

                client.prefetch { done, total ->
                    emit(
                        mapOf(
                            "type" to "downloadProgress",
                            "downloadedBytes" to done,
                            "totalBytes" to total
                        )
                    )
                }

                val openedModel = client.model()
                model = openedModel

                val runtimeTokens = openedModel.tokens
                emit(
                    mapOf(
                        "type" to "vocabDiagnostic",
                        "runtimeCount" to runtimeTokens.count,
                        "runtimeBlank" to runtimeTokens.blank,
                        "runtimeWordBar" to runtimeTokens.wordBar,
                        "runtimeNames" to runtimeTokens.names
                    )
                )

                result.success(
                    mapOf(
                        "ready" to true,
                        "version" to openedModel.version
                    )
                )

                emit(
                    mapOf(
                        "type" to "ready",
                        "version" to openedModel.version
                    )
                )
            } catch (e: TajweedError) {
                result.error(e.code, e.message, e.fix)
                emit(mapOf("type" to "error", "code" to e.code, "message" to e.message, "fix" to e.fix))
            } catch (e: Exception) {
                result.error("initialization_failed", e.message, null)
                emit(mapOf("type" to "error", "code" to "initialization_failed", "message" to (e.message ?: "Unknown error")))
            }
        }
    }

    private fun startRecitation(result: MethodChannel.Result) {
        val readyModel = model
        if (readyModel == null) {
            result.error("not_initialized", "يجب تهيئة المحرك أولاً", null)
            return
        }

        if (starting || activeSession != null) {
            result.error("session_open", "توجد جلسة تسميع مفتوحة بالفعل", null)
            return
        }

        starting = true

        takeJob = scope.launch {
            var startReplySent = false
            try {
                val session = readyModel.listen(
                    TajweedSessionOptions(endOnSilenceMs = 60000)
                )

                activeSession = session
                result.success(mapOf("started" to true))
                  startReplySent = true
                emit(mapOf("type" to "listening"))

                var speechDetected = false

                val noSpeechGuard = launch {
                    delay(60000)
                    if (!speechDetected && activeSession === session) {
                        session.cancel()
                        activeSession = null
                        emit(
                            mapOf(
                                "type" to "timeout",
                                "reason" to "no_speech",
                                "message" to "انتهت المهلة دون اكتشاف كلام"
                            )
                        )
                    }
                }

                val eventJob = launch {
                    session.events.collect { event ->
                        if (event is TajweedEvent.SpeechStarted) {
                            speechDetected = true
                            noSpeechGuard.cancel()
                        }

                        if (event is TajweedEvent.Ended) {
                            activeSession = null
                            emit(
                                mapOf(
                                    "type" to "ended",
                                    "reason" to event.reason.toString()
                                )
                            )
                        }
                    }
                }

                var diagnosticChunkSequence = 0
                val diagnosticIndexHistory = mutableMapOf<String, String>()

                session.chunks.collect { chunk ->
                    val decoded = chunk.decoded
                    diagnosticChunkSequence += 1

                    val wordPayload = decoded.words.map { word ->
                        val indexKey = word.index.toString()
                        val tokenIds = word.tokens.map { it.id }
                        val signature = "${word.text}|${tokenIds.joinToString(",")}"
                        val previousSignature = diagnosticIndexHistory.put(indexKey, signature)
                        val indexStatus = when {
                            previousSignature == null -> "NEW_INDEX"
                            previousSignature == signature -> "REPEATED_SAME_WORD"
                            else -> "REUSED_DIFFERENT_WORD"
                        }

                        Log.i(
                            "QuranLabWordIndex",
                            "chunk=$diagnosticChunkSequence index=$indexKey status=$indexStatus " +
                                "text=${word.text} firstMs=${word.firstMs} lastMs=${word.lastMs} " +
                                "confidence=${word.confidence} tokenIds=${tokenIds.joinToString(",")}"
                        )

                        mapOf<String, Any>(
                            "index" to word.index,
                            "text" to word.text,
                            "firstMs" to word.firstMs,
                            "lastMs" to word.lastMs,
                            "confidence" to word.confidence.toDouble(),
                            "tokenIds" to tokenIds
                        )
                    }

                    emit(
                        mapOf(
                            "type" to "chunk",
                            "text" to decoded.text,
                            "settled" to decoded.settled,
                            "words" to wordPayload,
                            "isFinal" to decoded.isFinal,
                            "speech" to chunk.speech,
                            "tokens" to decoded.tokens.map { token ->
                                mapOf(
                                    "id" to token.id,
                                    "name" to token.name,
                                    "firstMs" to token.firstMs,
                                    "peakMs" to token.peakMs,
                                    "lastMs" to token.lastMs,
                                    "confidence" to token.confidence
                                )
                            }
                        )
                    )
                }

                noSpeechGuard.cancel()
                eventJob.cancel()
                activeSession = null
                emit(mapOf("type" to "streamComplete"))
            } catch (e: TajweedError) {
                activeSession = null
                emit(mapOf("type" to "error", "code" to e.code, "message" to e.message, "fix" to e.fix))
                if (!startReplySent) {
                    result.error(e.code, e.message, e.fix)
                }
            } catch (e: Exception) {
                activeSession = null
                emit(mapOf("type" to "error", "code" to "recitation_failed", "message" to (e.message ?: "Unknown error")))
                if (!startReplySent) {
                    result.error("recitation_failed", e.message, null)
                }
            } finally {
                starting = false
            }
        }
    }

    private fun stopRecitation(result: MethodChannel.Result) {
        val session = activeSession
        if (session == null) {
            result.success(mapOf("stopped" to false, "reason" to "no_active_session"))
            return
        }

        scope.launch {
            try {
                session.finish()
                activeSession = null
                emit(mapOf("type" to "stopped"))
                result.success(mapOf("stopped" to true))
            } catch (e: TajweedError) {
                activeSession = null
                result.error(e.code, e.message, e.fix)
            } catch (e: Exception) {
                activeSession = null
                result.error("stop_failed", e.message, null)
            }
        }
    }

    private fun diagnoseSdk(result: MethodChannel.Result) {
        scope.launch {
            try {
                val report = QuranLabClientHolder.get(this@MainActivity).diagnose()
                result.success(report.toJson())
            } catch (e: Exception) {
                result.error("diagnose_failed", e.message, null)
            }
        }
    }

    override fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?
    ) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != husaryFolderRequestCode) return

        val pending = husaryFolderResult
        husaryFolderResult = null
        if (pending == null) return

        if (resultCode != RESULT_OK || data?.data == null) {
            pending.success(null)
            return
        }

        try {
            val uri = data.data!!
            val flags = data.flags and (
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
            contentResolver.takePersistableUriPermission(uri, flags)
            getSharedPreferences("husary_storage", MODE_PRIVATE)
                .edit()
                .putString("tree_uri", uri.toString())
                .apply()
            pending.success(uri.toString())
        } catch (e: Exception) {
            pending.error("persist_permission_failed", e.message, null)
        }
    }

    override fun onDestroy() {
        activeSession?.cancel()
        takeJob?.cancel()
        scope.cancel()
        super.onDestroy()
    }
}
package com.artbrain.suto_a

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.text.PDFTextStripper
import org.mozilla.universalchardet.UniversalDetector
import androidx.core.content.FileProvider
import java.io.File
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction
import java.util.zip.ZipInputStream
import org.xmlpull.v1.XmlPullParser
import org.xmlpull.v1.XmlPullParserFactory

/**
 * - 다른 앱에서 "공유 → 22SUTO-A"로 보낸 글을 Flutter로 전달
 * - 화면이 꺼져도 재생이 이어지도록 포그라운드 서비스를 켜고 끈다
 * - 첫 화면의 "문서 불러오기" 버튼 → 시스템 파일 선택창을 열고 글을 뽑아 전달
 * - 새 버전 확인에 필요한 지금 버전을 알려주고, 내려받은 APK 를 설치 화면에 넘긴다
 */
class MainActivity : FlutterActivity() {

    private val shareChannelName = "suto_a/share"
    private val shareEventsName = "suto_a/share_events"
    private val playbackChannelName = "suto_a/playback"
    private val fileChannelName = "suto_a/file"
    private val updateChannelName = "suto_a/update"

    private val notificationPermissionCode = 9101
    private val pickDocumentRequestCode = 9201

    private var initialText: String? = null
    private var eventSink: EventChannel.EventSink? = null
    private var playbackChannel: MethodChannel? = null
    private var pendingFileResult: MethodChannel.Result? = null
    private var fileChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // PDF 를 읽을 때 쓰는 글꼴·CMap 을 앱 안에서 찾게 한다. 한 번만 하면 된다.
        PDFBoxResourceLoader.init(applicationContext)

        initialText = extractText(intent)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // ---- 공유 수신 ----
        MethodChannel(messenger, shareChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialText" -> {
                    result.success(initialText)
                    initialText = null
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(messenger, shareEventsName).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, sink: EventChannel.EventSink?) {
                    eventSink = sink
                }

                override fun onCancel(args: Any?) {
                    eventSink = null
                }
            }
        )

        // ---- 백그라운드 재생 제어 ----
        playbackChannel = MethodChannel(messenger, playbackChannelName).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        requestNotificationPermissionIfNeeded()
                        sendServiceIntent(
                            PlaybackService.ACTION_START,
                            call.argument<String>("text") ?: "읽는 중",
                            call.argument<String>("progress") ?: ""
                        )
                        result.success(true)
                    }
                    "update" -> {
                        sendServiceIntent(
                            PlaybackService.ACTION_UPDATE,
                            call.argument<String>("text") ?: "읽는 중",
                            call.argument<String>("progress") ?: ""
                        )
                        result.success(true)
                    }
                    // 알림은 두고 절전 잠금만 놓는다 — 세워 두었고 더 만들 것도 없을 때
                    "sleep" -> {
                        sendServiceIntent(PlaybackService.ACTION_SLEEP, "", "")
                        result.success(true)
                    }
                    "stop" -> {
                        stopService(Intent(this, PlaybackService::class.java))
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        // 알림의 "정지" 버튼 → Flutter에 전달
        PlaybackService.onStopRequested = {
            runOnUiThread { playbackChannel?.invokeMethod("stopFromNotification", null) }
        }

        // ---- 문서 불러오기 ----
        // ---- 새 버전 ----
        // 확인·내려받기는 Flutter 쪽(lib/update_check.dart)이 한다. 여기서는
        // Flutter 가 알 수 없는 두 가지만 맡는다 — 지금 깔린 버전, 그리고 설치 화면 띄우기.
        MethodChannel(messenger, updateChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                // pubspec 의 version 이 그대로 versionName 으로 들어간다
                "version" -> result.success(
                    packageManager.getPackageInfo(packageName, 0).versionName
                )

                // 내려받은 APK 를 시스템 설치 화면에 넘긴다.
                // 설치 자체는 시스템이 하고 사용자가 확인을 누른다 — 앱이 몰래 깔 수는 없다.
                "install" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrEmpty()) {
                        result.error("no_path", "설치할 파일 경로가 없다", null)
                        return@setMethodCallHandler
                    }
                    val file = File(path)
                    if (!file.exists()) {
                        result.error("not_found", "받아둔 파일을 찾을 수 없다", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val uri = FileProvider.getUriForFile(
                            this, "$packageName.fileprovider", file
                        )
                        startActivity(
                            Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                // 넘겨받은 쪽이 이 파일을 읽을 수 있게 한 번만 열어 준다
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                        )
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("install_failed", e.message, null)
                    }
                }

                // 받아둔 것이 없거나 설치가 막혔을 때 릴리스 페이지로 보낸다
                "openUrl" -> {
                    val url = call.argument<String>("url")
                    if (url.isNullOrEmpty()) {
                        result.error("no_url", "열 주소가 없다", null)
                        return@setMethodCallHandler
                    }
                    try {
                        startActivity(
                            Intent(Intent.ACTION_VIEW, Uri.parse(url))
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("open_failed", e.message, null)
                    }
                }

                else -> result.notImplemented()
            }
        }

        fileChannel = MethodChannel(messenger, fileChannelName)
        fileChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                // 원본이 바뀌었나. 글은 받아 오지 않고 겉만 묻는다 — 빠르고 값이 없다.
                "documentInfo" -> {
                    val uri = call.argument<String>("uri")?.let(Uri::parse)
                    // 드라이브 문서는 묻는 것만으로도 통신을 기다릴 수 있다.
                    // 화면 그리는 스레드에서 물으면 그동안 앱이 얼어붙는다.
                    Thread {
                        val meta = uri?.let { documentMeta(it) }
                        val response = if (meta == null) {
                            // 원본이 지워졌거나 옮겨졌거나 권한이 풀렸다
                            mapOf("ok" to false, "gone" to true)
                        } else {
                            mapOf(
                                "ok" to true,
                                "name" to meta.name,
                                "modified" to meta.modified,
                                "size" to meta.size,
                            )
                        }
                        runOnUiThread { result.success(response) }
                    }.start()
                }

                // 원본에서 글을 다시 뽑아 온다
                "refreshDocument" -> {
                    val uri = call.argument<String>("uri")?.let(Uri::parse)
                    if (uri == null) {
                        result.success(mapOf("ok" to false, "error" to "No document"))
                    } else {
                        Thread {
                            val meta = documentMeta(uri)
                            val response = if (meta == null) {
                                mapOf("ok" to false, "gone" to true)
                            } else {
                                try {
                                    extractDocument(uri, meta.name) +
                                        mapOf("modified" to meta.modified, "size" to meta.size)
                                } catch (e: DocError) {
                                    mapOf("ok" to false, "error" to (e.message ?: "Cannot read this file"))
                                } catch (e: Exception) {
                                    mapOf("ok" to false, "error" to "Cannot read this file")
                                }
                            }
                            runOnUiThread { result.success(response) }
                        }.start()
                    }
                }

                "pickDocument" -> {
                    if (pendingFileResult != null) {
                        result.success(mapOf("ok" to false, "error" to "The file picker is already open"))
                    } else {
                        pendingFileResult = result
                        openDocumentPicker()
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        PlaybackService.onStopRequested = null
        stopService(Intent(this, PlaybackService::class.java))
        super.onDestroy()
    }

    private fun sendServiceIntent(action: String, text: String, progress: String) {
        val intent = Intent(this, PlaybackService::class.java)
            .setAction(action)
            .putExtra(PlaybackService.EXTRA_TEXT, text)
            .putExtra(PlaybackService.EXTRA_PROGRESS, progress)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val granted = checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        if (!granted) {
            requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                notificationPermissionCode
            )
        }
    }

    // ------------------------------------------------------------ 공유 수신
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        extractText(intent)?.let { text ->
            val sink = eventSink
            if (sink != null) sink.success(text) else initialText = text
        }
    }

    /** ACTION_SEND(텍스트 공유)와 PROCESS_TEXT(텍스트 선택 후 처리)를 모두 지원 */
    private fun extractText(intent: Intent?): String? {
        if (intent == null) return null
        val text: CharSequence? = when (intent.action) {
            Intent.ACTION_SEND ->
                intent.getCharSequenceExtra(Intent.EXTRA_TEXT)
                    ?: intent.getCharSequenceExtra(Intent.EXTRA_SUBJECT)
            Intent.ACTION_PROCESS_TEXT ->
                intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)
            else -> null
        }
        return text?.toString()?.takeIf { it.isNotBlank() }
    }

    // ------------------------------------------------------------ 문서 불러오기
    private fun openDocumentPicker() {
        // CATEGORY_OPENABLE 을 붙이지 않는다.
        //
        // 그 갈래는 "바이트를 그대로 열 수 있는 것만" 이라는 뜻이라, 구글 문서처럼
        // 내보내야 글이 되는 문서를 선택창이 **꺼진 채로** 그린다(enabled=false).
        // 눌러도 아무 일이 없어, 드라이브까지 들어가 놓고 문서를 고르지 못했다.
        // 떼어 내면 고를 수 있고, 뽑아내는 일은 [readGoogleDoc] 이 맡는다.
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            type = "*/*"
        }
        try {
            startActivityForResult(intent, pickDocumentRequestCode)
        } catch (e: Exception) {
            pendingFileResult?.success(mapOf("ok" to false, "error" to "Cannot open the file picker"))
            pendingFileResult = null
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != pickDocumentRequestCode) return
        val result = pendingFileResult
        pendingFileResult = null

        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result?.success(mapOf("ok" to false, "cancelled" to true))
            return
        }

        // 압축 풀기·XML 파싱은 짧아도 메인 스레드를 막지 않도록 별도 스레드에서 처리.
        // 구글 문서는 드라이브에서 받아 오느라 몇 초가 걸리므로, 이름을 먼저
        // 알려 화면에 칸이 서게 한다.
        // 나중에 "바뀌었나" 물으려면 이 문서를 다시 열 수 있어야 한다.
        // 고른 순간의 권한은 앱을 끄면 사라지므로 여기서 붙들어 둔다 —
        // 드라이브 문서에도 붙는다(2026-09 확인).
        try {
            contentResolver.takePersistableUriPermission(
                uri, Intent.FLAG_GRANT_READ_URI_PERMISSION
            )
        } catch (_: Exception) {
            // 붙들지 못해도 이번 가져오기는 그대로 된다. 갱신 단추만 뜨지 않는다.
        }

        Thread {
            val meta = documentMeta(uri)
            val name = meta?.name ?: "Document"
            runOnUiThread {
                fileChannel?.invokeMethod("documentPicked", mapOf("name" to name))
            }
            val response = try {
                extractDocument(uri, name) + mapOf(
                    "uri" to uri.toString(),
                    "modified" to (meta?.modified ?: 0L),
                    "size" to (meta?.size ?: 0L),
                )
            } catch (e: DocError) {
                mapOf("ok" to false, "error" to (e.message ?: "Cannot read this file"))
            } catch (e: Exception) {
                mapOf("ok" to false, "error" to "Cannot read this file")
            }
            runOnUiThread { result?.success(response) }
        }.start()
    }

    private class DocError(message: String) : Exception(message)

    private fun extractDocument(uri: Uri, name: String): Map<String, Any?> {
        val type = contentResolver.getType(uri).orEmpty()
        val ext = name.substringAfterLast('.', "").lowercase()

        // 구글 문서는 확장자가 없다. 이름이 아니라 종류를 보고 먼저 가른다.
        if (type.startsWith(GOOGLE_DOC_PREFIX)) {
            return finishDocument(readGoogleDoc(uri, type), name)
        }

        val raw = when (ext) {
            "docx" -> readDocx(uri)
            "doc" -> throw DocError("Old .doc files cannot be read. Save it as .docx and try again.")
            "pdf" -> readPdf(readBytes(uri))
            "html", "htm", "xhtml" -> stripHtml(readPlain(uri))
            "rtf" -> stripRtf(readPlain(uri))
            else -> readPlain(uri) // txt·md·csv·log·확장자 없음 등은 그대로 텍스트로 읽는다
        }

        return finishDocument(raw, name)
    }

    /** 뽑아낸 글을 다듬어 Flutter 로 넘길 꼴로 만든다 */
    private fun finishDocument(raw: String, name: String): Map<String, Any?> {
        val text = tidyText(raw)
        if (text.isEmpty()) throw DocError("Nothing to read in this file")

        var finalText = text
        var note = ""
        if (finalText.length > MAX_CHARS) {
            finalText = finalText.substring(0, MAX_CHARS)
            note = "Too long — kept the first ${"%,d".format(MAX_CHARS)} characters"
        }

        return mapOf(
            "ok" to true,
            "text" to finalText,
            "name" to name,
            "chars" to finalText.length,
            "note" to note
        )
    }

    /**
     * 구글 문서·스프레드시트를 글로 받아온다.
     *
     * 이 문서들은 폰에 바이트로 있는 파일이 아니다. 드라이브에 "이런 꼴로
     * 내보내 달라"고 청해서 받아야 하고([openTypedAssetFileDescriptor]),
     * 그래서 여느 파일처럼 [readPlain] 으로 열면 실패한다.
     *
     * 어떤 꼴로 줄 수 있는지는 드라이브가 알려 준다([getStreamTypes]). 그중
     * **손이 가장 덜 가는 것**을 고른다 — 본문 그대로(text/plain)가 첫째고,
     * 없으면 태그만 걷어내면 되는 html, 그다음이 압축을 풀어야 하는 docx 다.
     * 어느 꼴로 받든 이미 있는 파서를 그대로 쓴다.
     *
     * 내보내기는 드라이브가 구글과 하는 일이라 인터넷이 필요하다. 읽어주는
     * 일은 그 뒤로도 폰 안에서만 일어나고, 가져온 글은 목록에 남는다.
     */
    private fun readGoogleDoc(uri: Uri, type: String): String {
        val offered = try {
            contentResolver.getStreamTypes(uri, "*/*")?.toList().orEmpty()
        } catch (_: Exception) {
            emptyList()
        }

        // 표는 칸이 살아 있는 csv 가 낫고, 글은 본문 그대로가 낫다
        // 손이 덜 가는 것부터 고른다. 드라이브가 구글 문서에 내주는 것은
        // 지금 PDF 하나뿐이라 대개 마지막 것이 걸린다.
        val wanted = if (type.endsWith(".spreadsheet")) {
            listOf(MIME_CSV, MIME_TEXT, MIME_HTML, MIME_PDF)
        } else {
            listOf(MIME_TEXT, MIME_HTML, MIME_DOCX, MIME_RTF, MIME_CSV, MIME_PDF)
        }
        val chosen = wanted.firstOrNull { offered.contains(it) }
            ?: offered.firstOrNull { it.startsWith("text/") }
            // 그림·설문처럼 글로 옮길 수 없는 것들
            ?: throw DocError("This Google file has no text to bring in")

        val bytes = try {
            contentResolver.openTypedAssetFileDescriptor(uri, chosen, null)?.use { fd ->
                fd.createInputStream().use { it.readBytes() }
            }
        } catch (_: Exception) {
            null
        } ?: throw DocError("Could not fetch the Google file — check your connection")

        return when {
            chosen == MIME_PDF -> readPdf(bytes)
            chosen == MIME_DOCX -> readDocxStream(ByteArrayInputStream(bytes))
            chosen.startsWith(MIME_HTML) -> stripHtml(decodeBestEffort(bytes))
            chosen == MIME_RTF -> stripRtf(decodeBestEffort(bytes))
            else -> decodeBestEffort(bytes)
        }
    }

    /** 원본이 스스로 밝히는 것들 — 이름, 마지막으로 고친 때, 크기 */
    private class DocMeta(val name: String, val modified: Long, val size: Long)

    /**
     * 원본의 겉을 묻는다. 글은 받아 오지 않으므로 값이 거의 들지 않는다.
     *
     * null 이면 물을 수 없다는 뜻이다 — 지워졌거나, 옮겨졌거나, 권한이 풀렸다.
     */
    private fun documentMeta(uri: Uri): DocMeta? {
        val cols = arrayOf(
            OpenableColumns.DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            OpenableColumns.SIZE,
        )
        return try {
            contentResolver.query(uri, cols, null, null, null)?.use { c ->
                if (!c.moveToFirst()) return null
                fun str(name: String): String? {
                    val i = c.getColumnIndex(name)
                    return if (i >= 0 && !c.isNull(i)) c.getString(i) else null
                }
                fun num(name: String): Long {
                    val i = c.getColumnIndex(name)
                    return if (i >= 0 && !c.isNull(i)) c.getLong(i) else 0L
                }
                DocMeta(
                    str(OpenableColumns.DISPLAY_NAME)?.takeIf { it.isNotBlank() } ?: "Document",
                    num(DocumentsContract.Document.COLUMN_LAST_MODIFIED),
                    num(OpenableColumns.SIZE),
                )
            }
        } catch (_: Exception) {
            null
        }
    }

    /** PDF 에서 글을 뽑는다. 구글 문서를 가져오는 길의 마지막 한 칸이기도 하다. */
    private fun readPdf(bytes: ByteArray): String {
        val raw = try {
            PDDocument.load(bytes).use { doc ->
                val stripper = PDFTextStripper()
                stripper.sortByPosition = true
                // 문단이 바뀌는 자리에 표를 남긴다. 아래에서 줄바꿈을 모두 지울 때
                // 이 표만 살려 문단을 되살린다.
                stripper.setAddMoreFormatting(true)
                stripper.paragraphStart = PARA_MARK
                stripper.getText(doc)
            }
        } catch (e: Exception) {
            throw DocError("Could not read text from this PDF")
        }

        // PDF 의 줄바꿈은 **종이 폭에서 끊긴 자리**일 뿐 글의 뜻과 상관이 없다.
        // 그런데 문장 나누기는 줄바꿈마다 끊으므로(sentence_splitter.dart), 그대로
        // 두면 "…네가 카운터" / "좀 봐줘라" 처럼 문장이 토막 나 읽힌다.
        //
        // 이을 때 사이에 아무것도 끼우지 않는다. 낱말 사이에서 끊긴 줄은 끝에
        // 띄어쓰기를 달고 있고, 낱말 안에서 끊긴 줄은 붙어야 하기 때문이다.
        val joined = raw.replace("\r", "").replace("\n", "").replace(PARA_MARK, "\n")
        return joined
    }

    private fun readBytes(uri: Uri): ByteArray =
        contentResolver.openInputStream(uri)?.use { it.readBytes() }
            ?: throw DocError("Cannot open this file.")

    private fun readPlain(uri: Uri): String {
        val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
            ?: throw DocError("Cannot open this file.")
        return decodeBestEffort(bytes)
    }

    /** 한글 문서는 UTF-8이 아닌 경우가 흔해서 차례로 시도한다 */
    private fun decodeBestEffort(bytes: ByteArray): String {
        if (bytes.isEmpty()) return ""

        // 1) 파일이 스스로 밝힌 표(BOM). 더 볼 것이 없다.
        bomCharset(bytes)?.let { (charset, skip) ->
            return String(bytes, skip, bytes.size - skip, charset)
        }

        // 2) UTF-8 로 흠 없이 풀리면 UTF-8 이다. 요즘 글은 대개 여기서 끝난다.
        decodeStrict(bytes, Charsets.UTF_8)?.let { if (looksReadable(it)) return it }

        // 3) 표 없는 UTF-16.
        //
        // 감지기는 UTF-16 을 **표(BOM)로만** 가린다. 표 없이 온 파일은 알아보지
        // 못하고, 그 바이트가 옛 한글 인코딩 문법도 통과해 버려 엉뚱한 글자가 된다.
        // 한 바이트 인코딩에는 NUL 이 나올 일이 없으므로, NUL 이 어느 자리에
        // 몰려 있는지를 보면 바이트 차례를 알 수 있다.
        utf16WithoutBom(bytes)?.let { charset ->
            val text = runCatching { String(bytes, charset) }.getOrNull()
            if (text != null && looksReadable(text)) return text
        }

        // 4) 글자 쓰임새를 보고 알아맞힌다.
        //
        // **문법만 보면 안 된다.** 문법에 맞나만 따지면 일본어 Shift_JIS 바이트가
        // MS949 문법도 통과해서 '륺궼귏궬' 같은 한글로 조용히 읽힌다. 어느 쪽이
        // 더 그럴듯한 글인지는 문법이 아니라 글자 쓰임새가 말해 준다.
        try {
            val detector = UniversalDetector(null)
            detector.handleData(bytes, 0, bytes.size)
            detector.dataEnd()
            val guess: String? = detector.detectedCharset
            if (guess != null) {
                val charset = runCatching { Charset.forName(guess) }.getOrNull()
                val text = charset?.let { runCatching { String(bytes, it) }.getOrNull() }
                if (text != null && looksReadable(text)) return text
            }
        } catch (_: Exception) {
            // 감지기가 넘어져도 아래 갈래가 남아 있다
        }

        // 5) 한국어 옛 인코딩을 차례로 걸어 본다
        for (name in FALLBACK_ENCODINGS) {
            val charset = runCatching { Charset.forName(name) }.getOrNull() ?: continue
            decodeStrict(bytes, charset)?.let { if (looksReadable(it)) return it }
        }

        // 그래도 안 되면 읽을 수 없는 글자는 버리고 진행
        return String(bytes, Charsets.UTF_8)
    }

    /**
     * 표 없이 온 UTF-16 인가. 맞으면 바이트 차례(LE/BE)까지 돌려준다.
     *
     * 글자 하나가 두 바이트라 한쪽은 자주 비는데(NUL), 그 빈자리가 홀수 칸에
     * 몰리면 낮은 바이트가 먼저 온 것이고(LE) 짝수 칸에 몰리면 그 반대다.
     * 한 바이트 인코딩에는 NUL 이 아예 나오지 않으므로 헷갈릴 일이 없다.
     */
    private fun utf16WithoutBom(bytes: ByteArray): Charset? {
        val n = minOf(bytes.size, UTF16_PROBE)
        if (n < 4) return null
        var even = 0
        var odd = 0
        for (i in 0 until n) {
            if (bytes[i] != 0.toByte()) continue
            if (i % 2 == 0) even++ else odd++
        }
        // NUL 이 한 줌도 안 되면 두 바이트 글자가 아니다
        if ((even + odd) * 10 < n) return null
        return when {
            odd > even * 4 -> Charsets.UTF_16LE
            even > odd * 4 -> Charsets.UTF_16BE
            else -> null
        }
    }

    /** 파일 맨 앞의 표(BOM) — 인코딩과 건너뛸 길이. UTF-32 를 UTF-16 보다 먼저 본다
     *  (UTF-32LE 의 표 `FF FE 00 00` 는 UTF-16LE 의 표로도 읽히기 때문이다). */
    private fun bomCharset(b: ByteArray): Pair<Charset, Int>? {
        fun at(i: Int, v: Int) = b.size > i && b[i] == v.toByte()
        return when {
            at(0, 0xEF) && at(1, 0xBB) && at(2, 0xBF) -> Charsets.UTF_8 to 3
            at(0, 0xFF) && at(1, 0xFE) && at(2, 0x00) && at(3, 0x00) ->
                Charset.forName("UTF-32LE") to 4
            at(0, 0x00) && at(1, 0x00) && at(2, 0xFE) && at(3, 0xFF) ->
                Charset.forName("UTF-32BE") to 4
            at(0, 0xFF) && at(1, 0xFE) -> Charsets.UTF_16LE to 2
            at(0, 0xFE) && at(1, 0xFF) -> Charsets.UTF_16BE to 2
            else -> null
        }
    }

    /** 한 바이트라도 어긋나면 null. "그럭저럭 풀렸다" 를 성공으로 치지 않는다. */
    private fun decodeStrict(bytes: ByteArray, charset: Charset): String? = try {
        charset.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(bytes))
            .toString()
    } catch (_: Exception) {
        null
    }

    /**
     * 사람이 읽을 수 있는 글로 보이나.
     *
     * 감지기도 틀리고, 어떤 인코딩(windows-1252 같은)은 아무 바이트나 다 받아
     * 주므로 "풀렸다" 는 것만으로는 맞았다는 뜻이 못 된다. 풀어 놓은 것을 한 번
     * 더 봐야 깨진 글이 조용히 목록에 실리지 않는다.
     *
     * NUL 은 그 자리에서 틀렸다는 뜻이다 — UTF-16 을 한 바이트 인코딩으로 읽으면
     * 글자마다 NUL 이 남는다.
     */
    private fun looksReadable(text: String): Boolean {
        if (text.isEmpty()) return false
        var odd = 0
        for (ch in text) {
            if (ch == '\uFFFD' || ch == '\u0000') return false
            if (ch < ' ' && ch != '\n' && ch != '\r' && ch != '\t') odd++
            else if (ch in '\uE000'..'\uF8FF') odd++ // 뜻이 정해지지 않은 자리
        }
        return odd * ODD_LIMIT <= text.length
    }

    private fun readDocx(uri: Uri): String {
        val input = contentResolver.openInputStream(uri)
            ?: throw DocError("Cannot open this Word file.")
        return readDocxStream(input)
    }

    private fun readDocxStream(input: InputStream): String {
        try {
            ZipInputStream(input).use { zip ->
                var entry = zip.nextEntry
                while (entry != null) {
                    if (entry.name == "word/document.xml") {
                        return parseDocxXml(zip.readBytes())
                    }
                    entry = zip.nextEntry
                }
            }
        } catch (e: DocError) {
            throw e
        } catch (e: Exception) {
            throw DocError("Cannot open this Word file — it may be damaged.")
        }
        throw DocError("Cannot open this Word file — it may be damaged.")
    }

    /** docx는 zip 안의 word/document.xml에 본문이 들어 있다 (문단 <w:p> 안에 <w:t> 텍스트 조각들) */
    private fun parseDocxXml(bytes: ByteArray): String {
        val factory = XmlPullParserFactory.newInstance()
        factory.isNamespaceAware = true
        val parser = factory.newPullParser()
        parser.setInput(ByteArrayInputStream(bytes), "UTF-8")

        val paragraphs = mutableListOf<String>()
        val sb = StringBuilder()
        var insideT = false
        var eventType = parser.eventType
        while (eventType != XmlPullParser.END_DOCUMENT) {
            when (eventType) {
                XmlPullParser.START_TAG -> {
                    if (parser.namespace == WORD_NS) {
                        when (parser.name) {
                            "p" -> sb.setLength(0)
                            "t" -> insideT = true
                            "br", "cr" -> sb.append("\n")
                            "tab" -> sb.append(" ")
                        }
                    }
                }
                XmlPullParser.TEXT -> {
                    if (insideT) sb.append(parser.text)
                }
                XmlPullParser.END_TAG -> {
                    if (parser.namespace == WORD_NS) {
                        when (parser.name) {
                            "t" -> insideT = false
                            "p" -> {
                                val line = sb.toString().trim()
                                if (line.isNotEmpty()) paragraphs.add(line)
                            }
                        }
                    }
                }
            }
            eventType = parser.next()
        }
        return paragraphs.joinToString("\n")
    }

    private fun stripHtml(text: String): String {
        var t = Regex("(?is)<(script|style)[^>]*>.*?</\\1>").replace(text, " ")
        t = Regex("(?i)<(br|/p|/div|/li|/h[1-6])[^>]*>").replace(t, "\n")
        t = Regex("<[^>]+>").replace(t, " ")
        return unescapeHtml(t)
    }

    private fun unescapeHtml(s: String): String {
        var t = Regex("&#x([0-9a-fA-F]+);").replace(s) { m ->
            runCatching { String(Character.toChars(m.groupValues[1].toInt(16))) }.getOrDefault(" ")
        }
        t = Regex("&#([0-9]+);").replace(t) { m ->
            runCatching { String(Character.toChars(m.groupValues[1].toInt())) }.getOrDefault(" ")
        }
        return t
            .replace("&nbsp;", " ")
            .replace("&amp;", "&")
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&quot;", "\"")
            .replace("&#39;", "'")
            .replace("&apos;", "'")
    }

    private fun stripRtf(text: String): String {
        if (!text.take(200).contains("\\rtf")) return text
        var t = Regex("\\\\'([0-9a-fA-F]{2})").replace(text, " ")
        t = Regex("\\\\[a-zA-Z]+-?\\d* ?").replace(t, " ")
        return t.replace("{", " ").replace("}", " ")
    }

    private fun tidyText(text: String): String {
        var t = text.replace("\r\n", "\n").replace("\r", "\n")
        t = Regex("[ \\t]+").replace(t, " ")
        t = Regex("\\n{3,}").replace(t, "\n\n") // 빈 줄이 너무 많으면 줄인다
        return t.trim()
    }

    companion object {
        /** 구글 문서·스프레드시트·슬라이드가 쓰는 종류 이름의 머리 */
        private const val GOOGLE_DOC_PREFIX = "application/vnd.google-apps"
        private const val MIME_TEXT = "text/plain"
        private const val MIME_HTML = "text/html"
        private const val MIME_CSV = "text/csv"
        private const val MIME_RTF = "application/rtf"
        private const val MIME_PDF = "application/pdf"
        /** PDF 에서 문단이 바뀌는 자리에 잠깐 세워 두는 표. 글에 나올 리 없는 글자다. */
        private const val PARA_MARK = "\u0001"
        private const val MIME_DOCX =
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        private const val WORD_NS = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        /** 감지기가 아무 말도 못 할 때 마지막으로 걸어 보는 것들 */
        private val FALLBACK_ENCODINGS = listOf("MS949", "EUC-KR", "UTF-16")

        /** 이상한 글자가 이 분의 일을 넘으면 잘못 푼 것으로 본다 */
        private const val ODD_LIMIT = 20

        /** 표 없는 UTF-16 인지 보려고 앞에서 훑는 바이트 수 */
        private const val UTF16_PROBE = 4096
        private const val MAX_CHARS = 300_000 // 너무 큰 파일은 잘라서 앱이 멈추지 않게 한다
    }
}

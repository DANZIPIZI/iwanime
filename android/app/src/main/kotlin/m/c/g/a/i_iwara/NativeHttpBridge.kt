package m.c.g.a.i_iwara

import android.util.Base64
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ServerSocket
import java.net.Socket
import java.net.URL
import java.net.URLDecoder
import java.security.SecureRandom
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Android 原生 Conscrypt TLS 1.3 + HTTP/2 网络与图片加速桥接服务：
 * - 完全复用 AOSP 内置 Conscrypt + OkHttp-backed HttpURLConnection（零额外 APK 体积）
 * - 为多站点 HTML/JSON 请求（POST /req）提供标准 Android TLS 1.3 + HTTP/2 连接池与自动重试，
 *   根治 Dart HTTP/1.1 BoringSSL 引起的 PornPics 断连（Connection closed before full header）及
 *   大量误判黄盾（WAF TLS 指纹拒绝）
 * - 为全部漫画/写真/单图 CDN（GET /img）提供零 UI 线程拷贝的 127.0.0.1 流式多路复用图片通道
 *   （HTTP/2 多流并发 + Keep-Alive 复用 + 瞬断自动重试 + 代理透传）
 */
class NativeHttpBridge(messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, CHANNEL)
    private val token: String = generateToken()
    private val running = AtomicBoolean(false)
    private val disposed = AtomicBoolean(false)

    @Volatile
    private var serverSocket: ServerSocket? = null

    @Volatile
    private var port: Int = 0

    private val workerExecutor: ExecutorService = Executors.newFixedThreadPool(20)
    private val preconnectExecutor: ExecutorService = Executors.newFixedThreadPool(2)
    private val preconnectedHosts = ConcurrentHashMap<String, Long>()

    init {
        // 调大 AOSP HttpURLConnection 全局持久连接池，避免高并发图床反复新建 TLS 握手
        try {
            System.setProperty("http.keepAlive", "true")
            System.setProperty("http.maxConnections", "24")
        } catch (_: Exception) {
        }
        channel.setMethodCallHandler(::onMethodCall)
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        disposed.set(true)
        running.set(false)
        try {
            serverSocket?.close()
        } catch (_: Exception) {
        }
        serverSocket = null
        port = 0
        preconnectedHosts.clear()
        workerExecutor.shutdownNow()
        preconnectExecutor.shutdownNow()
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "ensureStarted" -> {
                try {
                    val p = ensureServerStarted()
                    result.success(mapOf("port" to p, "token" to token))
                } catch (e: Exception) {
                    Log.w(TAG, "ensureStarted failed: ${e.message}")
                    result.success(null)
                }
            }
            "preconnect" -> {
                val rawUrl = call.argument<String>("url")?.trim().orEmpty()
                val proxy = call.argument<String>("proxy")?.trim()
                if (rawUrl.isNotEmpty()) {
                    schedulePreconnect(rawUrl, proxy)
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    @Synchronized
    private fun ensureServerStarted(): Int {
        if (port > 0 && running.get()) return port
        val ss = ServerSocket(0, 64, InetAddress.getByName("127.0.0.1"))
        ss.reuseAddress = true
        serverSocket = ss
        port = ss.localPort
        running.set(true)
        Thread({ acceptLoop(ss) }, "NativeHttpBridge-Accept").apply {
            isDaemon = true
            start()
        }
        Log.i(TAG, "NativeHttpBridge listening on 127.0.0.1:$port")
        return port
    }

    private fun acceptLoop(ss: ServerSocket) {
        while (running.get() && !disposed.get()) {
            try {
                val client = ss.accept()
                workerExecutor.execute { handleClient(client) }
            } catch (e: IOException) {
                if (running.get() && !disposed.get()) {
                    Log.w(TAG, "accept error: ${e.message}")
                }
                break
            }
        }
    }

    private fun handleClient(socket: Socket) {
        try {
            socket.soTimeout = 30_000
            socket.tcpNoDelay = true
            val input = BufferedInputStream(socket.getInputStream(), 16 * 1024)
            val output = BufferedOutputStream(socket.getOutputStream(), 32 * 1024)

            val requestLine = readLine(input) ?: return
            val parts = requestLine.split(" ")
            if (parts.size < 2) {
                writeSimpleError(output, 400, "Bad Request")
                return
            }
            val method = parts[0].uppercase(Locale.US)
            val rawTarget = parts[1]

            val headers = LinkedHashMap<String, String>()
            while (true) {
                val line = readLine(input) ?: break
                if (line.isEmpty()) break
                val colon = line.indexOf(':')
                if (colon > 0) {
                    val key = line.substring(0, colon).trim()
                    val value = line.substring(colon + 1).trim()
                    headers[key] = value
                }
            }

            val lowerHeaders = HashMap<String, String>(headers.size)
            for ((k, v) in headers) {
                lowerHeaders[k.lowercase(Locale.US)] = v
            }

            val path = rawTarget.substringBefore('?')
            val query = parseQuery(rawTarget.substringAfter('?', ""))
            val reqToken = lowerHeaders["x-bridge-token"] ?: query["token"]
            if (reqToken != token) {
                writeSimpleError(output, 403, "Forbidden")
                return
            }

            when {
                path == "/img" && (method == "GET" || method == "HEAD") -> {
                    handleImageStream(method, query, headers, lowerHeaders, output)
                }
                path == "/req" && method == "POST" -> {
                    val contentLength = lowerHeaders["content-length"]?.toIntOrNull() ?: 0
                    val bodyBytes = readExactBytes(input, contentLength)
                    handleJsonRelay(bodyBytes, output)
                }
                else -> writeSimpleError(output, 404, "Not Found")
            }
        } catch (e: Exception) {
            Log.d(TAG, "client error: ${e.message}")
        } finally {
            try {
                socket.close()
            } catch (_: Exception) {
            }
        }
    }

    private fun handleImageStream(
        method: String,
        query: Map<String, String>,
        rawHeaders: Map<String, String>,
        lowerHeaders: Map<String, String>,
        output: OutputStream
    ) {
        val targetUrl = lowerHeaders["x-target-url"] ?: query["url"]
        if (targetUrl.isNullOrBlank()) {
            writeSimpleError(output, 400, "Missing url")
            return
        }
        val proxySpec = lowerHeaders["x-app-proxy"] ?: query["proxy"]
        val forwardHeaders = LinkedHashMap<String, String>()
        for ((k, v) in rawHeaders) {
            val lk = k.lowercase(Locale.US)
            if (lk in HOP_BY_HOP_HEADERS || lk.startsWith("x-bridge-") || lk == "x-target-url" || lk == "x-app-proxy") {
                continue
            }
            forwardHeaders[k] = v
        }

        var conn: HttpURLConnection? = null
        try {
            val opened = openWithRetry(
                initialUrl = targetUrl,
                method = method,
                headers = forwardHeaders,
                body = null,
                followRedirects = true,
                connectTimeoutMs = 10_000,
                readTimeoutMs = 22_000,
                proxySpec = proxySpec,
                maxRetries = 1
            )
            conn = opened.conn
            val status = opened.statusCode
            val contentType = conn.contentType ?: "application/octet-stream"
            val contentLength = conn.contentLengthLong
            val etag = conn.getHeaderField("ETag")
            val cacheControl = conn.getHeaderField("Cache-Control")
            val lastModified = conn.getHeaderField("Last-Modified")
            val contentRange = conn.getHeaderField("Content-Range")
            val acceptRanges = conn.getHeaderField("Accept-Ranges")

            val upstreamStream: InputStream? = try {
                if (status in 200..399) conn.inputStream else conn.errorStream
            } catch (_: Exception) {
                conn.errorStream
            }

            val respHeader = StringBuilder()
                .append("HTTP/1.1 ").append(status).append(" ").append(reasonPhrase(status)).append("\r\n")
                .append("Content-Type: ").append(contentType).append("\r\n")
                .append("Connection: close\r\n")
            if (contentLength >= 0) {
                respHeader.append("Content-Length: ").append(contentLength).append("\r\n")
            }
            if (!etag.isNullOrEmpty()) respHeader.append("ETag: ").append(etag).append("\r\n")
            if (!cacheControl.isNullOrEmpty()) respHeader.append("Cache-Control: ").append(cacheControl).append("\r\n")
            if (!lastModified.isNullOrEmpty()) respHeader.append("Last-Modified: ").append(lastModified).append("\r\n")
            if (!contentRange.isNullOrEmpty()) respHeader.append("Content-Range: ").append(contentRange).append("\r\n")
            if (!acceptRanges.isNullOrEmpty()) respHeader.append("Accept-Ranges: ").append(acceptRanges).append("\r\n")
            respHeader.append("\r\n")

            output.write(respHeader.toString().toByteArray(Charsets.ISO_8859_1))

            if (method != "HEAD" && upstreamStream != null) {
                val buf = ByteArray(32 * 1024)
                upstreamStream.use { inp ->
                    while (true) {
                        val n = inp.read(buf)
                        if (n <= 0) break
                        output.write(buf, 0, n)
                    }
                }
            }
            output.flush()
        } catch (e: Exception) {
            try {
                writeSimpleError(output, 502, e.message ?: "Upstream image fetch failed")
            } catch (_: Exception) {
            }
        } finally {
            try {
                conn?.disconnect()
            } catch (_: Exception) {
            }
        }
    }

    private fun handleJsonRelay(reqBody: ByteArray, output: OutputStream) {
        val payload = try {
            JSONObject(String(reqBody, Charsets.UTF_8))
        } catch (e: Exception) {
            writeSimpleError(output, 400, "Invalid JSON")
            return
        }

        val url = payload.optString("url", "").trim()
        if (url.isEmpty()) {
            writeSimpleError(output, 400, "Missing url")
            return
        }
        val method = payload.optString("method", "GET").uppercase(Locale.US)
        val followRedirects = payload.optBoolean("followRedirects", true)
        val binary = payload.optBoolean("binary", false)
        val timeoutMs = payload.optInt("timeoutMs", 22_000).coerceIn(3_000, 60_000)
        val proxySpec = payload.optString("proxy", "").trim().takeIf { it.isNotEmpty() }

        val reqHeaders = LinkedHashMap<String, String>()
        val hdrObj = payload.optJSONObject("headers")
        if (hdrObj != null) {
            val keys = hdrObj.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                if (k.lowercase(Locale.US) == "accept-encoding") continue
                reqHeaders[k] = hdrObj.optString(k, "")
            }
        }

        val bodyBytes: ByteArray? = when {
            payload.has("bodyBase64") && !payload.isNull("bodyBase64") -> {
                Base64.decode(payload.getString("bodyBase64"), Base64.DEFAULT)
            }
            payload.has("body") && !payload.isNull("body") -> {
                payload.getString("body").toByteArray(Charsets.UTF_8)
            }
            else -> null
        }

        var conn: HttpURLConnection? = null
        try {
            val opened = openWithRetry(
                initialUrl = url,
                method = method,
                headers = reqHeaders,
                body = bodyBytes,
                followRedirects = followRedirects,
                connectTimeoutMs = minOf(12_000, timeoutMs),
                readTimeoutMs = timeoutMs,
                proxySpec = proxySpec,
                maxRetries = if (method == "GET" || method == "HEAD") 1 else 0
            )
            conn = opened.conn
            val status = opened.statusCode

            val respBytes = readBoundedResponse(conn, status, MAX_RELAY_BODY_BYTES)
            val respHeadersJson = JSONObject()
            val setCookiesArr = JSONArray()

            // Collect multi-value headers (Set-Cookie preserved individually)
            for ((k, values) in conn.headerFields) {
                if (k == null || values == null || values.isEmpty()) continue
                val lk = k.lowercase(Locale.US)
                if (lk == "set-cookie") {
                    for (sc in values) {
                        if (!sc.isNullOrEmpty()) setCookiesArr.put(sc)
                    }
                }
                respHeadersJson.put(lk, values.joinToString(", "))
            }

            val outJson = JSONObject().apply {
                put("statusCode", status)
                put("finalUrl", opened.finalUrl)
                put("headers", respHeadersJson)
                put("setCookies", setCookiesArr)
                if (binary) {
                    put("bodyBase64", Base64.encodeToString(respBytes, Base64.NO_WRAP))
                } else {
                    put("body", String(respBytes, Charsets.UTF_8))
                }
            }
            val jsonBytes = outJson.toString().toByteArray(Charsets.UTF_8)
            val respHeader = "HTTP/1.1 200 OK\r\n" +
                "Content-Type: application/json; charset=utf-8\r\n" +
                "Content-Length: ${jsonBytes.size}\r\n" +
                "Connection: close\r\n\r\n"
            output.write(respHeader.toByteArray(Charsets.ISO_8859_1))
            output.write(jsonBytes)
            output.flush()
        } catch (e: Exception) {
            val errJson = JSONObject().apply {
                put("error", e.message ?: e.javaClass.simpleName)
                put("errorType", e.javaClass.simpleName)
            }.toString().toByteArray(Charsets.UTF_8)
            val respHeader = "HTTP/1.1 502 Bad Gateway\r\n" +
                "Content-Type: application/json; charset=utf-8\r\n" +
                "Content-Length: ${errJson.size}\r\n" +
                "Connection: close\r\n\r\n"
            output.write(respHeader.toByteArray(Charsets.ISO_8859_1))
            output.write(errJson)
            output.flush()
        } finally {
            try {
                conn?.disconnect()
            } catch (_: Exception) {
            }
        }
    }

    private data class OpenedConn(
        val conn: HttpURLConnection,
        val statusCode: Int,
        val finalUrl: String
    )

    private fun openWithRetry(
        initialUrl: String,
        method: String,
        headers: Map<String, String>,
        body: ByteArray?,
        followRedirects: Boolean,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
        proxySpec: String?,
        maxRetries: Int
    ): OpenedConn {
        var attempt = 0
        var lastError: IOException? = null
        while (attempt <= maxRetries) {
            try {
                return openFollowingRedirects(
                    initialUrl = initialUrl,
                    method = method,
                    headers = headers,
                    body = body,
                    followRedirects = followRedirects,
                    connectTimeoutMs = connectTimeoutMs,
                    readTimeoutMs = readTimeoutMs,
                    proxySpec = proxySpec,
                    forceFreshConnection = attempt > 0
                )
            } catch (e: IOException) {
                lastError = e
                attempt++
                if (attempt > maxRetries) throw e
            }
        }
        throw lastError ?: IOException("Connection failed")
    }

    private fun openFollowingRedirects(
        initialUrl: String,
        method: String,
        headers: Map<String, String>,
        body: ByteArray?,
        followRedirects: Boolean,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
        proxySpec: String?,
        forceFreshConnection: Boolean
    ): OpenedConn {
        val javaProxy = parseProxy(proxySpec)
        var currentUrl = initialUrl
        var currentMethod = method
        var currentBody = body
        var hops = 0

        while (true) {
            val urlObj = URL(currentUrl)
            val conn = (if (javaProxy != null) {
                urlObj.openConnection(javaProxy)
            } else {
                urlObj.openConnection()
            }) as HttpURLConnection

            conn.requestMethod = currentMethod
            conn.instanceFollowRedirects = false
            conn.connectTimeout = connectTimeoutMs
            conn.readTimeout = readTimeoutMs
            conn.useCaches = false
            conn.doInput = true

            for ((k, v) in headers) {
                if (k.lowercase(Locale.US) == "accept-encoding") continue
                conn.setRequestProperty(k, v)
            }
            if (forceFreshConnection) {
                conn.setRequestProperty("Connection", "close")
            }

            if (currentBody != null && currentMethod != "GET" && currentMethod != "HEAD") {
                conn.doOutput = true
                conn.setFixedLengthStreamingMode(currentBody.size)
                conn.outputStream.use { os ->
                    os.write(currentBody)
                    os.flush()
                }
            }

            val status = try {
                conn.responseCode
            } catch (e: IOException) {
                conn.disconnect()
                throw e
            }

            if (followRedirects && status in REDIRECT_STATUSES && hops < MAX_REDIRECTS) {
                val loc = conn.getHeaderField("Location")
                if (!loc.isNullOrBlank()) {
                    val nextUrl = URL(urlObj, loc).toString()
                    conn.disconnect()
                    currentUrl = nextUrl
                    if (status == 301 || status == 302 || status == 303) {
                        if (currentMethod == "POST") {
                            currentMethod = "GET"
                            currentBody = null
                        }
                    }
                    hops++
                    continue
                }
            }

            return OpenedConn(conn, status, currentUrl)
        }
    }

    private fun readBoundedResponse(conn: HttpURLConnection, status: Int, maxBytes: Int): ByteArray {
        val stream = try {
            if (status in 200..399) conn.inputStream else conn.errorStream
        } catch (_: Exception) {
            conn.errorStream
        } ?: return ByteArray(0)

        val baos = ByteArrayOutputStream(16 * 1024)
        val buf = ByteArray(16 * 1024)
        stream.use { inp ->
            while (baos.size() < maxBytes) {
                val n = inp.read(buf, 0, minOf(buf.size, maxBytes - baos.size()))
                if (n <= 0) break
                baos.write(buf, 0, n)
            }
        }
        return baos.toByteArray()
    }

    private fun schedulePreconnect(rawUrl: String, proxySpec: String?) {
        val host = try {
            URL(rawUrl).host.lowercase(Locale.US)
        } catch (_: Exception) {
            return
        }
        if (host.isEmpty()) return
        val now = System.currentTimeMillis()
        val prev = preconnectedHosts[host] ?: 0L
        if (now - prev < 30_000L) return
        preconnectedHosts[host] = now

        preconnectExecutor.execute {
            var conn: HttpURLConnection? = null
            try {
                val urlObj = URL(rawUrl)
                val originUrl = URL("${urlObj.protocol}://${urlObj.authority}/")
                val javaProxy = parseProxy(proxySpec)
                conn = (if (javaProxy != null) {
                    originUrl.openConnection(javaProxy)
                } else {
                    originUrl.openConnection()
                }) as HttpURLConnection
                conn.requestMethod = "HEAD"
                conn.connectTimeout = 5_000
                conn.readTimeout = 5_000
                conn.instanceFollowRedirects = false
                conn.responseCode
                conn.inputStream?.close()
            } catch (_: Exception) {
            } finally {
                try {
                    conn?.disconnect()
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun parseProxy(spec: String?): Proxy? {
        if (spec.isNullOrBlank()) return null
        val cleaned = spec.trim()
            .removePrefix("http://")
            .removePrefix("https://")
            .substringBefore('/')
        val idx = cleaned.lastIndexOf(':')
        if (idx <= 0) return null
        val host = cleaned.substring(0, idx).trim()
        val port = cleaned.substring(idx + 1).trim().toIntOrNull() ?: return null
        if (host.isEmpty() || port !in 1..65535) return null
        return Proxy(Proxy.Type.HTTP, InetSocketAddress(host, port))
    }

    private fun readLine(input: InputStream): String? {
        val baos = ByteArrayOutputStream(128)
        var prev = -1
        while (true) {
            val b = input.read()
            if (b == -1) {
                return if (baos.size() == 0) null else String(baos.toByteArray(), Charsets.ISO_8859_1)
            }
            if (b == '\n'.code) {
                val bytes = baos.toByteArray()
                val len = if (prev == '\r'.code && bytes.isNotEmpty()) bytes.size - 1 else bytes.size
                return String(bytes, 0, len, Charsets.ISO_8859_1)
            }
            baos.write(b)
            prev = b
            if (baos.size() > 16 * 1024) throw IOException("Header line too long")
        }
    }

    private fun readExactBytes(input: InputStream, length: Int): ByteArray {
        if (length <= 0) return ByteArray(0)
        val safeLen = minOf(length, MAX_RELAY_BODY_BYTES)
        val out = ByteArray(safeLen)
        var off = 0
        while (off < safeLen) {
            val n = input.read(out, off, safeLen - off)
            if (n < 0) throw EOFException("Unexpected EOF reading request body")
            off += n
        }
        return out
    }

    private fun parseQuery(rawQuery: String): Map<String, String> {
        if (rawQuery.isEmpty()) return emptyMap()
        val map = HashMap<String, String>()
        for (pair in rawQuery.split('&')) {
            val eq = pair.indexOf('=')
            if (eq > 0) {
                val k = URLDecoder.decode(pair.substring(0, eq), "UTF-8")
                val v = URLDecoder.decode(pair.substring(eq + 1), "UTF-8")
                map[k] = v
            }
        }
        return map
    }

    private fun writeSimpleError(output: OutputStream, status: Int, message: String) {
        val body = message.toByteArray(Charsets.UTF_8)
        val header = "HTTP/1.1 $status ${reasonPhrase(status)}\r\n" +
            "Content-Type: text/plain; charset=utf-8\r\n" +
            "Content-Length: ${body.size}\r\n" +
            "Connection: close\r\n\r\n"
        output.write(header.toByteArray(Charsets.ISO_8859_1))
        output.write(body)
        output.flush()
    }

    private fun reasonPhrase(code: Int): String = when (code) {
        200 -> "OK"
        206 -> "Partial Content"
        301 -> "Moved Permanently"
        302 -> "Found"
        304 -> "Not Modified"
        400 -> "Bad Request"
        403 -> "Forbidden"
        404 -> "Not Found"
        429 -> "Too Many Requests"
        500 -> "Internal Server Error"
        502 -> "Bad Gateway"
        503 -> "Service Unavailable"
        else -> "HTTP"
    }

    companion object {
        private const val TAG = "NativeHttpBridge"
        private const val CHANNEL = "i_iwara/native_http"
        private const val MAX_REDIRECTS = 6
        private const val MAX_RELAY_BODY_BYTES = 24 * 1024 * 1024
        private val REDIRECT_STATUSES = setOf(301, 302, 303, 307, 308)
        private val HOP_BY_HOP_HEADERS = setOf(
            "host",
            "connection",
            "keep-alive",
            "proxy-authenticate",
            "proxy-authorization",
            "te",
            "trailers",
            "transfer-encoding",
            "upgrade",
            "accept-encoding",
            "content-length"
        )

        private fun generateToken(): String {
            val bytes = ByteArray(16)
            SecureRandom().nextBytes(bytes)
            return bytes.joinToString("") { "%02x".format(it) }
        }
    }
}

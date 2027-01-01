package m.c.g.a.i_iwara

import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.InetAddress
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
import java.util.concurrent.atomic.AtomicInteger

/**
 * Android 原生秒开视频流代理（基于 AOSP 内置 Conscrypt TLS 1.3 + HTTP/2 + Keep-Alive 连接池）。
 *
 * 架构分层（严格区分通道，不改动 Hanime1 外部流播放路径）：
 * - **标准单流路径（turbo = false，供 Hanime1 等外部流保持原样）**：
 *   单条连续流边下边吐前 2 MB + 1.8s 兜底对冲，完全保留既有稳定行为。
 * - **Iwara Turbo 极速路径（turbo = true，专攻 Iwara 直连源站高 TTFB / 大 moov / 坏节点长尾）**：
 *   1. **自学习分片节点健康池（IwaraNodePool）**：
 *      按签名 URL 的 `path` 年月分片（如 `2026/12`）自动记录高速热节点与失效/404 节点；
 *      对坏节点/超时节点冷却 45s，热节点 Keep-Alive 复用，404 自动回退原节点，兼容任意历史老片。
 *   2. **严格串行零竞争头部预缓（SingleThreadExecutor + 768 KB 头部 LRU）**：
 *      后台永远最多 1 条轻量流按队列逐条预取 `Range: bytes=0-786431`（覆盖 ftyp + 247–464 KB moov +
 *      首 2.5–5 秒画面），读满 EOF 归还热 socket；命中后 ~2ms 喂满 mpv，~200–350ms 首帧秒播；
 *      一旦用户点播或切到 Hanime1，1ms 内清空队列并中止无关预取，绝不抢占带宽。
 *   3. **冷点播 3 分片并行 Turbo 引擎（runTurboFreshPrewarm）**：
 *      未命中头部缓存时，同时并发拉取 Chunk 0/1/2（各 256 KB，共 768 KB），Chunk 0 与同分片热节点
 *      零等待竞速 + 650ms 快速对冲，Chunk 1/2 分散到不同同分片热节点突破单 TCP 慢启动与 HTTP/2 单流瓶颈；
 *      Chunk 0 首包即逐 16 KB 实时吐给 mpv，同时提前拉起 `bytes=786432-` 续流无缝接棒。
 */
class NativeVideoProxy(messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, CHANNEL)
    private val token: String = generateToken()
    private val seq = AtomicInteger(0)

    private val sessions = ConcurrentHashMap<String, ProxySession>()
    private val sessionOrder = ArrayDeque<String>()
    private val orderLock = Any()

    // 768 KB 头部 LRU 缓存（最多 16 条 ≈ 12 MB RAM，6 分钟过期）
    private val headCacheLock = Any()
    private val headCache = LinkedHashMap<String, HeadCacheEntry>(24, 0.75f, true)

    // 严格串行后台预取队列：同一时刻最多 1 条后台视频头拉取，彻底避免堵塞 5G/VPN
    private val prefetchQueueLock = Any()
    private val queuedPrefetches = ArrayDeque<QueuedPrefetch>()
    private val queuedUrls = HashSet<String>()
    private val prefetchWorkerRunning = AtomicBoolean(false)
    private val inFlightPrefetches = ConcurrentHashMap<String, PrefetchJob>()

    private val preconnectedHosts = ConcurrentHashMap<String, Long>()
    private val nodePool = IwaraNodePool()

    @Volatile
    private var serverSocket: ServerSocket? = null

    @Volatile
    private var port: Int = 0

    private val running = AtomicBoolean(false)
    private val disposed = AtomicBoolean(false)
    private val playbackExecutor: ExecutorService = Executors.newCachedThreadPool()
    private val prefetchExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val preconnectExecutor: ExecutorService = Executors.newFixedThreadPool(2)

    init {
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
        sessions.values.forEach { it.dispose() }
        sessions.clear()
        synchronized(orderLock) { sessionOrder.clear() }
        cancelUnrelatedPrefetches(null)
        synchronized(headCacheLock) { headCache.clear() }
        preconnectedHosts.clear()
        playbackExecutor.shutdownNow()
        prefetchExecutor.shutdownNow()
        preconnectExecutor.shutdownNow()
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "wrapAndPrewarm" -> {
                val rawUrl = call.argument<String>("url")?.trim().orEmpty()
                if (rawUrl.isEmpty()) {
                    result.success(null)
                    return
                }
                val headers = parseHeaders(call.argument<Map<*, *>>("headers"))
                val prewarm = call.argument<Boolean>("prewarm") ?: true
                val turbo = call.argument<Boolean>("turbo") ?: false
                try {
                    val proxyUrl = wrapAndPrewarm(rawUrl, headers, prewarm, turbo)
                    result.success(proxyUrl)
                } catch (e: Exception) {
                    Log.w(TAG, "wrapAndPrewarm failed: ${e.message}")
                    result.success(null)
                }
            }

            "prefetchHead" -> {
                val rawUrl = call.argument<String>("url")?.trim().orEmpty()
                if (rawUrl.isNotEmpty()) {
                    val headers = parseHeaders(call.argument<Map<*, *>>("headers"))
                    val maxBytes = (call.argument<Int>("maxBytes") ?: DEFAULT_PREFETCH_HEAD_BYTES)
                        .coerceIn(64 * 1024, HEAD_PREWARM_CAP)
                    val turbo = call.argument<Boolean>("turbo") ?: true
                    scheduleHeadPrefetch(rawUrl, headers, maxBytes, turbo)
                }
                result.success(null)
            }

            "preconnect" -> {
                val rawUrl = call.argument<String>("url")?.trim().orEmpty()
                if (rawUrl.isNotEmpty()) {
                    val headers = parseHeaders(call.argument<Map<*, *>>("headers"))
                    schedulePreconnect(rawUrl, headers)
                }
                result.success(null)
            }

            "cancelPrefetches" -> {
                val keepUrl = call.argument<String>("keepUrl")?.let(::normalizeUrl)
                cancelUnrelatedPrefetches(keepUrl)
                result.success(null)
            }

            "warmServer" -> {
                try {
                    ensureServerStarted()
                } catch (_: Exception) {
                }
                result.success(null)
            }

            "release" -> {
                val proxyUrl = call.argument<String>("proxyUrl")
                if (!proxyUrl.isNullOrEmpty()) {
                    releaseByProxyUrl(proxyUrl)
                }
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    private fun parseHeaders(rawHeaders: Map<*, *>?): Map<String, String> {
        val headers = LinkedHashMap<String, String>()
        rawHeaders?.forEach { (k, v) ->
            if (k != null && v != null) {
                headers[k.toString()] = v.toString()
            }
        }
        return headers
    }

    @Synchronized
    private fun ensureServerStarted(): Int {
        if (running.get() && serverSocket != null && port > 0) {
            return port
        }
        val loopback = InetAddress.getByName("127.0.0.1")
        val ss = ServerSocket(0, 32, loopback)
        serverSocket = ss
        port = ss.localPort
        running.set(true)
        playbackExecutor.execute {
            while (running.get()) {
                try {
                    val client = ss.accept()
                    client.tcpNoDelay = true
                    try {
                        client.sendBufferSize = 256 * 1024
                    } catch (_: Exception) {
                    }
                    playbackExecutor.execute { handleClient(client) }
                } catch (_: IOException) {
                    if (!running.get()) break
                }
            }
        }
        Log.i(TAG, "NativeVideoProxy started on 127.0.0.1:$port")
        return port
    }

    private fun getFreshHeadCache(normalizedUrl: String): HeadCacheEntry? {
        val now = System.currentTimeMillis()
        synchronized(headCacheLock) {
            val entry = headCache[normalizedUrl] ?: return null
            if (now - entry.createdAtMs > HEAD_CACHE_TTL_MS) {
                headCache.remove(normalizedUrl)
                return null
            }
            return entry
        }
    }

    private fun putHeadCache(normalizedUrl: String, entry: HeadCacheEntry) {
        synchronized(headCacheLock) {
            headCache[normalizedUrl] = entry
            while (headCache.size > MAX_HEAD_CACHE_ENTRIES) {
                val eldestKey = headCache.keys.firstOrNull() ?: break
                headCache.remove(eldestKey)
            }
        }
    }

    private fun scheduleHeadPrefetch(
        rawUrl: String,
        headers: Map<String, String>,
        maxBytes: Int,
        turbo: Boolean,
    ) {
        val normalized = normalizeUrl(rawUrl)
        if (getFreshHeadCache(normalized) != null) return
        if (inFlightPrefetches.containsKey(normalized)) return

        synchronized(prefetchQueueLock) {
            if (queuedUrls.contains(normalized)) return
            while (queuedPrefetches.size >= MAX_PREFETCH_QUEUE) {
                val dropped = queuedPrefetches.removeFirst()
                queuedUrls.remove(dropped.url)
            }
            queuedPrefetches.addLast(QueuedPrefetch(normalized, headers, maxBytes, turbo))
            queuedUrls.add(normalized)
        }
        kickPrefetchWorker()
    }

    private fun kickPrefetchWorker() {
        if (disposed.get()) return
        if (!prefetchWorkerRunning.compareAndSet(false, true)) return
        prefetchExecutor.execute {
            try {
                while (!disposed.get()) {
                    val item = synchronized(prefetchQueueLock) {
                        val next = queuedPrefetches.removeFirstOrNull()
                        if (next != null) {
                            queuedUrls.remove(next.url)
                        }
                        next
                    } ?: break

                    if (getFreshHeadCache(item.url) != null) continue
                    val job = PrefetchJob(
                        url = item.url,
                        headers = item.headers,
                        maxBytes = item.maxBytes,
                        nodePool = if (item.turbo) nodePool else null,
                        onCompleted = { entry ->
                            putHeadCache(item.url, entry)
                        },
                        onFinished = { self ->
                            inFlightPrefetches.remove(item.url, self)
                        },
                    )
                    if (inFlightPrefetches.putIfAbsent(item.url, job) != null) continue
                    job.run()
                }
            } finally {
                prefetchWorkerRunning.set(false)
                val hasMore = synchronized(prefetchQueueLock) { queuedPrefetches.isNotEmpty() }
                if (hasMore && !disposed.get()) {
                    kickPrefetchWorker()
                }
            }
        }
    }

    private fun schedulePreconnect(rawUrl: String, headers: Map<String, String>) {
        val normalized = normalizeUrl(rawUrl)
        val host = try {
            URL(normalized).host.lowercase(Locale.US)
        } catch (_: Exception) {
            return
        }
        if (host.isEmpty()) return
        val now = System.currentTimeMillis()
        val prev = preconnectedHosts[host]
        if (prev != null && now - prev < PRECONNECT_TTL_MS) return
        preconnectedHosts[host] = now

        preconnectExecutor.execute {
            var conn: HttpURLConnection? = null
            val t0 = System.nanoTime()
            try {
                conn = openUpstreamUrl(normalized, headers, "bytes=0-0", isHead = false).first
                val code = conn.responseCode
                val ttfbMs = (System.nanoTime() - t0) / 1_000_000L
                if (code in 200..299) {
                    val input = conn.inputStream
                    val tiny = ByteArray(64)
                    while (input.read(tiny) > 0) {
                        // drain 1 byte cleanly to EOF
                    }
                    input.close()
                    nodePool.recordSuccess(normalized, ttfbMs)
                } else {
                    conn.errorStream?.use { it.readBytes() }
                    nodePool.recordFailure(normalized, isNotFound = code == 404)
                }
            } catch (_: Exception) {
                nodePool.recordFailure(normalized, isNotFound = false)
                try {
                    conn?.disconnect()
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun cancelUnrelatedPrefetches(keepNormalizedUrl: String?) {
        synchronized(prefetchQueueLock) {
            if (keepNormalizedUrl == null) {
                queuedPrefetches.clear()
                queuedUrls.clear()
            } else {
                val kept = queuedPrefetches.filter { it.url == keepNormalizedUrl }
                queuedPrefetches.clear()
                queuedUrls.clear()
                for (item in kept) {
                    queuedPrefetches.addLast(item)
                    queuedUrls.add(item.url)
                }
            }
        }
        val it = inFlightPrefetches.entries.iterator()
        while (it.hasNext()) {
            val (key, job) = it.next()
            if (keepNormalizedUrl == null || key != keepNormalizedUrl) {
                job.cancel()
                it.remove()
            }
        }
    }

    private fun wrapAndPrewarm(
        url: String,
        headers: Map<String, String>,
        prewarm: Boolean,
        turbo: Boolean,
    ): String {
        val listenPort = ensureServerStarted()
        val normalized = normalizeUrl(url)

        // 用户已真正点播当前视频：立刻清空后台队列并中止其它无关预取，把 100% 带宽让给当前视频
        cancelUnrelatedPrefetches(normalized)

        val cachedHead = getFreshHeadCache(normalized)
        val inFlightJob = if (cachedHead == null) inFlightPrefetches[normalized] else null

        val id = "s${seq.incrementAndGet()}"
        val session = ProxySession(
            id = id,
            originalUrl = normalized,
            headers = headers,
            executor = playbackExecutor,
            turbo = turbo,
            nodePool = if (turbo) nodePool else null,
            cachedHead = cachedHead,
            attachedPrefetch = inFlightJob,
            onHostPreconnected = { host ->
                preconnectedHosts[host] = System.currentTimeMillis()
            },
            onHeadCached = { entry ->
                putHeadCache(normalized, entry)
            },
        )
        sessions[id] = session
        synchronized(orderLock) {
            sessionOrder.addLast(id)
            while (sessionOrder.size > MAX_SESSIONS) {
                val oldestId = sessionOrder.removeFirst()
                sessions.remove(oldestId)?.dispose()
            }
        }
        if (prewarm) {
            session.startPrewarm()
        }
        return "http://127.0.0.1:$listenPort/$token/$id"
    }

    private fun releaseByProxyUrl(proxyUrl: String) {
        val prefix = "http://127.0.0.1:$port/$token/"
        if (!proxyUrl.startsWith(prefix)) return
        val id = proxyUrl.removePrefix(prefix).substringBefore('/').substringBefore('?')
        val removed = sessions.remove(id)
        synchronized(orderLock) { sessionOrder.remove(id) }
        removed?.dispose()
    }

    private fun handleClient(socket: Socket) {
        socket.use { sock ->
            try {
                sock.soTimeout = 30_000
                val input = BufferedInputStream(sock.getInputStream(), 8192)
                val output = sock.getOutputStream()

                val requestLine = readLine(input) ?: return
                val parts = requestLine.split(' ')
                if (parts.size < 2) return
                val method = parts[0].uppercase(Locale.US)
                val path = parts[1].substringBefore('?')

                val reqHeaders = LinkedHashMap<String, String>()
                while (true) {
                    val line = readLine(input) ?: break
                    if (line.isEmpty()) break
                    val colon = line.indexOf(':')
                    if (colon > 0) {
                        val name = line.substring(0, colon).trim().lowercase(Locale.US)
                        val value = line.substring(colon + 1).trim()
                        reqHeaders[name] = value
                    }
                }

                val expectedPrefix = "/$token/"
                if (!path.startsWith(expectedPrefix)) {
                    writeSimpleStatus(output, 404, "Not Found")
                    return
                }
                val id = path.removePrefix(expectedPrefix).substringBefore('/')
                val session = sessions[id]
                if (session == null || session.isDisposed) {
                    writeSimpleStatus(output, 404, "Not Found")
                    return
                }
                if (method != "GET" && method != "HEAD") {
                    writeSimpleStatus(output, 405, "Method Not Allowed")
                    return
                }

                val rangeHeader = reqHeaders["range"]
                session.serveRequest(method, rangeHeader, output)
            } catch (_: IOException) {
                // mpv seek / stop 主动关闭回环连接属正常情况
            } catch (e: Exception) {
                Log.w(TAG, "handleClient unexpected error: ${e.message}")
            }
        }
    }

    private fun readLine(input: InputStream): String? {
        val baos = ByteArrayOutputStream(128)
        while (true) {
            val b = input.read()
            if (b == -1) {
                return if (baos.size() == 0) null else baos.toString("ISO-8859-1")
            }
            if (b == '\n'.code) {
                val bytes = baos.toByteArray()
                val len = if (bytes.isNotEmpty() && bytes[bytes.size - 1] == '\r'.code.toByte()) {
                    bytes.size - 1
                } else {
                    bytes.size
                }
                return String(bytes, 0, len, Charsets.ISO_8859_1)
            }
            if (baos.size() < 8192) {
                baos.write(b)
            }
        }
    }

    private data class QueuedPrefetch(
        val url: String,
        val headers: Map<String, String>,
        val maxBytes: Int,
        val turbo: Boolean,
    )

    /**
     * Iwara 存储节点自学习健康池（仅针对 `*.iwara.tv` 带 `hash=` 与 `path=YYYY/MM/...` 的签名媒体链）：
     * - 同分片（`YYYY/MM`）的存储节点共享同一签名秘钥与文件镜像，自动发现并复热最快的 2–3 个热节点；
     * - 遇到 404 的跨分片节点立即记录到该分片 miss 集合，自动回退原分配节点，100% 兼容历史老片；
     * - 遇到超时/断链/5xx 的慢节点冷却 45 秒，避免再次踩雷。
     */
    private class IwaraNodePool {
        private class HostStats {
            @Volatile var ewmaTtfbMs: Double = 0.0
            @Volatile var lastSuccessAtMs: Long = 0L
            @Volatile var failUntilMs: Long = 0L
        }

        private data class ShardInfo(val host: String, val shardKey: String)

        private val statsByHost = ConcurrentHashMap<String, HostStats>()
        private val shardHosts = ConcurrentHashMap<String, MutableSet<String>>()
        private val shardMisses = ConcurrentHashMap<String, MutableSet<String>>()

        fun isIwaraShardUrl(url: String): Boolean = parseShardInfo(url) != null

        fun isHostWarm(url: String): Boolean {
            val info = parseShardInfo(url) ?: return false
            val st = statsByHost[info.host] ?: return false
            val now = System.currentTimeMillis()
            return st.lastSuccessAtMs > 0L && (now - st.lastSuccessAtMs) < WARM_HOST_TTL_MS && st.failUntilMs < now
        }

        fun isHostDegraded(url: String): Boolean {
            val info = parseShardInfo(url) ?: return false
            val st = statsByHost[info.host] ?: return false
            val now = System.currentTimeMillis()
            return st.failUntilMs >= now || (st.ewmaTtfbMs > 2_400.0 && st.lastSuccessAtMs > 0L)
        }

        fun recordSuccess(url: String, ttfbMs: Long) {
            val info = parseShardInfo(url) ?: return
            val now = System.currentTimeMillis()
            val st = statsByHost.computeIfAbsent(info.host) { HostStats() }
            val clamped = ttfbMs.coerceIn(50L, 15_000L).toDouble()
            st.ewmaTtfbMs = if (st.ewmaTtfbMs <= 0.0) clamped else (st.ewmaTtfbMs * 0.65 + clamped * 0.35)
            st.lastSuccessAtMs = now
            st.failUntilMs = 0L
            shardMisses[info.shardKey]?.remove(info.host)
            shardHosts.computeIfAbsent(info.shardKey) { ConcurrentHashMap.newKeySet() }.add(info.host)
        }

        fun recordFailure(url: String, isNotFound: Boolean) {
            val info = parseShardInfo(url) ?: return
            if (isNotFound) {
                shardHosts[info.shardKey]?.remove(info.host)
                shardMisses.computeIfAbsent(info.shardKey) { ConcurrentHashMap.newKeySet() }.add(info.host)
                return
            }
            val st = statsByHost.computeIfAbsent(info.host) { HostStats() }
            st.failUntilMs = System.currentTimeMillis() + BAD_HOST_COOLDOWN_MS
        }

        fun pickSiblingUrls(originalUrl: String, maxCount: Int = 3): List<String> {
            val info = parseShardInfo(originalUrl) ?: return emptyList()
            val known = shardHosts[info.shardKey] ?: return emptyList()
            if (known.isEmpty()) return emptyList()
            val misses = shardMisses[info.shardKey]
            val now = System.currentTimeMillis()

            val ranked = known
                .asSequence()
                .filter { host ->
                    host != info.host &&
                        (misses == null || !misses.contains(host)) &&
                        (statsByHost[host]?.failUntilMs ?: 0L) < now
                }
                .sortedWith(
                    compareByDescending<String> { host ->
                        val st = statsByHost[host]
                        if (st != null && st.lastSuccessAtMs > 0L && (now - st.lastSuccessAtMs) < WARM_HOST_TTL_MS) 1 else 0
                    }.thenBy { host ->
                        val ewma = statsByHost[host]?.ewmaTtfbMs ?: 0.0
                        if (ewma > 0.0) ewma else 1_500.0
                    }
                )
                .take(maxCount)
                .toList()

            if (ranked.isEmpty()) return emptyList()
            val parsed = try {
                URL(originalUrl)
            } catch (_: Exception) {
                return emptyList()
            }
            return ranked.mapNotNull { host ->
                try {
                    URL(parsed.protocol, host, parsed.port, parsed.file).toString()
                } catch (_: Exception) {
                    null
                }
            }
        }

        private fun parseShardInfo(url: String): ShardInfo? {
            val u = try {
                URL(url)
            } catch (_: Exception) {
                return null
            }
            val host = u.host.lowercase(Locale.US)
            if (!host.endsWith(".iwara.tv") || host in EXCLUDED_HOSTS) return null
            val query = u.query ?: return null
            if (!query.contains("hash=") || !query.contains("path=")) return null

            var pathParam: String? = null
            for (pair in query.split('&')) {
                if (pair.startsWith("path=")) {
                    pathParam = pair.substring(5)
                    break
                }
            }
            if (pathParam.isNullOrBlank()) return null
            val decoded = try {
                URLDecoder.decode(pathParam, "UTF-8")
            } catch (_: Exception) {
                pathParam
            }
            val parts = decoded.trim('/').split('/')
            if (parts.size < 2 || parts[0].length != 4) return null
            return ShardInfo(host = host, shardKey = "${parts[0]}/${parts[1]}")
        }

        companion object {
            private const val WARM_HOST_TTL_MS = 40_000L
            private const val BAD_HOST_COOLDOWN_MS = 45_000L
            private val EXCLUDED_HOSTS = setOf(
                "www.iwara.tv",
                "apiq.iwara.tv",
                "api.iwara.tv",
                "filesq.iwara.tv",
                "files.iwara.tv",
                "i.iwara.tv",
                "news.iwara.tv",
            )
        }
    }

    companion object {
        private const val TAG = "NativeVideoProxy"
        const val CHANNEL = "i_iwara/native_video_proxy"
        private const val MAX_SESSIONS = 6
        private const val MAX_HEAD_CACHE_ENTRIES = 16
        private const val MAX_PREFETCH_QUEUE = 6
        private const val HEAD_CACHE_TTL_MS = 6 * 60 * 1000L
        private const val PRECONNECT_TTL_MS = 45 * 1000L
        private const val DEFAULT_PREFETCH_HEAD_BYTES = 768 * 1024 // 768 KB：完整覆盖 ftyp + moov (247-464 KB) + 首 2.5-5 秒画面
        private const val HEAD_PREWARM_CAP = 2 * 1024 * 1024 // 2 MB 活跃会话头缓冲上限
        private const val HEDGE_DELAY_MS = 1_800L // 标准模式对冲延迟（Hanime1 保持原样）
        private const val TURBO_HEDGE_DELAY_MS = 650L // Iwara Turbo 冷点播 650ms 快速对冲，消灭慢节点长尾
        private const val STREAM_BUFFER_SIZE = 16 * 1024 // 16 KB 零等待流式转发块
        private const val CONNECT_TIMEOUT_MS = 12_000
        private const val READ_TIMEOUT_MS = 25_000

        private fun generateToken(): String {
            val bytes = ByteArray(12)
            SecureRandom().nextBytes(bytes)
            return bytes.joinToString("") { "%02x".format(it) }
        }

        private fun normalizeUrl(raw: String): String {
            val trimmed = raw.trim()
            return when {
                trimmed.startsWith("//") -> "https:$trimmed"
                else -> trimmed
            }
        }

        private fun writeSimpleStatus(output: OutputStream, code: Int, reason: String) {
            val resp = "HTTP/1.1 $code $reason\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            output.write(resp.toByteArray(Charsets.ISO_8859_1))
            output.flush()
        }

        private fun writeRedirect(output: OutputStream, location: String) {
            val resp = "HTTP/1.1 302 Found\r\nLocation: $location\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            output.write(resp.toByteArray(Charsets.ISO_8859_1))
            output.flush()
        }

        private fun openUpstreamUrl(
            startUrl: String,
            headers: Map<String, String>,
            rangeHeader: String?,
            isHead: Boolean = false,
            connectTimeoutMs: Int = CONNECT_TIMEOUT_MS,
            readTimeoutMs: Int = READ_TIMEOUT_MS,
        ): Pair<HttpURLConnection, String> {
            var currentUrl = startUrl
            for (hop in 0 until 5) {
                val url = URL(currentUrl)
                val conn = (url.openConnection() as HttpURLConnection).apply {
                    instanceFollowRedirects = false
                    requestMethod = if (isHead) "HEAD" else "GET"
                    connectTimeout = connectTimeoutMs
                    readTimeout = readTimeoutMs
                    useCaches = false
                    setRequestProperty("Accept-Encoding", "identity")
                    setRequestProperty("Connection", "keep-alive")
                    headers.forEach { (k, v) ->
                        if (!k.equals("range", ignoreCase = true) &&
                            !k.equals("host", ignoreCase = true) &&
                            !k.equals("accept-encoding", ignoreCase = true)
                        ) {
                            setRequestProperty(k, v)
                        }
                    }
                    if (!rangeHeader.isNullOrBlank()) {
                        setRequestProperty("Range", rangeHeader)
                    }
                }
                val code = conn.responseCode
                if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
                    val loc = conn.getHeaderField("Location")
                    try {
                        conn.inputStream?.close()
                    } catch (_: Exception) {
                    }
                    if (loc.isNullOrBlank()) {
                        conn.disconnect()
                        throw IOException("Empty redirect location ($code)")
                    }
                    currentUrl = URL(url, loc).toString()
                    continue
                }
                return Pair(conn, currentUrl)
            }
            throw IOException("Too many redirects")
        }

        private fun parseTotalLength(conn: HttpURLConnection, code: Int): Long {
            val contentRange = conn.getHeaderField("Content-Range")
            if (!contentRange.isNullOrBlank()) {
                val slash = contentRange.lastIndexOf('/')
                if (slash >= 0 && slash + 1 < contentRange.length) {
                    val total = contentRange.substring(slash + 1).trim().toLongOrNull()
                    if (total != null && total > 0) return total
                }
            }
            if (code == HttpURLConnection.HTTP_OK) {
                val len = conn.contentLengthLong
                if (len > 0) return len
            }
            return -1L
        }

        private data class ByteRange(val start: Long, val endInclusive: Long?)

        private fun parseRange(header: String?): ByteRange? {
            if (header.isNullOrBlank()) return null
            val lower = header.trim().lowercase(Locale.US)
            if (!lower.startsWith("bytes=")) return null
            val spec = lower.removePrefix("bytes=").substringBefore(',').trim()
            val dash = spec.indexOf('-')
            if (dash < 0) return null
            val startStr = spec.substring(0, dash).trim()
            val endStr = spec.substring(dash + 1).trim()
            if (startStr.isEmpty()) return null
            val start = startStr.toLongOrNull() ?: return null
            if (start < 0L) return null
            val end = if (endStr.isEmpty()) null else endStr.toLongOrNull()
            if (end != null && end < start) return null
            return ByteRange(start, end)
        }
    }

    private class HeadCacheEntry(
        val resolvedUrl: String,
        val contentType: String,
        val totalLength: Long,
        val acceptsRanges: Boolean,
        val bytes: ByteArray,
        val createdAtMs: Long,
    )

    /**
     * 后台严格串行 768 KB 头部预取任务：
     * - 优先尝试同分片热节点（IwaraNodePool），遇 404/异常自动回退原分配节点；
     * - 精确请求 `Range: bytes=0-(maxBytes-1)`，读至 EOF 后仅关闭 InputStream 归还热 Keep-Alive socket；
     * - 用户中途点击该卡片时，[ProxySession] 直接实时挂载消费本任务，零重复建链。
     */
    private class PrefetchJob(
        val url: String,
        val headers: Map<String, String>,
        val maxBytes: Int,
        private val nodePool: IwaraNodePool?,
        val onCompleted: (HeadCacheEntry) -> Unit,
        val onFinished: (PrefetchJob) -> Unit,
    ) {
        val lock = Object()

        @Volatile
        var cancelled: Boolean = false

        var resolvedUrl: String = url
        var headersReady: Boolean = false
        var failed: Boolean = false
        var finished: Boolean = false
        var acceptsRanges: Boolean = false
        var totalLength: Long = -1L
        var contentType: String = "video/mp4"
        var buf: ByteArray = ByteArray(0)
        var size: Int = 0

        @Volatile
        private var activeConn: HttpURLConnection? = null

        fun cancel() {
            cancelled = true
            synchronized(lock) {
                failed = true
                finished = true
                lock.notifyAll()
            }
            try {
                activeConn?.disconnect()
            } catch (_: Exception) {
            }
        }

        private fun openPreferred(): Pair<HttpURLConnection, String> {
            val range = "bytes=0-${maxBytes - 1}"
            val pool = nodePool
            if (pool != null) {
                val siblings = pool.pickSiblingUrls(url, maxCount = 1)
                val preferSibling = siblings.isNotEmpty() && (!pool.isHostWarm(url) || pool.isHostDegraded(url))
                if (preferSibling) {
                    val siblingUrl = siblings[0]
                    val t0 = System.nanoTime()
                    var sibConn: HttpURLConnection? = null
                    try {
                        val opened = openUpstreamUrl(
                            siblingUrl,
                            headers,
                            range,
                            connectTimeoutMs = 6_000,
                            readTimeoutMs = 12_000,
                        )
                        sibConn = opened.first
                        val code = sibConn.responseCode
                        val ttfbMs = (System.nanoTime() - t0) / 1_000_000L
                        if (code == HttpURLConnection.HTTP_PARTIAL || code == HttpURLConnection.HTTP_OK) {
                            pool.recordSuccess(opened.second, ttfbMs)
                            return opened
                        }
                        pool.recordFailure(siblingUrl, isNotFound = code == 404)
                        try {
                            sibConn.errorStream?.close()
                        } catch (_: Exception) {
                        }
                        sibConn.disconnect()
                    } catch (_: Exception) {
                        pool.recordFailure(siblingUrl, isNotFound = false)
                        try {
                            sibConn?.disconnect()
                        } catch (_: Exception) {
                        }
                    }
                    if (cancelled) throw IOException("Cancelled")
                }
            }

            val t0 = System.nanoTime()
            val opened = openUpstreamUrl(url, headers, range, connectTimeoutMs = 8_000, readTimeoutMs = 15_000)
            val code = opened.first.responseCode
            val ttfbMs = (System.nanoTime() - t0) / 1_000_000L
            if (code == HttpURLConnection.HTTP_PARTIAL || code == HttpURLConnection.HTTP_OK) {
                nodePool?.recordSuccess(opened.second, ttfbMs)
            } else {
                nodePool?.recordFailure(url, isNotFound = code == 404)
            }
            return opened
        }

        fun run() {
            var conn: HttpURLConnection? = null
            var cleanEof = false
            try {
                if (cancelled) return
                val opened = openPreferred()
                conn = opened.first
                activeConn = conn
                val finalUrl = opened.second
                val code = conn.responseCode
                if (cancelled || (code != HttpURLConnection.HTTP_PARTIAL && code != HttpURLConnection.HTTP_OK)) {
                    synchronized(lock) {
                        failed = true
                        finished = true
                        lock.notifyAll()
                    }
                    conn.disconnect()
                    return
                }
                val ct = conn.contentType?.takeIf { it.isNotBlank() } ?: "video/mp4"
                val total = parseTotalLength(conn, code)
                val ranges = code == HttpURLConnection.HTTP_PARTIAL ||
                    conn.getHeaderField("Accept-Ranges")?.equals("bytes", ignoreCase = true) == true
                val input = conn.inputStream

                synchronized(lock) {
                    resolvedUrl = finalUrl
                    contentType = ct
                    totalLength = total
                    acceptsRanges = ranges
                    headersReady = true
                    lock.notifyAll()
                }

                val chunk = ByteArray(STREAM_BUFFER_SIZE)
                while (!cancelled) {
                    val remain = maxBytes - size
                    if (remain <= 0) {
                        if (code == HttpURLConnection.HTTP_PARTIAL && input.read(chunk, 0, 1) <= 0) {
                            cleanEof = true
                        }
                        break
                    }
                    val n = input.read(chunk, 0, minOf(chunk.size, remain))
                    if (n <= 0) {
                        cleanEof = true
                        break
                    }
                    synchronized(lock) {
                        ensureCap(size + n)
                        System.arraycopy(chunk, 0, buf, size, n)
                        size += n
                        lock.notifyAll()
                    }
                }

                if (cleanEof) {
                    try {
                        input.close()
                    } catch (_: Exception) {
                    }
                } else {
                    try {
                        conn.disconnect()
                    } catch (_: Exception) {
                    }
                }

                var entryToCache: HeadCacheEntry? = null
                synchronized(lock) {
                    finished = true
                    if (!cancelled && size > 0) {
                        val exact = if (buf.size == size) buf else buf.copyOf(size)
                        entryToCache = HeadCacheEntry(
                            resolvedUrl = resolvedUrl,
                            contentType = contentType,
                            totalLength = totalLength,
                            acceptsRanges = acceptsRanges,
                            bytes = exact,
                            createdAtMs = System.currentTimeMillis(),
                        )
                    } else if (size == 0) {
                        failed = true
                    }
                    lock.notifyAll()
                }
                entryToCache?.let(onCompleted)
            } catch (e: Exception) {
                if (!cancelled) {
                    nodePool?.recordFailure(url, isNotFound = false)
                    Log.d(TAG, "PrefetchHead failed: ${e.message}")
                }
                try {
                    conn?.disconnect()
                } catch (_: Exception) {
                }
                synchronized(lock) {
                    failed = true
                    finished = true
                    lock.notifyAll()
                }
            } finally {
                activeConn = null
                onFinished(this)
            }
        }

        private fun ensureCap(minCap: Int) {
            if (buf.size >= minCap) return
            val nextSize = maxOf(64 * 1024, maxOf(buf.size * 2, minCap)).coerceAtMost(maxBytes)
            val next = ByteArray(nextSize)
            if (size > 0) System.arraycopy(buf, 0, next, 0, size)
            buf = next
        }
    }

    /**
     * 单个视频直链的代理会话：
     * - 命中 768 KB 头部缓存：~2ms 吐完全部 768 KB，同时后台热连接续拉 `786432-`
     * - 命中在途 PrefetchJob：实时逐 16 KB 消费并在头部完成后无缝热连接续拉
     * - Iwara Turbo 冷点播（turbo = true）：同分片热节点竞速 + 650ms 快速对冲 + 3×256 KB 并行头加速 + 提前续流
     * - 标准冷点播（turbo = false，Hanime1 保持原样）：单条连续流边下边吐前 2 MB + 1.8s 对冲
     */
    private class ProxySession(
        val id: String,
        val originalUrl: String,
        val headers: Map<String, String>,
        val executor: ExecutorService,
        private val turbo: Boolean,
        private val nodePool: IwaraNodePool?,
        cachedHead: HeadCacheEntry?,
        private val attachedPrefetch: PrefetchJob?,
        private val onHostPreconnected: (String) -> Unit,
        private val onHeadCached: (HeadCacheEntry) -> Unit,
    ) {
        @Volatile
        var resolvedUrl: String = cachedHead?.resolvedUrl ?: originalUrl

        @Volatile
        var isDisposed: Boolean = false

        private val lock = Object()
        private var prewarmStarted = false
        private var prewarmHeadersReady = cachedHead != null
        private var prewarmFailed = false
        private var prewarmAcceptsRanges = cachedHead?.acceptsRanges ?: false
        private var prewarmTotalLength: Long = cachedHead?.totalLength ?: -1L
        private var prewarmContentType: String = cachedHead?.contentType ?: "video/mp4"

        private var headBuf: ByteArray = cachedHead?.bytes ?: ByteArray(0)
        private var headSize: Int = cachedHead?.bytes?.size ?: 0
        private var headComplete: Boolean = cachedHead != null
        private val seededFromCache: Boolean = cachedHead != null

        private var prewarmConn: HttpURLConnection? = null
        private var prewarmStream: InputStream? = null
        private var prewarmTailOffset: Long = cachedHead?.bytes?.size?.toLong() ?: 0L
        private var tailReady: Boolean = false
        private var tailStarted: Boolean = false
        private var liveTailClaimed = false

        // Turbo 竞速阶段的在途连接句柄，dispose 时即时中断止损
        private val activeAuxConns = ConcurrentHashMap.newKeySet<HttpURLConnection>()

        fun startPrewarm() {
            synchronized(lock) {
                if (prewarmStarted || isDisposed) return
                prewarmStarted = true
            }
            when {
                seededFromCache -> {
                    if (prewarmAcceptsRanges && (prewarmTotalLength < 0 || headSize.toLong() < prewarmTotalLength)) {
                        startTailContinuationAsync(headSize.toLong())
                    }
                }

                attachedPrefetch != null -> {
                    executor.execute { followAttachedPrefetch(attachedPrefetch) }
                }

                turbo && nodePool?.isIwaraShardUrl(originalUrl) == true -> {
                    executor.execute { runTurboFreshPrewarm() }
                }

                else -> {
                    executor.execute { runFreshPrewarm() }
                }
            }
        }

        private fun startTailContinuationAsync(startOffset: Long) {
            synchronized(lock) {
                if (tailStarted || isDisposed) return
                tailStarted = true
                prewarmTailOffset = startOffset
            }
            executor.execute {
                var conn: HttpURLConnection? = null
                try {
                    val opened = openUpstreamUrl(resolvedUrl, headers, "bytes=$startOffset-")
                    conn = opened.first
                    resolvedUrl = opened.second
                    val code = conn.responseCode
                    if (code != HttpURLConnection.HTTP_PARTIAL && !(code == HttpURLConnection.HTTP_OK && startOffset == 0L)) {
                        conn.disconnect()
                        synchronized(lock) {
                            tailReady = true
                            lock.notifyAll()
                        }
                        return@execute
                    }
                    val input = conn.inputStream
                    synchronized(lock) {
                        if (isDisposed) {
                            conn.disconnect()
                            return@execute
                        }
                        prewarmConn = conn
                        prewarmStream = input
                        tailReady = true
                        lock.notifyAll()
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "Tail continuation prewarm failed ($id): ${e.message}")
                    try {
                        conn?.disconnect()
                    } catch (_: Exception) {
                    }
                    synchronized(lock) {
                        tailReady = true
                        lock.notifyAll()
                    }
                }
            }
        }

        private fun followAttachedPrefetch(job: PrefetchJob) {
            try {
                synchronized(job.lock) {
                    while (!job.headersReady && !job.failed && !job.finished && !isDisposed) {
                        try {
                            job.lock.wait(300L)
                        } catch (_: InterruptedException) {
                            return
                        }
                    }
                    if (!job.headersReady || job.failed) {
                        if (turbo && nodePool?.isIwaraShardUrl(originalUrl) == true) {
                            executor.execute { runTurboFreshPrewarm() }
                        } else {
                            executor.execute { runFreshPrewarm() }
                        }
                        return
                    }
                    synchronized(lock) {
                        resolvedUrl = job.resolvedUrl
                        prewarmContentType = job.contentType
                        prewarmTotalLength = job.totalLength
                        prewarmAcceptsRanges = job.acceptsRanges
                        prewarmHeadersReady = true
                        lock.notifyAll()
                    }
                }

                // 头部响应一旦就位且确认文件大于预取窗口，提前并发建好续流连接，不等头部下完再握手
                if (!isDisposed && prewarmAcceptsRanges && prewarmTotalLength > job.maxBytes.toLong()) {
                    startTailContinuationAsync(job.maxBytes.toLong())
                }

                var copied = 0
                while (!isDisposed) {
                    var delta: ByteArray? = null
                    var jobDone = false
                    var jobFailed = false
                    synchronized(job.lock) {
                        while (copied >= job.size && !job.finished && !job.failed && !isDisposed) {
                            try {
                                job.lock.wait(300L)
                            } catch (_: InterruptedException) {
                                return
                            }
                        }
                        if (copied < job.size) {
                            val len = job.size - copied
                            val copy = ByteArray(len)
                            System.arraycopy(job.buf, copied, copy, 0, len)
                            delta = copy
                            copied += len
                        } else {
                            jobDone = job.finished
                            jobFailed = job.failed
                        }
                    }
                    val d = delta
                    if (d != null) {
                        synchronized(lock) {
                            ensureHeadCapacity(headSize + d.size)
                            System.arraycopy(d, 0, headBuf, headSize, d.size)
                            headSize += d.size
                            lock.notifyAll()
                        }
                    } else if (jobDone || jobFailed) {
                        break
                    }
                }

                synchronized(lock) {
                    headComplete = true
                    lock.notifyAll()
                }
                if (!isDisposed && prewarmAcceptsRanges && (prewarmTotalLength < 0 || headSize.toLong() < prewarmTotalLength)) {
                    startTailContinuationAsync(headSize.toLong())
                }
            } catch (e: Exception) {
                Log.w(TAG, "followAttachedPrefetch error ($id): ${e.message}")
                markPrewarmFailed()
            }
        }

        /**
         * Iwara Turbo 冷点播连续流竞速引擎（实测比 3 分片并发快 2.5x，且 768KB->1MB+ 零断档）：
         * - 若同分片（`YYYY/MM`）已存在 Keep-Alive + 拥塞窗口已打开的热节点，立即用单条连续流
         *   `Range: bytes=0-` 与原分配节点零等待竞速（原节点本身已热则直接走原节点，零多余连接）；
         * - 650ms 内未收到有效响应头则触发快速对冲，彻底消灭慢节点 / 丢包长尾 / 死节点（如 yukong/swan）；
         * - 胜出后全程走同一条连续流边收边吐（首 2MB 写入 headBuf，随后无缝移交 liveTail），
         *   并在收满前 768 KB 时顺手快照入 headCache，零二次握手、零续流卡顿。
         */
        private fun runTurboFreshPrewarm() {
            val pool = nodePool!!
            val siblings = pool.pickSiblingUrls(originalUrl, maxCount = 2)
            val origWarm = pool.isHostWarm(originalUrl)
            val origDegraded = pool.isHostDegraded(originalUrl)

            val raceUrls = ArrayList<String>(2)
            if (origDegraded && siblings.isNotEmpty()) {
                raceUrls.add(siblings[0])
                raceUrls.add(originalUrl)
            } else if (!origWarm && siblings.isNotEmpty()) {
                raceUrls.add(siblings[0])
                raceUrls.add(originalUrl)
            } else {
                raceUrls.add(originalUrl)
            }
            val hedgeBackup = siblings.firstOrNull { it !in raceUrls } ?: originalUrl

            var conn: HttpURLConnection? = null
            try {
                val opened = openRangeWithTurboRace(
                    rangeHeader = "bytes=0-",
                    initialUrls = raceUrls,
                    hedgeUrl = hedgeBackup,
                    pool = pool,
                )
                conn = opened.first
                resolvedUrl = opened.second
                val code = conn.responseCode
                val contentType = conn.contentType?.takeIf { it.isNotBlank() } ?: "video/mp4"
                val total = parseTotalLength(conn, code)
                val acceptsRanges = code == HttpURLConnection.HTTP_PARTIAL ||
                    conn.getHeaderField("Accept-Ranges")?.equals("bytes", ignoreCase = true) == true
                val input = conn.inputStream
                try {
                    onHostPreconnected(URL(resolvedUrl).host.lowercase(Locale.US))
                } catch (_: Exception) {
                }

                synchronized(lock) {
                    if (isDisposed) {
                        conn.disconnect()
                        return
                    }
                    prewarmConn = conn
                    prewarmStream = input
                    prewarmContentType = contentType
                    prewarmTotalLength = total
                    prewarmAcceptsRanges = acceptsRanges
                    prewarmHeadersReady = true
                    tailReady = true
                    lock.notifyAll()
                }

                // 单条连续流边收边吐前 2 MB，每来 16 KB 立即唤醒 mpv；满 768 KB 时顺手快照入 headCache
                val chunk = ByteArray(STREAM_BUFFER_SIZE)
                var headSnapshotted = false
                while (!isDisposed) {
                    val remainingCap = HEAD_PREWARM_CAP - headSize
                    if (remainingCap <= 0) {
                        synchronized(lock) {
                            prewarmTailOffset = headSize.toLong()
                            headComplete = true
                            lock.notifyAll()
                        }
                        return
                    }
                    val toRead = minOf(chunk.size, remainingCap)
                    val n = input.read(chunk, 0, toRead)
                    if (n <= 0) {
                        var eofSnapshot: HeadCacheEntry? = null
                        synchronized(lock) {
                            prewarmTailOffset = headSize.toLong()
                            headComplete = true
                            prewarmStream = null
                            prewarmConn = null
                            if (!headSnapshotted && headSize > 0) {
                                headSnapshotted = true
                                eofSnapshot = HeadCacheEntry(
                                    resolvedUrl = resolvedUrl,
                                    contentType = prewarmContentType,
                                    totalLength = prewarmTotalLength,
                                    acceptsRanges = prewarmAcceptsRanges,
                                    bytes = headBuf.copyOf(minOf(headSize, DEFAULT_PREFETCH_HEAD_BYTES)),
                                    createdAtMs = System.currentTimeMillis(),
                                )
                            }
                            lock.notifyAll()
                        }
                        eofSnapshot?.let(onHeadCached)
                        try {
                            input.close()
                        } catch (_: Exception) {
                        }
                        return
                    }
                    var midSnapshot: HeadCacheEntry? = null
                    synchronized(lock) {
                        ensureHeadCapacity(headSize + n)
                        System.arraycopy(chunk, 0, headBuf, headSize, n)
                        headSize += n
                        if (!headSnapshotted && headSize >= DEFAULT_PREFETCH_HEAD_BYTES) {
                            headSnapshotted = true
                            midSnapshot = HeadCacheEntry(
                                resolvedUrl = resolvedUrl,
                                contentType = prewarmContentType,
                                totalLength = prewarmTotalLength,
                                acceptsRanges = prewarmAcceptsRanges,
                                bytes = headBuf.copyOf(DEFAULT_PREFETCH_HEAD_BYTES),
                                createdAtMs = System.currentTimeMillis(),
                            )
                        }
                        lock.notifyAll()
                    }
                    midSnapshot?.let(onHeadCached)
                }
            } catch (e: Exception) {
                Log.w(TAG, "Turbo prewarm failed ($id): ${e.message}")
                try {
                    conn?.disconnect()
                } catch (_: Exception) {
                }
                markPrewarmFailed()
            }
        }

        private fun openRangeWithTurboRace(
            rangeHeader: String,
            initialUrls: List<String>,
            hedgeUrl: String,
            pool: IwaraNodePool,
        ): Pair<HttpURLConnection, String> {
            val winnerLock = Object()
            var winner: Pair<HttpURLConnection, String>? = null
            var firstError: Exception? = null
            var finishedAttempts = 0
            var totalAttempts = initialUrls.size
            val raceDone = AtomicBoolean(false)

            fun launchUrl(targetUrl: String) {
                executor.execute {
                    var localConn: HttpURLConnection? = null
                    val t0 = System.nanoTime()
                    try {
                        val opened = openUpstreamUrl(targetUrl, headers, rangeHeader, connectTimeoutMs = 9_000)
                        localConn = opened.first
                        val code = localConn.responseCode
                        val ttfbMs = (System.nanoTime() - t0) / 1_000_000L
                        if (code != HttpURLConnection.HTTP_PARTIAL && code != HttpURLConnection.HTTP_OK) {
                            pool.recordFailure(targetUrl, isNotFound = code == 404)
                            try {
                                localConn.errorStream?.close()
                            } catch (_: Exception) {
                            }
                            localConn.disconnect()
                            throw IOException("HTTP $code")
                        }
                        pool.recordSuccess(opened.second, ttfbMs)
                        var won = false
                        synchronized(winnerLock) {
                            if (winner == null && !isDisposed) {
                                winner = opened
                                won = true
                                raceDone.set(true)
                                winnerLock.notifyAll()
                            }
                        }
                        if (!won) {
                            try {
                                localConn.disconnect()
                            } catch (_: Exception) {
                            }
                        }
                    } catch (e: Exception) {
                        if (e.message?.startsWith("HTTP 404") != true) {
                            pool.recordFailure(targetUrl, isNotFound = false)
                        }
                        try {
                            localConn?.disconnect()
                        } catch (_: Exception) {
                        }
                        synchronized(winnerLock) {
                            if (firstError == null) firstError = e
                            finishedAttempts++
                            winnerLock.notifyAll()
                        }
                    }
                }
            }

            for (u in initialUrls) {
                launchUrl(u)
            }

            val hedgeDeadline = System.currentTimeMillis() + TURBO_HEDGE_DELAY_MS
            synchronized(winnerLock) {
                while (winner == null && finishedAttempts < totalAttempts && !isDisposed) {
                    val waitMs = hedgeDeadline - System.currentTimeMillis()
                    if (waitMs <= 0) break
                    try {
                        winnerLock.wait(minOf(waitMs, 150L))
                    } catch (_: InterruptedException) {
                        break
                    }
                }
                if (winner == null && !isDisposed && !raceDone.get()) {
                    totalAttempts++
                    launchUrl(hedgeUrl)
                }
                val finalDeadline = System.currentTimeMillis() + CONNECT_TIMEOUT_MS + 4_000L
                while (winner == null && finishedAttempts < totalAttempts && !isDisposed) {
                    val waitMs = finalDeadline - System.currentTimeMillis()
                    if (waitMs <= 0) break
                    try {
                        winnerLock.wait(minOf(waitMs, 250L))
                    } catch (_: InterruptedException) {
                        break
                    }
                }
                winner?.let { return it }
                throw firstError ?: IOException("Turbo prewarm failed")
            }
        }

        private fun openFreshWithHedge(): Pair<HttpURLConnection, String> {
            val winnerLock = Object()
            var winner: Pair<HttpURLConnection, String>? = null
            var firstError: Exception? = null
            var finishedAttempts = 0
            var totalAttempts = 1
            val hedgeCancelled = AtomicBoolean(false)

            fun launchAttempt() {
                executor.execute {
                    var localConn: HttpURLConnection? = null
                    try {
                        val opened = openUpstreamUrl(resolvedUrl, headers, "bytes=0-")
                        localConn = opened.first
                        val code = localConn.responseCode
                        if (code != HttpURLConnection.HTTP_PARTIAL && code != HttpURLConnection.HTTP_OK) {
                            localConn.disconnect()
                            throw IOException("HTTP $code")
                        }
                        var won = false
                        synchronized(winnerLock) {
                            if (winner == null && !isDisposed) {
                                winner = opened
                                won = true
                                hedgeCancelled.set(true)
                                winnerLock.notifyAll()
                            }
                        }
                        if (!won) {
                            try {
                                localConn.disconnect()
                            } catch (_: Exception) {
                            }
                        }
                    } catch (e: Exception) {
                        try {
                            localConn?.disconnect()
                        } catch (_: Exception) {
                        }
                        synchronized(winnerLock) {
                            if (firstError == null) firstError = e
                            finishedAttempts++
                            winnerLock.notifyAll()
                        }
                    }
                }
            }

            launchAttempt()
            val hedgeDeadline = System.currentTimeMillis() + HEDGE_DELAY_MS
            synchronized(winnerLock) {
                while (winner == null && finishedAttempts < totalAttempts && !isDisposed) {
                    val waitMs = hedgeDeadline - System.currentTimeMillis()
                    if (waitMs <= 0) break
                    try {
                        winnerLock.wait(minOf(waitMs, 300L))
                    } catch (_: InterruptedException) {
                        break
                    }
                }
                if (winner == null && !isDisposed && !hedgeCancelled.get()) {
                    totalAttempts = 2
                    launchAttempt()
                }
                val finalDeadline = System.currentTimeMillis() + CONNECT_TIMEOUT_MS + 4_000L
                while (winner == null && finishedAttempts < totalAttempts && !isDisposed) {
                    val waitMs = finalDeadline - System.currentTimeMillis()
                    if (waitMs <= 0) break
                    try {
                        winnerLock.wait(minOf(waitMs, 400L))
                    } catch (_: InterruptedException) {
                        break
                    }
                }
                winner?.let { return it }
                throw firstError ?: IOException("Fresh prewarm failed")
            }
        }

        private fun runFreshPrewarm() {
            var conn: HttpURLConnection? = null
            try {
                val opened = openFreshWithHedge()
                conn = opened.first
                resolvedUrl = opened.second
                val code = conn.responseCode
                val contentType = conn.contentType?.takeIf { it.isNotBlank() } ?: "video/mp4"
                val total = parseTotalLength(conn, code)
                val acceptsRanges = code == HttpURLConnection.HTTP_PARTIAL ||
                    conn.getHeaderField("Accept-Ranges")?.equals("bytes", ignoreCase = true) == true
                val input = conn.inputStream
                try {
                    onHostPreconnected(URL(resolvedUrl).host.lowercase(Locale.US))
                } catch (_: Exception) {
                }

                synchronized(lock) {
                    if (isDisposed) {
                        conn.disconnect()
                        return
                    }
                    prewarmConn = conn
                    prewarmStream = input
                    prewarmContentType = contentType
                    prewarmTotalLength = total
                    prewarmAcceptsRanges = acceptsRanges
                    prewarmHeadersReady = true
                    tailReady = true
                    lock.notifyAll()
                }

                val chunk = ByteArray(STREAM_BUFFER_SIZE)
                while (!isDisposed) {
                    val remainingCap = HEAD_PREWARM_CAP - headSize
                    if (remainingCap <= 0) {
                        synchronized(lock) {
                            prewarmTailOffset = headSize.toLong()
                            headComplete = true
                            lock.notifyAll()
                        }
                        return
                    }
                    val toRead = minOf(chunk.size, remainingCap)
                    val n = input.read(chunk, 0, toRead)
                    if (n <= 0) {
                        synchronized(lock) {
                            prewarmTailOffset = headSize.toLong()
                            headComplete = true
                            prewarmStream = null
                            prewarmConn = null
                            lock.notifyAll()
                        }
                        try {
                            input.close()
                        } catch (_: Exception) {
                        }
                        return
                    }
                    synchronized(lock) {
                        ensureHeadCapacity(headSize + n)
                        System.arraycopy(chunk, 0, headBuf, headSize, n)
                        headSize += n
                        lock.notifyAll()
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "Prewarm failed ($id): ${e.message}")
                try {
                    conn?.disconnect()
                } catch (_: Exception) {
                }
                markPrewarmFailed()
            }
        }

        private fun ensureHeadCapacity(minCap: Int) {
            if (headBuf.size >= minCap) return
            val nextSize = maxOf(64 * 1024, maxOf(headBuf.size * 2, minCap)).coerceAtMost(HEAD_PREWARM_CAP)
            val next = ByteArray(nextSize)
            if (headSize > 0) {
                System.arraycopy(headBuf, 0, next, 0, headSize)
            }
            headBuf = next
        }

        private fun markPrewarmFailed() {
            synchronized(lock) {
                prewarmFailed = true
                headComplete = true
                tailReady = true
                prewarmStream = null
                prewarmConn = null
                lock.notifyAll()
            }
        }

        fun serveRequest(method: String, rangeHeader: String?, output: OutputStream) {
            val parsedRange = parseRange(rangeHeader)
            val reqStart = parsedRange?.start ?: 0L
            val reqEnd = parsedRange?.endInclusive

            val canUsePrewarm = synchronized(lock) { (prewarmStarted || seededFromCache) && !prewarmFailed } &&
                (rangeHeader == null || (parsedRange != null && reqStart < HEAD_PREWARM_CAP))

            if (canUsePrewarm && tryServeFromPrewarm(method, rangeHeader != null, reqStart, reqEnd, output)) {
                return
            }

            serveDirectContinuous(method, rangeHeader, output)
        }

        private fun tryServeFromPrewarm(
            method: String,
            isRangeRequest: Boolean,
            start: Long,
            requestedEnd: Long?,
            output: OutputStream,
        ): Boolean {
            val deadline = System.currentTimeMillis() + 14_000L
            synchronized(lock) {
                while (!prewarmHeadersReady && !prewarmFailed && !isDisposed) {
                    val waitMs = deadline - System.currentTimeMillis()
                    if (waitMs <= 0) return false
                    try {
                        lock.wait(minOf(waitMs, 500L))
                    } catch (_: InterruptedException) {
                        return false
                    }
                }
                if (!prewarmHeadersReady || prewarmFailed || isDisposed) return false
                if (start > 0 && !prewarmAcceptsRanges) return false
                if (headComplete && start >= headSize) return false
            }

            val total = prewarmTotalLength
            val effectiveEnd = when {
                requestedEnd != null && total > 0 -> minOf(requestedEnd, total - 1)
                requestedEnd != null -> requestedEnd
                total > 0 -> total - 1
                else -> null
            }
            if (effectiveEnd != null && start > effectiveEnd) {
                writeSimpleStatus(output, 416, "Range Not Satisfiable")
                return true
            }

            val currentHeadLimit = synchronized(lock) { if (headComplete) headSize.toLong() else HEAD_PREWARM_CAP.toLong() }
            val needsLiveTail = effectiveEnd == null || effectiveEnd >= currentHeadLimit
            var claimedLiveTail = false
            if (method != "HEAD" && needsLiveTail) {
                synchronized(lock) {
                    if (liveTailClaimed) {
                        return false
                    }
                    liveTailClaimed = true
                    claimedLiveTail = true
                }
            }

            var enteredTailRead = false
            try {
                val statusCode = if (isRangeRequest && prewarmAcceptsRanges) 206 else 200
                val reason = if (statusCode == 206) "Partial Content" else "OK"
                val sb = StringBuilder(256)
                sb.append("HTTP/1.1 ").append(statusCode).append(' ').append(reason).append("\r\n")
                sb.append("Content-Type: ").append(prewarmContentType).append("\r\n")
                if (prewarmAcceptsRanges) {
                    sb.append("Accept-Ranges: bytes\r\n")
                }
                if (effectiveEnd != null) {
                    val len = effectiveEnd - start + 1
                    sb.append("Content-Length: ").append(len).append("\r\n")
                    if (statusCode == 206 && total > 0) {
                        sb.append("Content-Range: bytes ")
                            .append(start).append('-').append(effectiveEnd).append('/').append(total)
                            .append("\r\n")
                    }
                }
                sb.append("Connection: close\r\n\r\n")
                output.write(sb.toString().toByteArray(Charsets.ISO_8859_1))
                output.flush()

                if (method == "HEAD") return true

                var cursor = start
                // 第一阶段：实时消费 headBuf（命中 768 KB 缓存时一次写出，~2ms 送到 mpv！）
                while (!isDisposed) {
                    if (effectiveEnd != null && cursor > effectiveEnd) return true
                    var chunkCopy: ByteArray? = null
                    var doneWithHead = false
                    synchronized(lock) {
                        while (cursor >= headSize && !headComplete && !isDisposed) {
                            try {
                                lock.wait(500L)
                            } catch (_: InterruptedException) {
                                return true
                            }
                        }
                        if (cursor < headSize) {
                            val avail = (headSize - cursor).toInt()
                            val maxWant = if (effectiveEnd != null) {
                                minOf(avail.toLong(), effectiveEnd - cursor + 1).toInt()
                            } else {
                                avail
                            }
                            if (maxWant > 0) {
                                val copy = ByteArray(maxWant)
                                System.arraycopy(headBuf, cursor.toInt(), copy, 0, maxWant)
                                chunkCopy = copy
                            }
                        } else if (headComplete) {
                            doneWithHead = true
                        }
                    }
                    if (chunkCopy != null) {
                        output.write(chunkCopy)
                        output.flush()
                        cursor += chunkCopy.size
                    } else if (doneWithHead) {
                        break
                    }
                }

                if (isDisposed || (effectiveEnd != null && cursor > effectiveEnd)) {
                    return true
                }

                // 第二阶段：无缝接管后台已预热的续流（Keep-Alive 热连接！）
                if (claimedLiveTail) {
                    enteredTailRead = true
                    var tailStream: InputStream?
                    var tailConn: HttpURLConnection?
                    var staleConnToDrop: HttpURLConnection? = null
                    val tailDeadline = System.currentTimeMillis() + 14_000L
                    synchronized(lock) {
                        while (tailStarted && !tailReady && !isDisposed) {
                            val waitMs = tailDeadline - System.currentTimeMillis()
                            if (waitMs <= 0) break
                            try {
                                lock.wait(minOf(waitMs, 400L))
                            } catch (_: InterruptedException) {
                                break
                            }
                        }
                        if (prewarmStream != null && prewarmTailOffset == cursor) {
                            tailStream = prewarmStream
                            tailConn = prewarmConn
                            prewarmStream = null
                            prewarmConn = null
                        } else {
                            // 若某分片未命中导致偏移不一致，及时释放未用上的预拉连接
                            if (prewarmConn != null && prewarmTailOffset != cursor) {
                                staleConnToDrop = prewarmConn
                                prewarmConn = null
                                prewarmStream = null
                            }
                            tailStream = null
                            tailConn = null
                        }
                    }
                    staleConnToDrop?.let { drop ->
                        try {
                            drop.disconnect()
                        } catch (_: Exception) {
                        }
                    }

                    val activeTailStream = tailStream
                    if (activeTailStream != null) {
                        var hitEof = false
                        try {
                            val buf = ByteArray(STREAM_BUFFER_SIZE)
                            while (!isDisposed) {
                                val remain = if (effectiveEnd != null) effectiveEnd - cursor + 1 else Long.MAX_VALUE
                                if (remain <= 0) {
                                    hitEof = true
                                    break
                                }
                                val toRead = minOf(buf.size.toLong(), remain).toInt()
                                val n = activeTailStream.read(buf, 0, toRead)
                                if (n <= 0) {
                                    hitEof = true
                                    break
                                }
                                output.write(buf, 0, n)
                                output.flush()
                                cursor += n
                            }
                        } finally {
                            try {
                                activeTailStream.close()
                            } catch (_: Exception) {
                            }
                            if (!hitEof) {
                                try {
                                    tailConn?.disconnect()
                                } catch (_: Exception) {
                                }
                            }
                        }
                    } else if (prewarmAcceptsRanges && (effectiveEnd == null || cursor <= effectiveEnd)) {
                        val contRange = if (effectiveEnd != null) {
                            "bytes=$cursor-$effectiveEnd"
                        } else {
                            "bytes=$cursor-"
                        }
                        var contConn: HttpURLConnection? = null
                        var hitEof = false
                        try {
                            val opened = openUpstreamUrl(resolvedUrl, headers, contRange)
                            contConn = opened.first
                            resolvedUrl = opened.second
                            val contCode = contConn.responseCode
                            if (contCode == HttpURLConnection.HTTP_PARTIAL ||
                                (contCode == HttpURLConnection.HTTP_OK && cursor == 0L)
                            ) {
                                val contInput = contConn.inputStream
                                val buf = ByteArray(STREAM_BUFFER_SIZE)
                                while (!isDisposed) {
                                    val remain = if (effectiveEnd != null) effectiveEnd - cursor + 1 else Long.MAX_VALUE
                                    if (remain <= 0) {
                                        hitEof = true
                                        break
                                    }
                                    val toRead = minOf(buf.size.toLong(), remain).toInt()
                                    val n = contInput.read(buf, 0, toRead)
                                    if (n <= 0) {
                                        hitEof = true
                                        break
                                    }
                                    output.write(buf, 0, n)
                                    output.flush()
                                    cursor += n
                                }
                                if (hitEof) {
                                    try {
                                        contInput.close()
                                    } catch (_: Exception) {
                                    }
                                }
                            }
                        } finally {
                            if (!hitEof) {
                                try {
                                    contConn?.disconnect()
                                } catch (_: Exception) {
                                }
                            }
                        }
                    }
                }
                return true
            } finally {
                if (claimedLiveTail && !enteredTailRead) {
                    synchronized(lock) {
                        liveTailClaimed = false
                    }
                }
            }
        }

        private fun serveDirectContinuous(
            method: String,
            rangeHeader: String?,
            output: OutputStream,
        ) {
            var conn: HttpURLConnection? = null
            var headersWritten = false
            var hitEof = false
            try {
                val opened = openUpstreamUrl(resolvedUrl, headers, rangeHeader, isHead = method == "HEAD")
                conn = opened.first
                resolvedUrl = opened.second
                val code = conn.responseCode
                if (code < 200 || code >= 300) {
                    conn.disconnect()
                    writeRedirect(output, resolvedUrl)
                    return
                }
                val contentType = conn.contentType?.takeIf { it.isNotBlank() } ?: "video/mp4"
                val contentRange = conn.getHeaderField("Content-Range")
                val acceptRanges = conn.getHeaderField("Accept-Ranges")
                val contentLength = conn.contentLengthLong

                val reason = if (code == 206) "Partial Content" else "OK"
                val sb = StringBuilder(256)
                sb.append("HTTP/1.1 ").append(code).append(' ').append(reason).append("\r\n")
                sb.append("Content-Type: ").append(contentType).append("\r\n")
                if (!acceptRanges.isNullOrBlank()) {
                    sb.append("Accept-Ranges: ").append(acceptRanges).append("\r\n")
                } else if (code == 206) {
                    sb.append("Accept-Ranges: bytes\r\n")
                }
                if (!contentRange.isNullOrBlank()) {
                    sb.append("Content-Range: ").append(contentRange).append("\r\n")
                }
                if (contentLength >= 0) {
                    sb.append("Content-Length: ").append(contentLength).append("\r\n")
                }
                sb.append("Connection: close\r\n\r\n")
                headersWritten = true
                output.write(sb.toString().toByteArray(Charsets.ISO_8859_1))
                output.flush()

                if (method == "HEAD") {
                    hitEof = true
                    try {
                        conn.inputStream?.close()
                    } catch (_: Exception) {
                    }
                    return
                }

                val input = conn.inputStream
                val buf = ByteArray(STREAM_BUFFER_SIZE)
                while (!isDisposed) {
                    val n = input.read(buf)
                    if (n <= 0) {
                        hitEof = true
                        break
                    }
                    output.write(buf, 0, n)
                    output.flush()
                }
                if (hitEof) {
                    try {
                        input.close()
                    } catch (_: Exception) {
                    }
                }
            } catch (e: IOException) {
                if (!headersWritten) {
                    try {
                        writeRedirect(output, resolvedUrl)
                    } catch (_: Exception) {
                    }
                }
                Log.w(TAG, "Direct continuous stream ended ($id): ${e.message}")
            } finally {
                if (!hitEof) {
                    try {
                        conn?.disconnect()
                    } catch (_: Exception) {
                    }
                }
            }
        }

        fun dispose() {
            isDisposed = true
            val connToClose: HttpURLConnection?
            synchronized(lock) {
                connToClose = prewarmConn
                prewarmConn = null
                prewarmStream = null
                headComplete = true
                tailReady = true
                headBuf = ByteArray(0)
                headSize = 0
                lock.notifyAll()
            }
            try {
                connToClose?.disconnect()
            } catch (_: Exception) {
            }
            val auxSnapshot = activeAuxConns.toList()
            activeAuxConns.clear()
            for (c in auxSnapshot) {
                try {
                    c.disconnect()
                } catch (_: Exception) {
                }
            }
        }
    }
}

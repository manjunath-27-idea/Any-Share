package com.peershare.peershare_app.core

import android.util.Base64
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.nio.charset.StandardCharsets
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.SSLContext
import javax.net.ssl.X509TrustManager

data class ApiResponse(
    val statusCode: Int,
    val body: ByteArray,
    val deviceId: String,
    val headers: Map<String, String> = emptyMap(),
) {
    val isOk: Boolean get() = statusCode in 200..299

    val json: JSONObject
        get() {
            if (body.isEmpty()) return JSONObject()
            val text = String(body, StandardCharsets.UTF_8).trim()
            if (text.isEmpty()) return JSONObject()
            return try {
                JSONObject(text)
            } catch (_: Exception) {
                JSONObject()
            }
        }
}

class ApiException(
    override val message: String,
    val statusCode: Int? = null,
) : Exception(message)

fun signedPayload(
    method: String,
    path: String,
    timestamp: String,
    nonce: String,
    body: ByteArray,
    bodyDigest: String? = null,
): String = "$method\n$path\n$timestamp\n$nonce\n${bodyDigest ?: sha256Hex(body)}"

class PinnedHttpsClient(
    private val identity: Identity,
) {
    private val pinnedClients = ConcurrentHashMap<String, PinnedSession>()

    private class PinnedSession(
        val expectedDeviceId: String,
        val client: OkHttpClient,
        val verifiedRef: AtomicReference<String?>,
    )

    private fun buildClient(
        expectedDeviceId: String?,
        observedRef: AtomicReference<String?>,
        timeoutSeconds: Long,
    ): OkHttpClient {
        val trustManager = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = Unit

            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val leaf = chain?.firstOrNull()
                    ?: throw CertificateException("Peer presented no TLS certificate")
                val observed = X509.deviceIdFromCertificate(leaf)
                if (expectedDeviceId != null && !constantTimeEqualsString(observed, expectedDeviceId)) {
                    throw CertificateException("Certificate SPKI does not match pinned DeviceID")
                }
                observedRef.set(observed)
            }

            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }

        val sslContext = SSLContext.getInstance("TLS").apply {
            init(null, arrayOf(trustManager), SecureRandom())
        }

        return OkHttpClient.Builder()
            .sslSocketFactory(sslContext.socketFactory, trustManager)
            .hostnameVerifier { _, _ -> true }
            .connectTimeout(8, TimeUnit.SECONDS)
            .readTimeout(timeoutSeconds, TimeUnit.SECONDS)
            .writeTimeout(timeoutSeconds, TimeUnit.SECONDS)
            .retryOnConnectionFailure(false)
            .build()
    }

    private fun sessionFor(expectedDeviceId: String): PinnedSession =
        pinnedClients.computeIfAbsent(expectedDeviceId) { id ->
            val ref = AtomicReference<String?>(null)
            PinnedSession(
                expectedDeviceId = id,
                client = buildClient(id, ref, timeoutSeconds = 60L),
                verifiedRef = ref,
            )
        }

    suspend fun request(
        host: String,
        port: Int,
        method: String,
        path: String,
        expectedDeviceId: String? = null,
        body: ByteArray = ByteArray(0),
        extraHeaders: Map<String, String> = emptyMap(),
        timeoutSeconds: Long = 30L,
        signForDeviceId: String? = null,
        signBody: Boolean = true,
    ): ApiResponse = withContext(Dispatchers.IO) {
        val observedRef: AtomicReference<String?>
        val baseClient: OkHttpClient
        val temporary: Boolean
        if (expectedDeviceId == null) {
            observedRef = AtomicReference(null)
            baseClient = buildClient(null, observedRef, timeoutSeconds)
            temporary = true
        } else {
            val session = sessionFor(expectedDeviceId)
            observedRef = session.verifiedRef
            baseClient = session.client
            temporary = false
        }

        val httpClient = if (timeoutSeconds != 60L && !temporary) {
            baseClient.newBuilder()
                .readTimeout(timeoutSeconds, TimeUnit.SECONDS)
                .writeTimeout(timeoutSeconds, TimeUnit.SECONDS)
                .build()
        } else {
            baseClient
        }

        val url = "https://${uriHost(host)}:$port$path"
        val contentType = extraHeaders["content-type"] ?: "application/octet-stream"
        val reqBody = when (method) {
            "GET", "HEAD" -> null
            else -> body.toRequestBody(contentType.toMediaType())
        }

        val builder = Request.Builder()
            .url(url)
            .method(method, reqBody)
            .header("Accept", "application/json")
            .header("x-peershare-version", "1")

        for ((k, v) in extraHeaders) {
            builder.header(k, v)
        }

        if (signForDeviceId != null) {
            val timestamp = System.currentTimeMillis().toString()
            val nonce = Base64.encodeToString(
                randomBytes(16),
                Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING,
            )
            val canonical = signedPayload(
                method = method,
                path = path,
                timestamp = timestamp,
                nonce = nonce,
                body = body,
                bodyDigest = if (signBody) null else "tls",
            )
            builder.header("x-ps-device", signForDeviceId)
            builder.header("x-ps-timestamp", timestamp)
            builder.header("x-ps-nonce", nonce)
            builder.header("x-ps-signature", identity.signBase64(canonical))
            if (!signBody) {
                builder.header("x-ps-body-binding", "tls")
            }
        }

        try {
            httpClient.newCall(builder.build()).execute().use { response ->
                val respBytes = response.body?.bytes() ?: ByteArray(0)
                val observed = observedRef.get() ?: run {
                    val peerCert = response.handshake?.peerCertificates?.firstOrNull() as? X509Certificate
                    peerCert?.let { X509.deviceIdFromCertificate(it) }
                }
                if (expectedDeviceId != null &&
                    (observed == null || !constantTimeEqualsString(observed, expectedDeviceId))
                ) {
                    throw ApiException("Peer did not present a pinned certificate", 495)
                }
                val respHeaders = buildMap {
                    response.header("content-type")?.let { put("content-type", it) }
                    response.header("x-ps-error")?.let { put("x-ps-error", it) }
                }
                ApiResponse(
                    statusCode = response.code,
                    body = respBytes,
                    deviceId = observed.orEmpty(),
                    headers = respHeaders,
                )
            }
        } catch (e: ApiException) {
            throw e
        } catch (e: javax.net.ssl.SSLHandshakeException) {
            throw ApiException("TLS handshake failed: ${e.message}", 495)
        } catch (e: java.net.SocketTimeoutException) {
            throw ApiException("Timed out contacting peer", 408)
        } catch (e: Exception) {
            throw ApiException(e.message ?: "Could not reach peer")
        } finally {
            if (temporary) {
                baseClient.connectionPool.evictAll()
                baseClient.dispatcher.executorService.shutdown()
            }
        }
    }

    suspend fun postJson(
        host: String,
        port: Int,
        path: String,
        payload: JSONObject,
        expectedDeviceId: String? = null,
        signForDeviceId: String? = null,
        timeoutSeconds: Long = 30L,
    ): ApiResponse = request(
        host = host,
        port = port,
        method = "POST",
        path = path,
        expectedDeviceId = expectedDeviceId,
        signForDeviceId = signForDeviceId,
        body = payload.toString().toByteArray(StandardCharsets.UTF_8),
        extraHeaders = mapOf("content-type" to "application/json"),
        timeoutSeconds = timeoutSeconds,
    )

    fun close() {
        for (session in pinnedClients.values) {
            session.client.connectionPool.evictAll()
            session.client.dispatcher.executorService.shutdown()
        }
        pinnedClients.clear()
    }
}

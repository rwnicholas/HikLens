package io.github.rwnicholas.hiklens.network

import okhttp3.Authenticator
import okhttp3.Credentials
import okhttp3.Interceptor
import okhttp3.Request
import okhttp3.Response
import okhttp3.Route
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.atomic.AtomicInteger

data class DigestChallenge(
    val realm: String,
    val nonce: String,
    val qop: String?,
    val opaque: String?,
    val algorithm: String,
    val stale: Boolean,
)

/**
 * RFC 2617 HTTP Digest Authentication with preemptive nonce caching.
 * Avoids 401 round-trips on every Hikvision HTTP snapshot request once challenged.
 */
class DigestAuthenticator(
    private val username: String,
    private val password: String,
) : Authenticator, Interceptor {

    @Volatile
    private var cachedChallenge: DigestChallenge? = null
    private val nonceCount = AtomicInteger(0)
    private val random = SecureRandom()

    override fun intercept(chain: Interceptor.Chain): Response {
        val original = chain.request()
        val challenge = cachedChallenge
        if (challenge != null && original.header("Authorization") == null) {
            val uri = original.url.encodedPath + (original.url.encodedQuery?.let { "?$it" } ?: "")
            val authHeader = buildDigestHeader(
                challenge = challenge,
                username = username,
                password = password,
                method = original.method,
                uri = uri,
                nc = nonceCount.incrementAndGet(),
                cnonce = randomHex(8),
            )
            val authed = original.newBuilder()
                .header("Authorization", authHeader)
                .build()
            return chain.proceed(authed)
        }
        return chain.proceed(original)
    }

    override fun authenticate(route: Route?, response: Response): Request? {
        if (responseCount(response) >= 3) {
            return null
        }

        val challenges = response.headers("WWW-Authenticate")
        val digestHeader = challenges.firstOrNull { it.startsWith("Digest ", ignoreCase = true) }
        if (digestHeader != null) {
            val challenge = parseDigestChallenge(digestHeader) ?: return null
            cachedChallenge = challenge
            nonceCount.set(1)
            val req = response.request
            val uri = req.url.encodedPath + (req.url.encodedQuery?.let { "?$it" } ?: "")
            val authHeader = buildDigestHeader(
                challenge = challenge,
                username = username,
                password = password,
                method = req.method,
                uri = uri,
                nc = 1,
                cnonce = randomHex(8),
            )
            return req.newBuilder()
                .header("Authorization", authHeader)
                .build()
        }

        val basicHeader = challenges.firstOrNull { it.startsWith("Basic", ignoreCase = true) }
        if (basicHeader != null) {
            val credential = Credentials.basic(username, password)
            if (response.request.header("Authorization") == credential) return null
            return response.request.newBuilder()
                .header("Authorization", credential)
                .build()
        }

        return null
    }

    private fun responseCount(response: Response): Int {
        var count = 1
        var prior = response.priorResponse
        while (prior != null) {
            count++
            prior = prior.priorResponse
        }
        return count
    }

    private fun randomHex(byteCount: Int): String {
        val bytes = ByteArray(byteCount)
        random.nextBytes(bytes)
        return bytes.joinToString("") { "%02x".format(it) }
    }

    companion object {
        private val PARAM_REGEX = Regex("""(\w+)\s*=\s*(?:"([^"]*)"|([^,\s]+))""")

        fun parseDigestChallenge(header: String): DigestChallenge? {
            if (!header.startsWith("Digest ", ignoreCase = true)) return null
            val params = mutableMapOf<String, String>()
            for (match in PARAM_REGEX.findAll(header.substring(7))) {
                val key = match.groupValues[1].lowercase()
                val value = match.groupValues[2].ifEmpty { match.groupValues[3] }
                params[key] = value
            }
            val realm = params["realm"] ?: return null
            val nonce = params["nonce"] ?: return null
            val rawQop = params["qop"]
            val selectedQop = rawQop
                ?.split(",")
                ?.map { it.trim() }
                ?.firstOrNull { it.equals("auth", ignoreCase = true) }
            val algorithm = params["algorithm"] ?: "MD5"
            val stale = params["stale"].equals("true", ignoreCase = true)
            return DigestChallenge(
                realm = realm,
                nonce = nonce,
                qop = selectedQop,
                opaque = params["opaque"],
                algorithm = algorithm,
                stale = stale,
            )
        }

        fun buildDigestHeader(
            challenge: DigestChallenge,
            username: String,
            password: String,
            method: String,
            uri: String,
            nc: Int,
            cnonce: String,
        ): String {
            val algoUpper = challenge.algorithm.uppercase()
            val hashAlgo = when {
                algoUpper.startsWith("SHA-256") -> "SHA-256"
                else -> "MD5"
            }

            var ha1 = hash(hashAlgo, "$username:${challenge.realm}:$password")
            if (algoUpper.endsWith("-SESS")) {
                ha1 = hash(hashAlgo, "$ha1:${challenge.nonce}:$cnonce")
            }
            val ha2 = hash(hashAlgo, "$method:$uri")
            val ncHex = "%08x".format(nc)

            val responseHash = if (challenge.qop != null) {
                hash(hashAlgo, "$ha1:${challenge.nonce}:$ncHex:$cnonce:${challenge.qop}:$ha2")
            } else {
                hash(hashAlgo, "$ha1:${challenge.nonce}:$ha2")
            }

            val parts = mutableListOf(
                """username="$username"""",
                """realm="${challenge.realm}"""",
                """nonce="${challenge.nonce}"""",
                """uri="$uri"""",
                """response="$responseHash"""",
                """algorithm=${challenge.algorithm}""",
            )
            if (challenge.qop != null) {
                parts.add("qop=${challenge.qop}")
                parts.add("nc=$ncHex")
                parts.add("""cnonce="$cnonce"""")
            }
            if (!challenge.opaque.isNullOrEmpty()) {
                parts.add("""opaque="${challenge.opaque}"""")
            }
            return "Digest " + parts.joinToString(", ")
        }

        internal fun hash(algorithm: String, input: String): String {
            val digest = MessageDigest.getInstance(algorithm)
            val bytes = digest.digest(input.toByteArray(Charsets.ISO_8859_1))
            return bytes.joinToString("") { "%02x".format(it) }
        }
    }
}

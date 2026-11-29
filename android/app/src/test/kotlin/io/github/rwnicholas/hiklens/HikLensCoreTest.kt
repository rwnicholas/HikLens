package io.github.rwnicholas.hiklens

import io.github.rwnicholas.hiklens.model.DvrConfig
import io.github.rwnicholas.hiklens.model.QualityMode
import io.github.rwnicholas.hiklens.model.cameraGridColumns
import io.github.rwnicholas.hiklens.model.effectiveMaxResolution
import io.github.rwnicholas.hiklens.model.effectiveRtspStream
import io.github.rwnicholas.hiklens.network.AlertStreamClient
import io.github.rwnicholas.hiklens.network.DigestAuthenticator
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class HikLensCoreTest {

    @Test
    fun dvrConfigGeneratesExpectedUrls() {
        val cfg = DvrConfig(
            ip = "192.168.1.50",
            httpPort = 8080,
            rtspPort = 554,
            username = "admin",
            password = "p@ss:word",
            channels = listOf(1, 2, 3, 4),
        )
        assertEquals(
            "http://192.168.1.50:8080/ISAPI/Streaming/channels/201/picture?videoResolutionWidth=1920&videoResolutionHeight=1080",
            cfg.snapshotUrl(2, maxResolution = true),
        )
        assertEquals(
            "http://192.168.1.50:8080/ISAPI/Streaming/channels/201/picture",
            cfg.snapshotUrl(2, maxResolution = false),
        )
        assertEquals(
            "rtsp://admin:p%40ss%3Aword@192.168.1.50:554/Streaming/Channels/302",
            cfg.rtspUrl(3, stream = 2),
        )
        assertEquals(
            "http://192.168.1.50:8080/ISAPI/Event/notification/alertStream",
            cfg.alertUrl(),
        )
        assertTrue(cfg.isConfigured)
    }

    @Test
    fun parseChannelsValidatesInput() {
        assertEquals(listOf(1, 2, 3, 4), DvrConfig.parseChannels("1, 2, 3, 4"))
        assertNull(DvrConfig.parseChannels(""))
        assertNull(DvrConfig.parseChannels("1,1,2"))
        assertNull(DvrConfig.parseChannels("0,1"))
        assertNull(DvrConfig.parseChannels("1,abc"))
    }

    @Test
    fun digestAuthParsesHikvisionChallengeAndComputesRfc2617Response() {
        val header = """Digest realm="DS-7204HQHI", nonce="4e935c1a", qop="auth", algorithm=MD5"""
        val challenge = DigestAuthenticator.parseDigestChallenge(header)
        assertNotNull(challenge)
        assertEquals("DS-7204HQHI", challenge!!.realm)
        assertEquals("4e935c1a", challenge.nonce)
        assertEquals("auth", challenge.qop)
        assertEquals("MD5", challenge.algorithm)

        val authHeader = DigestAuthenticator.buildDigestHeader(
            challenge = challenge,
            username = "admin",
            password = "secret",
            method = "GET",
            uri = "/ISAPI/Streaming/channels/101/picture",
            nc = 1,
            cnonce = "0a4f113b",
        )
        assertTrue(authHeader.startsWith("Digest "))
        assertTrue(authHeader.contains("""username="admin""""))
        assertTrue(authHeader.contains("""realm="DS-7204HQHI""""))
        assertTrue(authHeader.contains("nc=00000001"))
        assertTrue(authHeader.contains("qop=auth"))
        assertTrue(authHeader.contains("""cnonce="0a4f113b""""))
    }

    @Test
    fun alertStreamParsesMotionEvents() {
        val vmdXml = """
            <EventNotificationAlert>
              <channelID>3</channelID>
              <eventType>VMD</eventType>
            """.trimIndent()
        assertEquals(3, AlertStreamClient.parseMotionChannel(vmdXml))

        val heartbeatXml = """
            <EventNotificationAlert>
              <channelID>1</channelID>
              <eventType>videoloss</eventType>
            """.trimIndent()
        assertNull(AlertStreamClient.parseMotionChannel(heartbeatXml))
    }

    @Test
    fun qualityAndGridHelpersWork() {
        assertTrue(effectiveMaxResolution(QualityMode.AUTO, isFocused = true))
        assertFalse(effectiveMaxResolution(QualityMode.AUTO, isFocused = false))
        assertEquals(1, effectiveRtspStream(QualityMode.MAX, isFocused = false))
        assertEquals(2, effectiveRtspStream(QualityMode.STANDARD, isFocused = true))

        assertEquals(1, cameraGridColumns(1, isLandscape = false))
        assertEquals(2, cameraGridColumns(4, isLandscape = false))
        assertEquals(2, cameraGridColumns(4, isLandscape = true))
        assertEquals(3, cameraGridColumns(6, isLandscape = true))
    }
}

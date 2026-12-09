package icu.wxxydouge.wxxy_pocket.campusnet

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CampusMonitorStatusTest {
    @Test
    fun networkNameMustMatchASupportedCampusSsid() {
        assertTrue(CampusWifiSource.isCampusSsid("\"I-WXXY\""))
        assertTrue(CampusWifiSource.isCampusSsid("iwxxy-2"))
        assertFalse(CampusWifiSource.isCampusSsid("<unknown ssid>"))
        assertFalse(CampusWifiSource.isCampusSsid("i-wxxy-guest"))
    }

    @Test
    fun onlyACaptivePortalCanTriggerNativeReconnect() {
        assertTrue(isCaptiveForReconnect("""{"data":{"login_available":true,"online":false}}"""))
        assertFalse(isCaptiveForReconnect("""{"data":{"reachable":true}}"""))
        assertFalse(isCaptiveForReconnect("""{"data":{"loginAvailable":true,"online":true}}"""))
        assertFalse(isCaptiveForReconnect("""{"ok":false}"""))
    }

    private val verified = """{"data":{"wifiPortalVerified":true,"reachable":true,"login_available":true}}"""

    @Test
    fun hiddenSsidRequiresRecognizedPortalOnBoundWifi() {
        assertTrue(CampusWifiSource.allowsAutomaticAuth(
            verified, 1L, "<unknown ssid>", emptySet(), emptySet()))
        assertFalse(CampusWifiSource.allowsAutomaticAuth(
            verified, null, null, emptySet(), emptySet()))
        assertFalse(CampusWifiSource.allowsAutomaticAuth(
            verified.replace("wifiPortalVerified\":true", "wifiPortalVerified\":false"),
            1L, null, emptySet(), emptySet()))
    }

    @Test
    fun visibleNetworksRespectExplicitWifiRules() {
        assertFalse(CampusWifiSource.allowsAutomaticAuth(
            verified, 1L, "Home", emptySet(), emptySet()))
        assertTrue(CampusWifiSource.allowsAutomaticAuth(
            verified, 1L, "Home", setOf("Home"), emptySet()))
        assertFalse(CampusWifiSource.allowsAutomaticAuth(
            verified, 1L, "Home", setOf("Home"), setOf("Home")))
    }

    @Test
    fun weakSignalRequiresThreeConsecutiveSamplesForTheSameSsid() {
        val samples = WeakWifiSamples()
        assertFalse(samples.confirm("Campus", true))
        assertFalse(samples.confirm("Campus", true))
        assertFalse(samples.confirm("Campus", false))
        assertFalse(samples.confirm("Campus", true))
        assertFalse(samples.confirm("Home", true))
        assertFalse(samples.confirm("Home", true))
        assertTrue(samples.confirm("Home", true))
        assertFalse(samples.confirm(null, true))
        assertFalse(samples.confirm("Home", true))
    }

    @Test
    fun notificationOmitsAccountAndServerMessage() {
        val status = """{"ok":true,"data":{"online":true,"uid":"test-account","message":"private"}}"""
        assertEquals("校园网已连接", monitorMessage(status))
    }

    @Test
    fun distinguishesCaptiveOfflineAndUnexpectedResponse() {
        assertEquals("校园网未认证", monitorMessage("""{"data":{"login_available":true}}"""))
        assertEquals("当前网络无法访问校园网", monitorMessage("""{"data":{"reachable":false}}"""))
        assertEquals("校园网检测失败", monitorMessage("""{"ok":false}"""))
    }
}

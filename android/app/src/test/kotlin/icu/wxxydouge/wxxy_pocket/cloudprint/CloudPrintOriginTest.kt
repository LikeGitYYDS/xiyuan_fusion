package icu.wxxydouge.wxxy_pocket.cloudprint

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CloudPrintOriginTest {
    private val scans = "/client/new/cprintPc/scanDoc.html"

    @Test
    fun acceptsExactDirectAndWebVpnEntryShapes() {
        val cipher = "ab".repeat(32)
        assertTrue(CloudPrintOrigin.entry("http://zzwy.cwxu.edu.cn:9130$scans"))
        assertTrue(CloudPrintOrigin.entry("https://webvpn.cwxu.edu.cn/http-9130/$cipher$scans"))
        assertFalse(CloudPrintOrigin.entry("https://webvpn.cwxu.edu.cn/http-9130/not-a-hash$scans"))
        assertFalse(CloudPrintOrigin.entry("http://zzwy.cwxu.edu.cn:9130$scans?ticket=hidden"))
    }

    @Test
    fun redirectsStayOnSchoolServices() {
        assertTrue(CloudPrintOrigin.navigation("https://wxcas.cwxu.edu.cn/lyuapServer/login"))
        assertTrue(CloudPrintOrigin.navigation("http://zzwy.cwxu.edu.cn:9130/api/client/Scan/Get"))
        assertFalse(CloudPrintOrigin.navigation("https://cwxu.edu.cn.evil.example/download"))
        assertFalse(CloudPrintOrigin.navigation("https://username@webvpn.cwxu.edu.cn/"))
        assertFalse(CloudPrintOrigin.navigation("file:///storage/emulated/0/file.pdf"))
    }

    @Test
    fun documentNamesCannotSpecifySavePaths() {
        assertEquals("sample.pdf", CloudPrintOrigin.fileName("..\\folder/sample.pdf"))
        assertEquals("扫描件", CloudPrintOrigin.fileName(".."))
    }
}

package icu.wxxydouge.wxxy_pocket.widget

import java.time.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class InfoWidgetPayloadTest {
    @Test
    fun flutterPayloadCountsCalendarDays() {
        val fixture = requireNotNull(javaClass.getResource("/info_widget_payload.json")).readText()
        val payload = requireNotNull(InfoWidgetPayload.parse(fixture))
        assertEquals("大学物理考试", payload.title)
        assertEquals("还有 2 天 · 勤学楼 301", payload.displayDetail(LocalDate.of(2026, 12, 7)))
        assertEquals("今天 · 勤学楼 301", payload.displayDetail(LocalDate.of(2026, 12, 9)))
        assertEquals("已过 1 天 · 勤学楼 301", payload.displayDetail(LocalDate.of(2026, 12, 10)))
    }

    @Test
    fun invalidPayloadShowsTheEmptyWidget() {
        assertNull(InfoWidgetPayload.parse(null))
        assertNull(InfoWidgetPayload.parse("""{"version":2,"title":"wrong version"}"""))
        assertNull(InfoWidgetPayload.parse("""{"version":1,"title":"","date":"invalid"}"""))
    }
}

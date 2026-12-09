package icu.wxxydouge.wxxy_pocket.widget

import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

class ScheduleWidgetContractTest {
    @Test
    fun savedWeekSwitchesDaysWithoutOpeningFlutter() {
        val saved = """{
            "date":"2026-12-08","weekday":2,"courses":[{"name":"今天的课"}],
            "otherDays":[{"date":"2026-12-09","weekday":3,"courses":[{"name":"明天的课"}]}]
        }"""
        val first = WidgetDataStore.parse(saved, LocalDate.parse("2026-12-08"))
        val next = WidgetDataStore.parse(saved, LocalDate.parse("2026-12-09"))
        assertEquals("今天的课", first?.courses?.single()?.name)
        assertEquals("明天的课", next?.courses?.single()?.name)
        assertEquals(3, next?.weekday)
    }

    @Test
    fun legacyCacheIsStillReadable() {
        val saved = """{"date":"2026-12-08","weekday":2,"courses":[{"name":"旧版课程"}]}"""
        val cached = WidgetDataStore.parse(saved, LocalDate.parse("2026-12-09"))
        assertEquals("2026-12-08", cached?.date)
        assertEquals("旧版课程", cached?.courses?.single()?.name)
    }

    @Test
    fun dailyAlarmUsesTheNextLocalMidnightAcrossDaylightSaving() {
        val zone = ZoneId.of("America/New_York")
        val today = LocalDate.parse("2026-03-08")
        val wake = Instant.ofEpochMilli(WidgetBootReceiver.nextMidnight(today, zone))
        assertEquals(today.plusDays(1), wake.atZone(zone).toLocalDate())
        assertEquals(0, wake.atZone(zone).hour)
        assertEquals(23, Duration.between(today.atStartOfDay(zone).toInstant(), wake).toHours())
    }

    @Test
    fun launchDestinationsHaveIndependentPendingIntentIdentities() {
        val destinations = WidgetDestination.values().toList()
        assertEquals(destinations.size, destinations.map { it.requestCode }.toSet().size)
        assertEquals(destinations.size, destinations.map { it.link }.toSet().size)
        assertEquals("xiyuan-widget://schedule", WidgetDestination.SCHEDULE.link)
        assertEquals("xiyuan-widget://countdown?slot=wide", WidgetDestination.COUNTDOWN_WIDE.link)
    }

    @Test
    fun compactWidgetsLimitRowsAndTallerWidgetsUseAvailableSpace() {
        assertEquals(1, TodayWidgetRenderer.rowCapacity(110, 1f))
        assertEquals(2, TodayWidgetRenderer.rowCapacity(165, 1f))
        assertEquals(3, TodayWidgetRenderer.rowCapacity(205, 1f))
        assertEquals(1, TodayWidgetRenderer.rowCapacity(165, 1.6f))
    }
}

package com.shaazifi.app.feature.devices

import com.shaazifi.app.feature.router.*
import java.time.*
import org.junit.Assert.*
import org.junit.Test

class InternetTimerTest {
    private val tv = Device("02:00:00:00:00:01", "TV", "", true, Connection.WIRED, null, false)
    private val now = Instant.parse("2027-01-01T22:45:00Z")

    @Test fun customDurationCrossesMidnightAndRequiresConfirmation() {
        val rules = listOf(AccessRule("pause", tv.mac, true), AccessRule("schedule", tv.mac, true, days = "Mon"),
            AccessRule("other", "02:00:00:00:00:02", true))
        val plan = (allowFor(tv, rules, 95, ZoneOffset.UTC, now) as PlanResult.Ready).plan
        val controller = ChangeController(runPlan = { error("Sent before confirmation") })
        controller.request(plan)
        assertEquals(ChangeUiState.Confirming(plan), controller.state.value)
        assertEquals(2, plan.ops.size)
        assertEquals(UciOp.Set("firewall", "pause", mapOf("enabled" to "0")), plan.ops.first())
        val add = plan.ops.last() as UciOp.Add
        assertEquals("2027-01-02T00:20:00", add.values["start_date"])
        val (method, args) = RouterWriter.argsFor(add)
        assertTrue(RouterWriter.isAllowedWrite("uci", method, args))
        val redirect = RouterWriter.argsFor(add.copy(type = "redirect")).second
        assertFalse(RouterWriter.isAllowedWrite("uci", method, redirect))
        val section = UciSection("timer", "rule", add.values.mapValues { listOf(it.value.toString()) })
        val timer = requireNotNull(readTimer(section, ZoneOffset.UTC))
        assertEquals(now.plusSeconds(5700), timer.end)
        val expired = tv.copy(timer = timer, blocked = true)
        val resume = changeInternet(expired, emptyList(), timer.end) as PlanResult.Ready
        assertEquals(listOf(UciOp.Delete("firewall", "timer")), resume.plan.ops)
    }

    @Test fun rejectsInvalidDurationsAndUnknownZone() {
        assertTrue(allowFor(tv, emptyList(), 0, ZoneOffset.UTC, now) is PlanResult.Invalid)
        assertTrue(allowFor(tv, emptyList(), 10, null, now) is PlanResult.Invalid)
    }

    @Test fun replacementUsesRouterTimeAndRoundTripsToTheSameInstant() {
        val device = tv.copy(timer = InternetTimer("old", now.plusSeconds(60)))
        val zone = ZoneId.of("Asia/Kolkata")
        val plan = (allowFor(device, emptyList(), 15, zone, now) as PlanResult.Ready).plan
        assertEquals(UciOp.Delete("firewall", "old"), plan.ops.first())
        val add = plan.ops.last() as UciOp.Add
        assertEquals("2027-01-02T04:30:00", add.values["start_date"])
        val section = UciSection("new", "rule", add.values.mapValues { listOf(it.value.toString()) })
        assertEquals(InternetTimer("new", now.plusSeconds(900)), readTimer(section, zone))
        assertNull(readTimer(section.copy(options = section.options + ("start_date" to listOf("2027-02-30T04:30:00"))), zone))
    }
}

package com.shaazifi.app.feature.devices

import com.shaazifi.app.feature.router.*
import java.time.*
import java.time.format.DateTimeFormatter
import java.time.format.ResolverStyle
import java.util.Locale

data class InternetTimer(val id: String, val end: Instant)

internal const val TIMER_NAME = "ZashFi internet timer"
private val stamp = DateTimeFormatter.ofPattern("uuuu-MM-dd'T'HH:mm:ss", Locale.ROOT)
    .withResolverStyle(ResolverStyle.STRICT)
private val phoneCutoff = DateTimeFormatter.ofPattern("EEE d MMM, HH:mm:ss")
private val timerMac = Regex("[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}")

internal fun formatTimerCutoff(end: Instant) = phoneCutoff.format(end.atZone(ZoneId.systemDefault()))

internal fun parseTimerDate(date: String): LocalDateTime? =
    runCatching { LocalDateTime.parse(date, stamp) }.getOrNull()?.takeIf { it.year in 1970..2037 }

internal fun routerZone(system: UciSection?): ZoneId? {
    val name = system?.opt("zonename")?.replace(' ', '_')
    if (!name.isNullOrBlank()) return runCatching { ZoneId.of(name) }.getOrNull()
    return ZoneOffset.UTC.takeIf { system?.opt("timezone") in listOf("UTC", "UTC0", "GMT0") }
}

internal fun readTimer(section: UciSection, zone: ZoneId?): InternetTimer? {
    if (zone == null || section.opt("name") != TIMER_NAME || section.opt("src") != "lan" ||
        section.opt("dest") != "wan" || section.opt("proto") != "all" || section.opt("target") != "REJECT" ||
        !section.flag("enabled", true) || !timerMac.matches(section.list("src_mac").singleOrNull().orEmpty()) ||
        listOf("start_time", "stop_time", "stop_date", "weekdays").any { section.list(it).isNotEmpty() }) return null
    val date = section.opt("start_date")?.let(::parseTimerDate) ?: return null
    val offset = zone.rules.getValidOffsets(date).singleOrNull() ?: return null
    return InternetTimer(section.id, date.toInstant(offset))
}

internal fun allowFor(device: Device, rules: List<AccessRule>, minutes: Int, zone: ZoneId?,
                      now: Instant = Instant.now()): PlanResult {
    if (minutes !in 1..10080) return PlanResult.Invalid("Choose between 1 minute and 7 days.")
    if (zone == null) return PlanResult.Invalid("Check the router time zone before setting a timer.")
    if ((device.network?.sourceZone ?: "lan") != "lan") return PlanResult.Invalid("Timers require the LAN zone.")
    val own = rules.filter { it.mac == device.mac && it.enabled && !it.scheduled }
    if (own.any { it.family != null }) return PlanResult.Invalid("Resume the family profile first.")
    val end = now.plusSeconds(minutes * 60L).atZone(zone)
    val localEnd = end.toLocalDateTime()
    // nftables looks up the offset using the wall time interpreted as UTC.
    if (end.year !in 1970..2037 || zone.rules.getValidOffsets(localEnd).size != 1 ||
        zone.rules.getOffset(localEnd.toInstant(ZoneOffset.UTC)) != end.offset)
        return PlanResult.Invalid("Choose a different end time. The router cannot represent this time reliably.")
    val pause = FeatureChanges.parentalPause(device.mac, mapOf(device.mac to device.name))
    if (pause !is PlanResult.Ready) return pause
    val base = pause.plan.ops.single() as UciOp.Add
    // OpenWrt firewall4 templates/rule.uc renders start_date as an absolute 'meta time >=' match.
    val date = stamp.format(end)
    val ops = buildList<UciOp> {
        device.timer?.let { add(UciOp.Delete("firewall", it.id)) }
        own.forEach { add(UciOp.Set("firewall", it.id, mapOf("enabled" to "0"))) }
        add(base.copy(values = base.values + mapOf("name" to TIMER_NAME, "start_date" to date)))
    }
    return PlanResult.Ready(ChangePlan("Allow internet for ${device.name}?",
        listOf(ChangeLine("Automatic pause", if (device.timer == null) "" else formatTimerCutoff(device.timer.end),
            "${formatTimerCutoff(end.toInstant())} (phone time)")),
        ops, reloadFirewall = true,
        note = "Requires OpenWrt firewall4 and an accurate router clock. Schedules still apply. Existing connections may continue after the cutoff."))
}

internal fun cancelTimer(timer: InternetTimer, device: Device, resume: Boolean = false) = PlanResult.Ready(ChangePlan(
    if (resume) "Resume internet for ${device.name}?" else "Remove internet timer for ${device.name}?",
    listOf(ChangeLine("Automatic pause", "Enabled", "Removed")),
    listOf(UciOp.Delete("firewall", timer.id)), reloadFirewall = true,
    note = "Other restrictions still apply."
))

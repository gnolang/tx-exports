// F04B LOCAL FIXTURE: clock readouts only, not issuance permission.
package droveo_onyx

import "time"

func clockPhaseAt(start, now int64) string {
    if !scheduleValidStart(start) { return "INVALID" }
    if now < start { return "WAITING" }
    if now >= start+scheduleDuration { return "ENDED" }
    return "ACTIVE"
}

// All public clock readers obtain time internally, never from a caller.
func ClockPhase() string { return clockPhaseAt(effectiveStartUTC, time.Now().Unix()) }
func CurrentHourIndex() int64 { return scheduleHourAt(effectiveStartUTC, time.Now().Unix()) }
func CurrentEpoch() int64 { return scheduleEpochOf(CurrentHourIndex()) }
// Amounts are atomic units. Outside the emission window the budget is zero.
func CurrentHourBudget() int64 { return scheduleHourBudget(CurrentHourIndex()) }
func CurrentPoolBudget(pool int64) int64 { return schedulePoolBudget(CurrentHourIndex(),pool) }
// These are mathematical elapsed-hour indicators, not a mint or claim right.
func CompletedEmissionHours() int64 { return scheduleCompletedHours(effectiveStartUTC,time.Now().Unix()) }
func CompletedScheduledBudget() int64 { return schedulePrefixBudget(CompletedEmissionHours()) }

// F04A: pure monetary arithmetic, no state, no clock injection into a realm.
package droveo_onyx

const (
    scheduleTargetStart int64 = 1798761600
    scheduleHourSeconds int64 = 3600
    scheduleEpochHours int64 = 2160
    scheduleTotalHours int64 = 21600
    scheduleDuration int64 = scheduleTotalHours * scheduleHourSeconds
    scheduleUnit int64 = 1000000
    scheduleGenesis int64 = 9712000 * scheduleUnit
    scheduleScheduled int64 = 90288000 * scheduleUnit
    scheduleLifetime int64 = 100000000 * scheduleUnit
    scheduleMaxStart int64 = 253402300799 - scheduleDuration
)

func scheduleValidStart(start int64) bool {
    return start >= scheduleTargetStart && start <= scheduleMaxStart && start % scheduleHourSeconds == 0
}

// Zero-based hour. A value of -1 denotes a time outside the schedule.
func scheduleHourAt(start, now int64) int64 {
    if !scheduleValidStart(start) || now < start || now >= start+scheduleDuration { return -1 }
    return (now-start)/scheduleHourSeconds
}

// One-based epoch; zero denotes invalid hour.
func scheduleEpochOf(hour int64) int64 {
    if hour < 0 || hour >= scheduleTotalHours { return 0 }
    return hour/scheduleEpochHours+1
}

func scheduleHourBudget(hour int64) int64 {
    epoch := scheduleEpochOf(hour)
    if epoch == 0 { return 0 }
    return (7600-(epoch-1)*760)*scheduleUnit
}

// Pool indices: 0 PLATFORM, 1 VIEW, 2 PLAY/APPS, 3 ATLAS, 4 ECOSYSTEM.
func schedulePoolBudget(hour, pool int64) int64 {
    rate := int64(0)
    switch pool {
    case 0: rate = 25
    case 1: rate = 10
    case 2: rate = 20
    case 3: rate = 30
    case 4: rate = 15
    }
    return scheduleHourBudget(hour)*rate/100
}

// Number of elapsed full hours; not permission to issue or settle funds.
func scheduleCompletedHours(start, now int64) int64 {
    if !scheduleValidStart(start) || now <= start { return 0 }
    if now >= start+scheduleDuration { return scheduleTotalHours }
    return (now-start)/scheduleHourSeconds
}

// Mathematical prefix for exactly n whole schedule slots, independent of wall clock.
// -1 denotes invalid n. This is NOT an issuance authorization.
func schedulePrefixBudget(n int64) int64 {
    if n < 0 || n > scheduleTotalHours { return -1 }
    total := int64(0)
    for e := int64(0); e < 10 && n > 0; e++ {
        count := n
        if count > scheduleEpochHours { count = scheduleEpochHours }
        total += count*scheduleHourBudget(e*scheduleEpochHours)
        n -= count
    }
    return total
}

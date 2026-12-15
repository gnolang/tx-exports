package droveo_onyx

import "strconv"

// One versioned accounting receipt per successful public batch. Atomic units,
// half-open slot interval, and chain time; no caller-controlled fields.
func emissionEventAttrs(id string, escrow address, start, now, first, end, amount, minted, supply int64) []string {
    return []string{
        "schema", "1",
        "token", id,
        "escrow", string(escrow),
        "first_slot", strconv.Itoa(int(first)),
        "end_slot_exclusive", strconv.Itoa(int(end)),
        "slot_count", strconv.Itoa(int(end-first)),
        "amount_atomic", strconv.Itoa(int(amount)),
        "lifetime_minted_atomic", strconv.Itoa(int(minted)),
        "supply_atomic", strconv.Itoa(int(supply)),
        "start_utc", strconv.Itoa(int(start)),
        "executed_at_utc", strconv.Itoa(int(now)),
    }
}

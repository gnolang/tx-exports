package tinker

import "gno.land/p/nt/seqid/v0"

// Public reads. They take no realm and return plain values, so any realm can
// call them with a normal import, and any client can call them through
// vm/qeval without a wallet.

// ShipCount is the number of confirmed ships for addr.
func ShipCount(addr address) int {
	b, ok := getBuilder(addr)
	if !ok {
		return 0
	}
	return b.Ships
}

// Streak is addr's personal streak, or 0 when they missed yesterday.
func Streak(addr address) int {
	b, ok := getBuilder(addr)
	if !ok {
		return 0
	}
	return liveStreak(b.Streak, b.LastLogDay, today())
}

// BestStreak is addr's longest personal streak ever.
func BestStreak(addr address) int {
	b, ok := getBuilder(addr)
	if !ok {
		return 0
	}
	return b.BestStreak
}

// SquadStreak is a squad's shared streak, or 0 when its last full day was
// before yesterday.
func SquadStreak(squadID seqid.ID) int {
	s, ok := getSquad(squadID)
	if !ok {
		return 0
	}
	return liveStreak(s.Streak, s.LastFullDay, today())
}

// SquadOf is addr's squad, 0 when none.
func SquadOf(addr address) seqid.ID {
	b, ok := getBuilder(addr)
	if !ok {
		return 0
	}
	return b.SquadID
}

// LoggedToday reports whether addr has posted today's log.
func LoggedToday(addr address) bool {
	return logByDay.Has(dayKey(addr, today()))
}

// IsConfirmed reports whether pkgPath is a confirmed ship.
func IsConfirmed(pkgPath string) bool {
	v := shipByPath.Get(pkgPath)
	if v == nil {
		return false
	}
	sh, ok := getShip(v.(seqid.ID))
	return ok && sh.Confirmed
}

// ShipsOf lists addr's confirmed ship paths, newest first.
func ShipsOf(addr address, offset, limit int) []string {
	out := []string{}
	if offset < 0 || limit <= 0 {
		return out
	}
	if limit > 100 {
		limit = 100
	}
	prefix := addr.String() + ":"
	skipped := 0
	userShips.ReverseIterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		sh, ok := getShip(v.(seqid.ID))
		if !ok || !sh.Confirmed {
			return false
		}
		if skipped < offset {
			skipped++
			return false
		}
		out = append(out, sh.PkgPath)
		return len(out) >= limit
	})
	return out
}

// PassLevel is addr's Tinker Pass level, 0 when they have none.
func PassLevel(addr address) int {
	b, ok := getBuilder(addr)
	if !ok {
		return 0
	}
	return b.PassLevel
}

// LastShipHeight is the deploy height of addr's last confirmed ship.
func LastShipHeight(addr address) int64 {
	b, ok := getBuilder(addr)
	if !ok {
		return 0
	}
	return b.LastShipH
}

// TotalShips is the number of confirmed ships across all builders.
func TotalShips() int { return totalShips }

// liveStreak applies the "missed yesterday" check at read time, so nothing
// has to run at midnight.
func liveStreak(streak int, lastDay, day int64) int {
	if streak == 0 || lastDay < day-1 {
		return 0
	}
	return streak
}

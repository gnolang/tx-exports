package tavernwall

// This file holds the charge and points logic. Everything is computed lazily
// from block time, so no background process is needed and results are
// deterministic.

// refreshCharges brings a player's charge count up to date for the current
// block time. Charges accrue one per RefillSeconds up to MaxCharges. While at
// max, LastRefill tracks "now" so the timer only starts once a charge is spent.
func refreshCharges(p *Player, now int64) {
	if p.Charges >= p.MaxCharges {
		p.Charges = p.MaxCharges
		p.LastRefill = now
		return
	}
	if p.RefillSeconds <= 0 {
		// defensive: never divide by zero; treat as instant to max.
		p.Charges = p.MaxCharges
		p.LastRefill = now
		return
	}
	elapsed := now - p.LastRefill
	if elapsed <= 0 {
		return
	}
	gained := elapsed / p.RefillSeconds
	if gained <= 0 {
		return
	}
	p.Charges += int(gained)
	if p.Charges >= p.MaxCharges {
		p.Charges = p.MaxCharges
		p.LastRefill = now
		return
	}
	// keep the sub-interval remainder so refills don't drift
	p.LastRefill += gained * p.RefillSeconds
}

// chargesAvailable returns the player's up-to-date charge count without
// mutating spend state beyond the lazy refresh.
func chargesAvailable(p *Player, now int64) int {
	refreshCharges(p, now)
	return p.Charges
}

// spendCharges refreshes then deducts n charges, panicking if there are not
// enough. When spending from a full bar it anchors LastRefill to now so the
// refill timer starts at this moment.
func spendCharges(p *Player, n int, now int64) {
	refreshCharges(p, now)
	if p.Charges < n {
		panic("tavernwall: not enough paint charges")
	}
	if p.Charges >= p.MaxCharges {
		p.LastRefill = now
	}
	p.Charges -= n
}

// rollDay resets a player's per-day counters when the UTC day changes.
func rollDay(p *Player, now int64) {
	d := dayOf(now)
	if p.DayKey == d {
		return
	}
	p.DayKey = d
	p.DayPoints = 0
	p.DayPixels = 0
	p.DayToolUsed = false
	p.DayStencilMatch = 0
	p.QuestClaimed = [3]bool{}
}

// awardPoints adds up to the remaining daily cap and returns how many points
// were actually credited. Call rollDay(now) first (awardPoints assumes the
// day counters are current).
func awardPoints(p *Player, amount int, now int64) int {
	if amount <= 0 {
		return 0
	}
	remaining := settings.DailyPointCap - p.DayPoints
	if remaining <= 0 {
		return 0
	}
	grant := amount
	if grant > remaining {
		grant = remaining
	}
	p.Points += int64(grant)
	p.DayPoints += grant
	return grant
}

// spendPoints deducts a tool/upgrade cost, panicking if the player can't afford
// it. Points spent on tools are NOT subject to the daily earn cap.
func spendPoints(p *Player, cost int64) {
	if p.Points < cost {
		panic("tavernwall: not enough ale points")
	}
	p.Points -= cost
}

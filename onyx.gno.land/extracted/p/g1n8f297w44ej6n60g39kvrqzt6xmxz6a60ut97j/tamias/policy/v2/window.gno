package policy

// Spend is one payment or reservation counted by a rate window.
type Spend struct {
	At     int64 // block time, unix seconds
	Amount int64
}

// Window is an exact sliding rate limit: within any Secs seconds, at most
// Max is spent and at most MaxCount payments are made.
//
// A fixed window lets an agent spend twice the cap in a few seconds, once at
// the end of one window and again at the start of the next. Bucketed
// windows shrink that gap but do not close it. This window keeps the recent
// spends themselves, so no span of Secs seconds can ever exceed Max.
// MaxCount bounds how many spends are kept, which bounds gas and storage.
type Window struct {
	Max      int64 // 0 turns the amount limit off
	Secs     int64 // 0 turns the window off entirely
	MaxCount int   // 0 means no count limit
	Recent   []Spend
}

// Active reports whether the window limits anything.
func (w Window) Active() bool { return w.Secs > 0 && (w.Max > 0 || w.MaxCount > 0) }

// inWindow reports whether a spend at time at still counts at time now.
// A spend leaves the window exactly Secs seconds after it was made.
func (w Window) inWindow(at, now int64) bool { return now-at < w.Secs }

// Usage returns the amount and number of spends that count at time now.
func (w Window) Usage(now int64) (amount int64, count int) {
	for _, s := range w.Recent {
		if w.inWindow(s.At, now) {
			amount += s.Amount
			count++
		}
	}
	return amount, count
}

func (w Window) check(now, amount int64) Decision {
	if !w.Active() {
		return pass
	}
	used, count := w.Usage(now)
	if w.MaxCount > 0 && count >= w.MaxCount {
		return refuse(RateLimited, int64(w.MaxCount), 0)
	}
	if w.Max > 0 && amount > w.Max-used {
		return refuse(RateLimited, w.Max, w.Max-used)
	}
	return pass
}

// Prune drops spends that no longer count at time now. The realm calls it
// before recording a new spend so the list never grows past what is live.
func Prune(recent []Spend, secs, now int64) []Spend {
	out := make([]Spend, 0, len(recent)) // fresh slice: never rewrite the caller's
	for _, s := range recent {
		if now-s.At < secs {
			out = append(out, s)
		}
	}
	return out
}

// Recount moves a held payment into the window at the time its coins leave.
// The hold counted at heldAt; at approval that entry is dropped (if it is
// still live) and amount is checked again at now. On a pass it returns the
// list with the spend recorded at now. On a refusal the caller keeps its
// list unchanged. Without this, approvals made long after their hold could
// send more than Max within one window.
func Recount(w Window, heldAt, amount, now int64) ([]Spend, Decision) {
	if w.Secs <= 0 {
		return w.Recent, pass
	}
	recent := Prune(w.Recent, w.Secs, now)
	if now-heldAt < w.Secs {
		recent, _ = Release(recent, heldAt, amount)
	}
	w.Recent = recent
	if d := w.check(now, amount); !d.OK() {
		return nil, d
	}
	return append(recent, Spend{At: now, Amount: amount}), pass
}

// Release removes one spend recorded at time at with the given amount, when
// a reserved payment is rejected or expires, so its room comes back. It
// reports whether a matching spend was found (it may already have aged out).
func Release(recent []Spend, at, amount int64) ([]Spend, bool) {
	for i, s := range recent {
		if s.At == at && s.Amount == amount {
			out := make([]Spend, 0, len(recent)-1)
			out = append(out, recent[:i]...)
			out = append(out, recent[i+1:]...)
			return out, true
		}
	}
	return recent, false
}

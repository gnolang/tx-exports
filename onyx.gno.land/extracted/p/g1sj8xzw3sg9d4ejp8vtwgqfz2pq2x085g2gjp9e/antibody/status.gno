package antibody

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e/antibody/jsonw"
)

// InvariantStatus is one invariant's row in Status.
type InvariantStatus struct {
	ID         string
	Enabled    bool
	LastResult string // "pass", "fail" (set by a trip naming it) or "unchecked"
}

// MeterStatus is one meter's row in Status.
type MeterStatus struct {
	ID           string
	Enabled      bool
	WindowBlocks int64
	Limit        int64
	Used         int64
}

// Status is a snapshot of a Shield (FR-G-25).
type Status struct {
	Name           string
	State          State
	Owner          address
	Guardian       address
	Invariants     []InvariantStatus
	Meters         []MeterStatus
	TripCount      int
	LastTripReason string
	LastTripHeight int64
}

// Status returns the current snapshot.
func (s *Shield) Status() Status {
	state := s.state
	if state == Active && s.breaker != nil && s.breaker.IsPaused() {
		state = Paused // a delegated breaker pauses the realm too (FR-G-40)
	}
	st := Status{
		Name: s.name, State: state, Owner: s.owner, Guardian: s.guardian,
		TripCount: s.tripCount, LastTripReason: s.lastTripReason, LastTripHeight: s.lastTripHeight,
	}
	for _, inv := range s.invariants {
		st.Invariants = append(st.Invariants, InvariantStatus{ID: inv.id, Enabled: inv.enabled, LastResult: inv.last})
	}
	for _, m := range s.meters {
		st.Meters = append(st.Meters, MeterStatus{ID: m.id, Enabled: m.enabled, WindowBlocks: m.window, Limit: m.limit, Used: m.Used()})
	}
	return st
}

// StatusJSON returns Status as {"height":h,"data":{...}} with the field
// names of web/lib/types.ts ShieldStatus (FR-G-26, SRS App. C.2).
func (s *Shield) StatusJSON() string {
	st := s.Status()
	invs := make([]string, 0, len(st.Invariants))
	for _, inv := range st.Invariants {
		invs = append(invs, jsonw.Object(
			"id", jsonw.String(inv.ID),
			"enabled", jsonw.Bool(inv.Enabled),
			"lastResult", jsonw.String(inv.LastResult),
		))
	}
	meters := make([]string, 0, len(st.Meters))
	for _, m := range st.Meters {
		meters = append(meters, jsonw.Object(
			"id", jsonw.String(m.ID),
			"enabled", jsonw.Bool(m.Enabled),
			"windowBlocks", jsonw.Int(m.WindowBlocks),
			"limit", jsonw.Int(m.Limit),
			"used", jsonw.Int(m.Used),
		))
	}
	data := jsonw.Object(
		"name", jsonw.String(st.Name),
		"state", jsonw.String(st.State.String()),
		"owner", jsonw.String(st.Owner.String()),
		"guardian", jsonw.String(st.Guardian.String()),
		"invariants", jsonw.Array(invs),
		"meters", jsonw.Array(meters),
		"tripCount", jsonw.Int(int64(st.TripCount)),
		"lastTripReason", jsonw.String(st.LastTripReason),
		"lastTripHeight", jsonw.Int(st.LastTripHeight),
	)
	return jsonw.Envelope(runtime.ChainHeight(), data)
}

// Banner returns a Markdown notice for Render() while the realm is paused or
// retired, and "" while it is active (FR-G-13).
func (s *Shield) Banner() string {
	switch s.state {
	case Paused:
		return "> [!CAUTION]\n> **PAUSED by Antibody** at block " + strconv.FormatInt(s.lastTripHeight, 10) +
			": `" + mdCode(s.lastTripReason) + "`. Mutating calls are rejected until the owner unpauses.\n\n"
	case Retired:
		return "> [!CAUTION]\n> **RETIRED.** This realm no longer accepts guarded calls.\n\n"
	}
	return ""
}

// StatusMarkdown renders state, invariants and meters for a realm's Render()
// page (FR-D-20). States carry a text label, not colour alone.
func (s *Shield) StatusMarkdown() string {
	var b strings.Builder
	label := map[State]string{Active: "🟢 Active", Paused: "🔴 Paused", Retired: "⚪ Retired"}[s.state]
	b.WriteString("**Antibody:** " + label + " · trips: " + strconv.Itoa(s.tripCount) + "\n\n")
	if len(s.invariants) > 0 {
		b.WriteString("| Invariant | Enabled | Last result |\n|---|---|---|\n")
		for _, inv := range s.invariants {
			b.WriteString("| `" + inv.id + "` | " + yesNo(inv.enabled) + " | " + inv.last + " |\n")
		}
		b.WriteString("\n")
	}
	if len(s.meters) > 0 {
		b.WriteString("| Meter | Window | Used / limit |\n|---|---|---|\n")
		for _, m := range s.meters {
			b.WriteString("| `" + m.id + "` | " + strconv.FormatInt(m.window, 10) + " blocks | " +
				strconv.FormatInt(m.Used(), 10) + " / " + strconv.FormatInt(m.limit, 10) + " |\n")
		}
		b.WriteString("\n")
	}
	return b.String()
}

func yesNo(v bool) string {
	if v {
		return "yes"
	}
	return "no"
}

// mdCode keeps attacker-influenced text from breaking out of inline code.
func mdCode(s string) string {
	s = strings.ReplaceAll(s, "`", "'")
	return strings.ReplaceAll(s, "\n", " ")
}

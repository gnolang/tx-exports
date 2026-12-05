package strongroom

import (
	"strconv"
	"strings"

	"gno.land/p/g1df4te7ttam09dr4f22jwd6zug299j0l8dfuaew/strongroom/multisig"
)

// Read-only JSON views for frontends (call via vm/qeval).
// ponytail: strconv.Quote is JSON-compatible for valid UTF-8; invalid bytes
// would emit \x escapes. Swap in a JSON encoder if that ever matters.

// SafeJSON returns one safe with its newest proposals (limit 0 = all).
func SafeJSON(safeID uint64, limit int) string {
	s := mustSafe(safeID)
	t := now()
	amt, period := s.ms.Allowance()
	var b strings.Builder
	b.WriteString(`{"id":` + s.idStr() +
		`,"name":` + strconv.Quote(s.name) +
		`,"address":"` + SafeAddress(s.id).String() + `"` +
		`,"balance":` + i64(Balance(s.id)) +
		`,"threshold":` + itoa(s.ms.Threshold()) +
		`,"delay":` + i64(s.ms.Delay()) +
		`,"allowance":` + i64(amt) +
		`,"period":` + i64(period) +
		`,"remaining":` + i64(s.ms.Remaining(t)) +
		`,"now":` + i64(t) +
		`,"owners":[`)
	for i, o := range s.ms.Owners() {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`"` + o.String() + `"`)
	}
	b.WriteString(`],"proposals":[`)
	n := 0
	s.ms.Proposals(func(p *multisig.Proposal) bool {
		if n > 0 {
			b.WriteString(",")
		}
		b.WriteString(proposalJSON(s, p, t))
		n++
		return limit > 0 && n >= limit
	})
	b.WriteString("]}")
	return b.String()
}

// SafesOf returns the ids and names of safes addr currently owns.
func SafesOf(addr address) string {
	var b strings.Builder
	b.WriteString("[")
	for i, id := range ownerSafes(addr) {
		if i > 0 {
			b.WriteString(",")
		}
		s := mustSafe(id)
		b.WriteString(`{"id":` + s.idStr() + `,"name":` + strconv.Quote(s.name) + `,"balance":` + i64(Balance(id)) + `}`)
	}
	b.WriteString("]")
	return b.String()
}

func proposalJSON(s *safe, p *multisig.Proposal, t int64) string {
	return `{"id":` + u64(p.ID) +
		`,"kind":"` + p.Kind.String() + `"` +
		`,"status":"` + p.Status.String() + `"` +
		`,"state":` + strconv.Quote(statusText(s, p, t)) +
		`,"proposer":"` + p.Proposer.String() + `"` +
		`,"to":"` + p.To.String() + `"` +
		`,"amount":` + i64(p.Amount) +
		`,"value":` + i64(p.Value) +
		`,"target":` + strconv.Quote(p.Target) +
		`,"action":` + strconv.Quote(p.Action) +
		`,"arg":` + strconv.Quote(p.Arg) +
		`,"memo":` + strconv.Quote(p.Memo) +
		`,"approvals":` + addrs(p.Approvals) +
		`,"rejects":` + addrs(p.Rejects) +
		`,"created":` + i64(p.Created) +
		`,"readyAt":` + i64(s.ms.ReadyAt(p)) +
		`,"fast":` + strconv.FormatBool(p.Fast) +
		`,"done":` + i64(p.Done) + `}`
}

func addrs(list []address) string {
	parts := make([]string, len(list))
	for i, a := range list {
		parts[i] = `"` + a.String() + `"`
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func i64(i int64) string { return strconv.FormatInt(i, 10) }

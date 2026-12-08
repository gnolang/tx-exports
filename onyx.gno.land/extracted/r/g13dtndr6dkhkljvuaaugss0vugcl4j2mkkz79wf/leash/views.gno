package leash

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	lp "gno.land/p/g13dtndr6dkhkljvuaaugss0vugcl4j2mkkz79wf/leashpolicy"
)

// Read-only views (BLUEPRINT §3.10). Non-crossing; callable with vm/qeval.

// Invariant is the full O(n) check: sum of all Balance == totalLocked AND
// totalLocked <= realmBalance() AND counts match a recount.
func Invariant() (bool, string) {
	var sum int64
	var recount [4]int
	n := 0
	mandates.Iterate("", "", func(_ string, v any) bool {
		m := v.(*Mandate)
		sum += m.Balance
		recount[m.Status]++
		n++
		return false
	})
	bank := realmBalance()
	ok := sum == totalLocked && totalLocked <= bank && recount == counts
	detail := "sum=" + i64(sum) + ";locked=" + i64(totalLocked) + ";bank=" + i64(bank) + ";mandates=" + strconv.Itoa(n)
	return ok, detail
}

// effectiveStatus shows expired once past expiry, even before a Spend persists it.
func effectiveStatus(m *Mandate, now time.Time) Status {
	if m.Status == StatusActive && !now.Before(m.Policy.Expires) {
		return StatusExpired
	}
	return m.Status
}

// Summary: one line, ';'-separated key=value, keys in the frozen order of §3.10.
func Summary(mid uint64) string {
	m := mustGet(mid)
	now := time.Now()
	spent, txs := lp.WindowUsage(m.Policy, m.Spends.Slice(), now)
	denials := lp.DenialsInWindow(m.Policy, m.Denials.Slice(), now)
	p := m.Policy
	return "id=" + idStr(m) +
		";status=" + effectiveStatus(m, now).String() +
		";pause_cause=" + m.PauseCause +
		";owner=" + string(m.Owner) +
		";agent=" + string(m.Agent) +
		";balance=" + i64(m.Balance) +
		";window_spent=" + i64(spent) +
		";window_cap=" + i64(p.WindowCap) +
		";per_tx_cap=" + i64(p.PerTxCap) +
		";window_secs=" + i64(int64(p.Window/time.Second)) +
		";tx_in_window=" + strconv.Itoa(txs) +
		";max_tx=" + strconv.Itoa(p.MaxTxPerWindow) +
		";denials_in_window=" + strconv.Itoa(denials) +
		";trip_after=" + strconv.Itoa(p.TripAfter) +
		";expires_unix=" + i64(p.Expires.Unix()) +
		";total_spent=" + i64(m.TotalSpent) +
		";spend_count=" + i64(m.SpendCount) +
		";total_denied=" + i64(m.TotalDenied) +
		";blocked_inactive=" + i64(m.BlockedWhilePaused) +
		";payees=" + strconv.Itoa(m.Payees.Size())
}

// Payees: one payee per line, "<addr>\t<sanitized label>" (labels are sanitized on write).
func Payees(mid uint64) string {
	m := mustGet(mid)
	var sb strings.Builder
	m.Payees.Iterate("", "", func(k string, v any) bool {
		p := v.(*Payee)
		sb.WriteString(string(p.Addr) + "\t" + p.Label + "\n")
		return false
	})
	return sb.String()
}

// ByOwner: comma-separated mandate ids, ascending.
func ByOwner(owner string) string { return idsWithPrefix(&byOwner, owner) }

// ByAgent: comma-separated mandate ids, ascending.
func ByAgent(agent string) string { return idsWithPrefix(&byAgent, agent) }

// idsWithPrefix scans keys "<addr>/<key(id)>". key(id) is order-preserving
// (seqid cford32), so iteration order is ascending id order. '0' is the byte
// right after '/', so [addr+"/", addr+"0") is exactly this address's range.
func idsWithPrefix(t *avl.Tree, addr string) string {
	out := ""
	t.Iterate(addr+"/", addr+"0", func(_ string, v any) bool {
		if out != "" {
			out += ","
		}
		out += strconv.FormatUint(v.(uint64), 10)
		return false
	})
	return out
}

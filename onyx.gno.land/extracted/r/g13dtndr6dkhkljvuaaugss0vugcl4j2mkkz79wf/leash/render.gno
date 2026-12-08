package leash

import (
	"strconv"
	"strings"
	"time"

	lp "gno.land/p/g13dtndr6dkhkljvuaaugss0vugcl4j2mkkz79wf/leashpolicy"
)

// Render routes (BLUEPRINT §3.11): "", m/{id}, m/{id}/log, anything else -> 404.
// Render never mutates state and never panics on user input.
// User text (memo, label) was sanitized on write and is wrapped in backticks here.

const barCells = 20

func Render(path string) string {
	route, mid, ok := parsePath(path)
	if !ok {
		return notFound()
	}
	if route == "home" {
		return renderHome()
	}
	v := mandates.Get(key(mid))
	if v == nil {
		return notFound()
	}
	m := v.(*Mandate)
	if route == "log" {
		return renderLog(m)
	}
	return renderMandate(m)
}

// parsePath recognises "", "m/{id}" and "m/{id}/log". Anything else is not ok.
func parsePath(path string) (route string, mid uint64, ok bool) {
	if path == "" {
		return "home", 0, true
	}
	parts := strings.Split(path, "/")
	if len(parts) < 2 || len(parts) > 3 || parts[0] != "m" || parts[1] == "" {
		return "", 0, false
	}
	id, err := strconv.ParseUint(parts[1], 10, 64)
	if err != nil {
		return "", 0, false
	}
	if len(parts) == 2 {
		return "mandate", id, true
	}
	if parts[2] == "log" {
		return "log", id, true
	}
	return "", 0, false
}

// fmtNum renders ugnot as a GNOT amount without unit: integer division by 1e6,
// remainder padded to 6 digits, trailing zeros trimmed. Handles negatives
// (refused invalid_amount attempts) without overflowing on MinInt64.
func fmtNum(u int64) string {
	neg := u < 0
	var a uint64
	if neg {
		a = uint64(-(u + 1)) + 1
	} else {
		a = uint64(u)
	}
	s := strconv.FormatUint(a/1_000_000, 10)
	if frac := a % 1_000_000; frac != 0 {
		f := strconv.FormatUint(frac, 10)
		for len(f) < 6 {
			f = "0" + f
		}
		s += "." + strings.TrimRight(f, "0")
	}
	if neg {
		s = "-" + s
	}
	return s
}

// fmtGNOT: 4500000 -> "4.5 GNOT", 0 -> "0 GNOT".
func fmtGNOT(u int64) string { return fmtNum(u) + " GNOT" }

// bar draws a cells-wide budget bar: filled = used*cells/cap, guarded for
// cap <= 0 and clamped to [0, cells].
func bar(used, cap int64, cells int) string {
	if cells < 0 {
		cells = 0
	}
	filled := 0
	if cap > 0 && used > 0 {
		if used >= cap {
			filled = cells // also avoids used*cells overflow
		} else {
			filled = int(used * int64(cells) / cap)
		}
	}
	if filled > cells {
		filled = cells
	}
	return "[" + strings.Repeat("█", filled) + strings.Repeat("░", cells-filled) + "]"
}

// code wraps already-safe text in inline code.
func code(s string) string { return "`" + s + "`" }

// cell renders sanitized user text as inline code; empty stays empty
// (an empty `` pair would render as literal backticks).
func cell(s string) string {
	if s == "" {
		return ""
	}
	return code(s)
}

// addrCell: valid bech32 addresses cannot contain Markdown control characters.
// The log also stores the raw `to` of REFUSED attempts, which the agent controls
// and need not be a valid address, so those are sanitized before rendering.
func addrCell(a address) string {
	if a.IsValid() {
		return code(string(a))
	}
	return cell(lp.Sanitize(string(a)))
}

func badge(m *Mandate, now time.Time) string {
	switch effectiveStatus(m, now) {
	case StatusActive:
		return "🟢 ACTIVE"
	case StatusPaused:
		return "⏸️ PAUSED (" + m.PauseCause + ")"
	case StatusRevoked:
		return "⛔ REVOKED"
	case StatusExpired:
		return "⌛ EXPIRED"
	}
	return "unknown"
}

func ts(t time.Time) string { return t.UTC().Format(time.RFC3339) }

func link(label, sub string) string { return "[" + label + "](" + selfLink + sub + ")" }

func mandateLink(mid uint64) string {
	s := strconv.FormatUint(mid, 10)
	return link("#"+s, ":m/"+s)
}

func notFound() string {
	return "# 404\n\nMandate or page not found. " + link("Back to Leash", "") + "\n"
}

const footer = "\n---\n\nBuilt on Gno.land. Not affiliated with or endorsed by Gno.land.\n"

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Leash\n\n")
	sb.WriteString("Sessions cap what an agent can spend. Leash notices when it's being attacked and shuts it down, with a public receipt.\n\n")
	solvency := "✅ locked ≤ bank"
	if totalLocked > realmBalance() {
		solvency = "🚨 INSOLVENT"
	}
	sb.WriteString("| Metric | Value |\n|---|---|\n")
	sb.WriteString("| Mandates | " + strconv.Itoa(mandates.Size()) + " |\n")
	sb.WriteString("| Active | " + strconv.Itoa(counts[StatusActive]) + " |\n")
	sb.WriteString("| Paused | " + strconv.Itoa(counts[StatusPaused]) + " |\n")
	sb.WriteString("| Revoked | " + strconv.Itoa(counts[StatusRevoked]) + " |\n")
	sb.WriteString("| Expired | " + strconv.Itoa(counts[StatusExpired]) + " |\n")
	sb.WriteString("| Total locked | " + fmtGNOT(totalLocked) + " |\n")
	sb.WriteString("| Solvency | " + solvency + " |\n\n")

	sb.WriteString("## Newest mandates\n\n")
	now := time.Now()
	n := 0
	mandates.ReverseIterate("", "", func(_ string, v any) bool {
		m := v.(*Mandate)
		sb.WriteString("- " + mandateLink(uint64(m.ID)) + ": " + badge(m, now) + ", " + fmtGNOT(m.Balance) + "\n")
		n++
		return n >= RecentOnHome
	})
	if n == 0 {
		sb.WriteString("_No mandates yet._\n")
	}
	sb.WriteString("\n" + link("Function reference ($help)", "$help") + "\n")
	sb.WriteString(footer)
	return sb.String()
}

func renderMandate(m *Mandate) string {
	now := time.Now()
	p := m.Policy
	spent, txs := lp.WindowUsage(p, m.Spends.Slice(), now)
	denials := lp.DenialsInWindow(p, m.Denials.Slice(), now)
	mid := uint64(m.ID)
	sid := strconv.FormatUint(mid, 10)

	var sb strings.Builder
	sb.WriteString("# Mandate #" + sid + "\n\n")
	sb.WriteString("**Status:** " + badge(m, now) + "\n\n")
	sb.WriteString("| | |\n|---|---|\n")
	sb.WriteString("| Owner | " + code(string(m.Owner)) + " |\n")
	sb.WriteString("| Agent | " + code(string(m.Agent)) + " |\n")
	sb.WriteString("| Balance | " + fmtGNOT(m.Balance) + " |\n\n")

	sb.WriteString("## Window budget\n\n")
	sb.WriteString(code(bar(spent, p.WindowCap, barCells)) + " " + fmtNum(spent) + " / " + fmtGNOT(p.WindowCap) + "\n\n")
	sb.WriteString("Transactions in window: " + strconv.Itoa(txs) + " / " + strconv.Itoa(p.MaxTxPerWindow) + "\n\n")

	sb.WriteString("## Policy\n\n| Rule | Value |\n|---|---|\n")
	sb.WriteString("| Per-transaction cap | " + fmtGNOT(p.PerTxCap) + " |\n")
	sb.WriteString("| Window cap | " + fmtGNOT(p.WindowCap) + " |\n")
	sb.WriteString("| Window | " + i64(int64(p.Window/time.Second)) + " s (sliding) |\n")
	sb.WriteString("| Max transactions per window | " + strconv.Itoa(p.MaxTxPerWindow) + " |\n")
	sb.WriteString("| Trip after | " + strconv.Itoa(p.TripAfter) + " suspicious refusals in window |\n")
	sb.WriteString("| Expires | " + ts(p.Expires) + " |\n\n")

	sb.WriteString("## Payees\n\n")
	if m.Payees.Size() == 0 {
		sb.WriteString("_No payees._\n\n")
	} else {
		sb.WriteString("| Address | Label |\n|---|---|\n")
		m.Payees.Iterate("", "", func(_ string, v any) bool {
			py := v.(*Payee)
			sb.WriteString("| " + code(string(py.Addr)) + " | " + cell(py.Label) + " |\n")
			return false
		})
		sb.WriteString("\n")
	}

	sb.WriteString("## Counters\n\n| Counter | Value |\n|---|---|\n")
	sb.WriteString("| Total spent | " + fmtGNOT(m.TotalSpent) + " |\n")
	sb.WriteString("| Approved spends | " + i64(m.SpendCount) + " |\n")
	sb.WriteString("| Refused attempts | " + i64(m.TotalDenied) + " |\n")
	sb.WriteString("| Suspicious refusals in window | " + strconv.Itoa(denials) + " / " + strconv.Itoa(p.TripAfter) + " |\n")
	sb.WriteString("| Blocked while inactive | " + i64(m.BlockedWhilePaused) + " |\n\n")

	sb.WriteString(link("Audit log", ":m/"+sid+"/log") + " · " + link("Home", "") + "\n")
	return sb.String()
}

func renderLog(m *Mandate) string {
	sid := strconv.FormatUint(uint64(m.ID), 10)
	var sb strings.Builder
	sb.WriteString("# Mandate #" + sid + ": audit log\n\n")
	if !m.TrippedAt.IsZero() {
		// A trip fires on the push that makes the in-window count reach TripAfter,
		// and each push adds at most one, so the count at trip time is TripAfter.
		sb.WriteString("> 🚨 Circuit breaker tripped at " + ts(m.TrippedAt) + " after " + strconv.Itoa(m.Policy.TripAfter) + " suspicious refusals.\n\n")
	}
	entries := m.Log.Newest(LogPageSize)
	sb.WriteString("Newest " + strconv.Itoa(len(entries)) + " of " + strconv.FormatUint(m.Log.Total(), 10) + " logged attempts. ")
	sb.WriteString("Attempts while inactive are counted, not logged: " + i64(m.BlockedWhilePaused) + ".\n\n")
	if len(entries) == 0 {
		sb.WriteString("_No attempts yet._\n\n")
	} else {
		sb.WriteString("| # | Time (UTC) | Height | Result | Reason | Amount | To | Memo |\n|---|---|---|---|---|---|---|---|\n")
		for _, a := range entries {
			res := "🛑"
			if a.OK {
				res = "✅"
			}
			sb.WriteString("| " + strconv.FormatUint(a.Seq, 10) + " | " + ts(a.At) + " | " + i64(a.Height) + " | " + res + " | " + string(a.Reason) + " | " + fmtGNOT(a.Amount) + " | " + addrCell(a.To) + " | " + cell(a.Memo) + " |\n")
		}
		sb.WriteString("\n")
	}
	sb.WriteString(link("Mandate", ":m/"+sid) + " · " + link("Home", "") + "\n")
	return sb.String()
}

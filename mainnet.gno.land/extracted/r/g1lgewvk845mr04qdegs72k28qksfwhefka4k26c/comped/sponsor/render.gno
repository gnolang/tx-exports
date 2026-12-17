package sponsor

import (
	"strings"

	comped "gno.land/p/g1lgewvk845mr04qdegs72k28qksfwhefka4k26c/comped/v0"
)

// gnot formats ugnot as GNOT with six decimals.
func gnot(u int64) string {
	neg := u < 0
	if neg {
		u = -u
	}
	frac := itoa(u % 1_000_000)
	for len(frac) < 6 {
		frac = "0" + frac
	}
	s := itoa(u/1_000_000) + "." + frac
	if neg {
		s = "-" + s
	}
	return s
}

func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func capText(v int64) string {
	if v == 0 {
		return "off"
	}
	return gnot(v) + " GNOT"
}

// Render is the public ledger: what is left, what was covered, what was
// refused and why, and every change to the rules.
func Render(path string) string {
	var b strings.Builder
	t := now()
	b.WriteString("# The tab\n\n")
	b.WriteString("This realm pays for allowed calls to the projects below, under the rules on this page. Every covered call, refusal and rule change is written here.\n\n")
	if paused {
		b.WriteString("**Paused.** No calls are covered until the owner resumes.\n\n")
	}
	if ledger.Tripped {
		b.WriteString("**Breaker open** since " + ledger.TrippedAt.UTC().Format("2006-01-02 15:04 UTC") + ". Coverage stopped itself; the owner resets it.\n\n")
	}

	b.WriteString("## Behind the bar\n\n")
	b.WriteString("| | |\n| --- | --- |\n")
	b.WriteString("| Budget left | " + gnot(budget()) + " GNOT |\n")
	b.WriteString("| Spent this window | " + gnot(ledger.ProjectWindow(t, cfg.Window)) + " of " + capText(cfg.ProjectWindowCap) + " |\n")
	b.WriteString("| Spent in total | " + gnot(ledger.ProjectTotal) + " GNOT (fees " + gnot(ledger.FeeSpent) + ", storage " + gnot(ledger.DepositSpent) + ") |\n")
	b.WriteString("| Calls covered | " + itoa(int64(ledger.Covered)) + " |\n")
	b.WriteString("| Unique addresses | " + itoa(int64(ledger.UniqueUsers())) + " |\n")
	b.WriteString("| Unique identities seen | " + itoa(int64(ledger.UniqueIdentities())) + " |\n")
	b.WriteString("| Grants confirmed by the project's realm | " + itoa(int64(ledger.Confirmed)) + " |\n")
	b.WriteString("| Grants attested by the operator | " + itoa(int64(ledger.Attested)) + " |\n")
	b.WriteString("| Grants open | " + itoa(int64(ledger.OpenGrants())) + " |\n")
	b.WriteString("| Grants left unused (strikes) | " + itoa(int64(ledger.Expired)) + " |\n")
	b.WriteString("| Refused | " + itoa(int64(ledger.Refused)) + " |\n\n")

	if ledger.Refused > 0 {
		b.WriteString("## Refused, by reason\n\n| Reason | Count |\n| --- | --- |\n")
		ledger.IterateRefusals(func(c comped.Code, n int) {
			b.WriteString("| " + string(c) + " | " + itoa(int64(n)) + " |\n")
		})
		b.WriteString("\n")
	}

	b.WriteString("## House rules\n\n")
	b.WriteString("| Rule | Setting |\n| --- | --- |\n")
	for _, a := range cfg.Allowed {
		b.WriteString("| Covered call | `" + a.PkgPath + "." + a.Func + "` (gas up to " + itoa(a.Limit.MaxGas) + ", storage up to " + itoa(a.Limit.MaxDeposit) + " ugnot, arguments up to " + itoa(int64(a.Limit.MaxArgsBytes)) + " bytes) |\n")
	}
	b.WriteString("| Most for one call | " + capText(cfg.GrantCap) + " |\n")
	b.WriteString("| Per person, per window | " + capText(cfg.IdentityWindowCap) + ", " + itoa(int64(cfg.MaxCallsPerWindow)) + " calls, window " + cfg.Window.String() + " |\n")
	b.WriteString("| Per person, ever | " + capText(cfg.IdentityTotalCap) + " |\n")
	b.WriteString("| Wait between calls | " + cfg.Cooldown.String() + " |\n")
	b.WriteString("| Whole project, per window | " + capText(cfg.ProjectWindowCap) + " |\n")
	b.WriteString("| Whole project, ever | " + capText(cfg.ProjectTotalCap) + " |\n")
	b.WriteString("| Kept in reserve | " + gnot(cfg.ReserveFloor) + " GNOT |\n")
	if cfg.NewUsersOnly {
		b.WriteString("| Newcomers only | holding at most " + gnot(cfg.NewUserMaxBalance) + " GNOT |\n")
	}
	if cfg.FirstTimeOnly {
		b.WriteString("| First call only | one covered call per address |\n")
	}
	if cfg.RequireVoucher {
		b.WriteString("| Identity | a voucher from the project's login is required |\n")
	}
	if cfg.OneOpenGrant {
		b.WriteString("| Open grants | one at a time, used within " + cfg.GrantTTL.String() + " |\n")
	}
	b.WriteString("| Unused grants allowed | " + itoa(int64(cfg.MaxStrikes)) + ", then no more |\n")
	b.WriteString("| Breaker | over " + capText(cfg.Breaker.MaxSpend) + " or " + itoa(int64(cfg.Breaker.MaxRefusals)) + " refusals in " + cfg.Breaker.Period.String() + " |\n")
	b.WriteString("| Loosening waits | " + loosenDelay.String() + " |\n\n")

	if w := cfg.WorstCaseUnused(); w >= 0 {
		b.WriteString("**Worst case.** One person can take at most " + gnot(w) + " GNOT in grants they never use. ")
	}
	if w := cfg.WorstCaseWindow(); w >= 0 {
		b.WriteString("The whole project can lose at most " + gnot(w) + " GNOT in one window. ")
	}
	b.WriteString("No key can loosen a rule faster than " + loosenDelay.String() + ".\n\n")
	if pendingCfg != nil {
		b.WriteString("A change that loosens the rules takes effect at " + pendingAt.UTC().Format("2006-01-02 15:04 UTC") + ".\n\n")
	}

	b.WriteString("## Recent\n\n| Time (UTC) | Block | What | Who | Call | Fee | Storage | Note |\n| --- | --- | --- | --- | --- | --- | --- | --- |\n")
	for _, e := range ledger.History(20) {
		who := ""
		if e.User != "" {
			who = short(e.User)
		}
		what := e.Kind
		if e.Mode != "" && e.Kind == "covered" {
			what = "covered (" + e.Mode + ")"
		}
		if e.Code != "" {
			what = "refused: " + string(e.Code)
		}
		fee, dep := "", ""
		if e.Kind == "covered" {
			fee, dep = itoa(e.Fee), itoa(e.Deposit)
		}
		b.WriteString("| " + e.At.UTC().Format("01-02 15:04:05") + " | " + itoa(e.Height) + " | " + what + " | " + who + " | " + e.Call + " | " + fee + " | " + dep + " | " + strings.ReplaceAll(e.Note, "|", "/") + " |\n")
	}
	b.WriteString("\nOwner " + short(owner) + " · operator " + short(operator) + " · amounts in ugnot unless marked GNOT.\n")
	return b.String()
}

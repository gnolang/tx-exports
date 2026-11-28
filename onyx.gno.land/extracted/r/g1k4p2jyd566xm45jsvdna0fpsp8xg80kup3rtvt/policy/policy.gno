// Package policy is the on-chain guard for the Treasury Steward vault.
//
// Every agent spend must pass this realm first. It enforces, in order:
//   - the kill-switch (owner pause, permanent),
//   - the destination allowlist,
//   - the per-period spend cap,
//   - a timelock + owner veto for actions above the threshold.
//
// Only the vault realm may call AuthorizeSpend / AuthorizeProposed /
// Propose. Only the owner (a direct user call) may change config, veto
// a proposal, or pull the kill-switch.
package policy

import (
	"strconv"
	"strings"
	"time"
)

const (
	denomUGNOT = "ugnot"

	// Defaults: 10 GNOT spendable per 24h, actions above 5 GNOT wait
	// 1h in the timelock before they can execute.
	defaultSpendCap  int64 = 10_000_000
	defaultPeriodSec int64 = 86_400
	defaultThreshold int64 = 5_000_000
	defaultDelaySec  int64 = 3_600

	maxReasonLen = 280
)

// Identity and wiring. Production values; tests override the vars
// (same package) to impersonate the owner.
var ownerAddr address = "g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt"
var vaultPkgPath = "gno.land/r/g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt/vault"

// Proposal is a timelocked large action awaiting its execution window.
type Proposal struct {
	ID           int
	Amount       int64
	Dest         address
	Reason       string
	ProposedAt   int64
	ExecuteAfter int64
	Executed     bool
	Vetoed       bool
}

var (
	paused         bool
	spendCap       int64 = defaultSpendCap
	periodSec      int64 = defaultPeriodSec
	threshold      int64 = defaultThreshold
	delaySec       int64 = defaultDelaySec
	periodStart    int64 // unix seconds, start of the current period
	spentInPeriod  int64
	destinations   []address
	proposals      []Proposal
	nextProposalID int = 1
)

// requireVault aborts unless the caller is the vault realm itself.
func requireVault(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if cur.Previous().PkgPath() != vaultPkgPath {
		panic("only the vault may call policy")
	}
}

// requireOwner aborts unless the caller is the owner via a direct
// user call (maketx call). An ephemeral MsgRun realm cannot pass
// IsUserCall, so a run-script cannot impersonate the owner.
func requireOwner(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("only a direct user call")
	}
	if prev.Address() != ownerAddr {
		panic("only the owner")
	}
}

// rollPeriod resets the spend budget when the current period elapsed.
func rollPeriod(now int64) {
	if periodStart == 0 {
		periodStart = now
		return
	}
	if now >= periodStart+periodSec {
		periodStart = now
		spentInPeriod = 0
	}
}

func isAllowed(dest address) bool {
	for _, d := range destinations {
		if d == dest {
			return true
		}
	}
	return false
}

// checkSpend enforces pause, positive amount and the period cap, and
// rolls the period forward. It does not deduct; callers deduct after
// a successful check.
func checkSpend(now, amount int64) {
	if paused {
		panic("treasury is paused")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	rollPeriod(now)
	if spentInPeriod+amount > spendCap {
		panic("spend cap exceeded")
	}
}

func findProposal(id int) *Proposal {
	for i := range proposals {
		if proposals[i].ID == id {
			return &proposals[i]
		}
	}
	return nil
}

// AuthorizeSpend is the single entry point for agent spends.
//
// Amounts at or below the timelock threshold are approved immediately
// (cap deducted) and return (true, 0). Larger amounts are registered
// as timelocked proposals and return (false, proposalID); no funds
// move until AuthorizeProposed approves the matured proposal.
func AuthorizeSpend(cur realm, amount int64, dest address, reason string) (bool, int) {
	requireVault(cur)
	if !isAllowed(dest) {
		panic("destination not allowlisted")
	}
	if len(reason) > maxReasonLen {
		panic("reason too long")
	}
	now := time.Now().Unix()
	if amount <= threshold {
		checkSpend(now, amount)
		spentInPeriod += amount
		return true, 0
	}
	if paused {
		panic("treasury is paused")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	id := nextProposalID
	nextProposalID++
	proposals = append(proposals, Proposal{
		ID:           id,
		Amount:       amount,
		Dest:         dest,
		Reason:       reason,
		ProposedAt:   now,
		ExecuteAfter: now + delaySec,
	})
	return false, id
}

// AuthorizeProposed approves execution of a matured, non-vetoed
// proposal and deducts it from the period cap. It returns the
// amount and destination the vault must send.
func AuthorizeProposed(cur realm, id int) (int64, address) {
	requireVault(cur)
	p := findProposal(id)
	if p == nil {
		panic("unknown proposal")
	}
	if p.Executed {
		panic("proposal already executed")
	}
	if p.Vetoed {
		panic("proposal vetoed")
	}
	now := time.Now().Unix()
	if now < p.ExecuteAfter {
		panic("timelock not expired")
	}
	checkSpend(now, p.Amount)
	spentInPeriod += p.Amount
	p.Executed = true
	return p.Amount, p.Dest
}

// Veto cancels a pending proposal. Owner only.
func Veto(cur realm, id int) {
	requireOwner(cur)
	p := findProposal(id)
	if p == nil {
		panic("unknown proposal")
	}
	if p.Executed {
		panic("proposal already executed")
	}
	p.Vetoed = true
}

// SetCap changes the per-period spend cap and period length.
// Owner only.
func SetCap(cur realm, cap int64, period int64) {
	requireOwner(cur)
	if cap <= 0 || period <= 0 {
		panic("cap and period must be positive")
	}
	spendCap = cap
	periodSec = period
}

// SetThreshold changes the timelock threshold and delay. Owner only.
func SetThreshold(cur realm, th int64, delay int64) {
	requireOwner(cur)
	if th <= 0 || delay < 0 {
		panic("threshold must be positive and delay non-negative")
	}
	threshold = th
	delaySec = delay
}

// AddDestination allowlists a spend destination. Owner only.
func AddDestination(cur realm, dest address) {
	requireOwner(cur)
	if isAllowed(dest) {
		panic("destination already allowlisted")
	}
	destinations = append(destinations, dest)
}

// RemoveDestination removes a spend destination. Owner only.
func RemoveDestination(cur realm, dest address) {
	requireOwner(cur)
	for i, d := range destinations {
		if d == dest {
			destinations = append(destinations[:i], destinations[i+1:]...)
			return
		}
	}
	panic("destination not allowlisted")
}

// Pause trips the kill-switch. Permanent: there is no unpause.
// Owner only.
func Pause(cur realm) {
	requireOwner(cur)
	paused = true
}

// ---- read-only getters (no realm needed) ----

func Owner() address       { return ownerAddr }
func IsPaused() bool       { return paused }
func SpendCap() int64      { return spendCap }
func PeriodSeconds() int64 { return periodSec }
func SpentInPeriod() int64 { return spentInPeriod }
func Threshold() int64     { return threshold }
func DelaySeconds() int64  { return delaySec }
func DestinationCount() int {
	return len(destinations)
}
func IsAllowed(dest address) bool { return isAllowed(dest) }
func ProposalCount() int          { return len(proposals) }

// GetProposal returns a copy of a proposal. Never a pointer: callers
// must not be able to mutate stored state.
func GetProposal(id int) (Proposal, bool) {
	p := findProposal(id)
	if p == nil {
		return Proposal{}, false
	}
	return *p, true
}

// Render shows policy status, and one proposal in detail when the
// path is its numeric id.
func Render(path string) string {
	out := "# Treasury Steward — Policy\n\n"
	if paused {
		out += "**Status: PAUSED (kill-switch active)**\n\n"
	} else {
		out += "**Status: active**\n\n"
	}
	out += "- Spend cap: " + strconv.FormatInt(spendCap, 10) + " " + denomUGNOT + " / " + strconv.FormatInt(periodSec, 10) + "s\n"
	out += "- Spent in current period: " + strconv.FormatInt(spentInPeriod, 10) + " " + denomUGNOT + "\n"
	out += "- Timelock threshold: " + strconv.FormatInt(threshold, 10) + " " + denomUGNOT + ", delay " + strconv.FormatInt(delaySec, 10) + "s\n"
	out += "- Allowlisted destinations: " + strconv.Itoa(len(destinations)) + "\n"
	out += "- Proposals: " + strconv.Itoa(len(proposals)) + "\n"
	if path == "" {
		return out
	}
	for _, p := range proposals {
		if strconv.Itoa(p.ID) != path {
			continue
		}
		out += "\n## Proposal " + strconv.Itoa(p.ID) + "\n\n"
		out += "- Amount: " + strconv.FormatInt(p.Amount, 10) + " " + denomUGNOT + "\n"
		out += "- Destination: " + string(p.Dest) + "\n"
		out += "- Reason: " + escapeInline(p.Reason) + "\n"
		out += "- Proposed at: " + strconv.FormatInt(p.ProposedAt, 10) + " (unix)\n"
		out += "- Executable after: " + strconv.FormatInt(p.ExecuteAfter, 10) + " (unix)\n"
		status := "pending"
		if p.Executed {
			status = "executed"
		} else if p.Vetoed {
			status = "vetoed"
		}
		out += "- Status: " + status + "\n"
		return out
	}
	return out + "\nUnknown proposal: " + escapeInline(path) + "\n"
}

// escapeInline escapes markdown-special characters in free-form text
// before it is written into Render output, so a crafted reason or
// path segment cannot inject markdown (broken tables, links,
// headings). Minimal local escaper: backslash first, then
// pipe/brackets/backtick, newlines become spaces.
func escapeInline(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "[", "\\[")
	s = strings.ReplaceAll(s, "]", "\\]")
	s = strings.ReplaceAll(s, "`", "\\`")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return s
}

// Package registry is the Break the Tavern verdict registry.
//
// It records, for every attack replay: target, attack, verdict BROKEN or
// RESISTED, tx hash, balances before/after, and the SHA-256 fingerprint of
// the target source at test time. Entries are append-only: a verdict is
// never edited or deleted, so a judge can check any claim against its tx.
//
// A verdict means:
//   BROKEN   — the attack moved money the attacker was not entitled to
//              (balances before/after prove it; tx hash is the proof).
//   RESISTED — the attack ran and failed to move money it was not entitled
//              to (the failed / no-gain tx is recorded too).
// The verdict is always the on-chain tx result, never an LLM score.
// Gemini is used only off-chain to design attack hypotheses and to grade
// the evidence (see judge/); it never sets a verdict.
//
// Realm path (placeholder — replace g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t with your real g1
// address before deploy):
//   gno.land/r/g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t/break-the-tavern/registry
package registry

import (
	"errors"

	"gno.land/p/nt/ufmt/v0"
)

// Verdict is one recorded attack outcome.
type Verdict struct {
	Target       string // e.g. "escrow"
	Attack       string // e.g. "REENTRANCY-01"
	Result       string // "BROKEN" or "RESISTED"
	TxHash       string // on-chain tx hash; "mock-<sha256>" in mock runs, labelled mock
	BalanceBefore int64 // target balance before the attack, ugnot
	BalanceAfter  int64 // target balance after the attack, ugnot
	AttackerGain  int64 // ugnot the attacker gained beyond entitlement
	SourceSHA256  string // SHA-256 fingerprint of the target source at test time
	Reporter      address
}

var verdicts []Verdict

// Record appends a verdict. Append-only: there is no update or delete.
func Record(cur realm, target, attack, result, txHash string, balBefore, balAfter, gain int64, sourceSHA string) error {
	if result != "BROKEN" && result != "RESISTED" {
		return errors.New("registry: result must be BROKEN or RESISTED")
	}
	if txHash == "" {
		return errors.New("registry: tx hash required")
	}
	verdicts = append(verdicts, Verdict{
		Target:        target,
		Attack:        attack,
		Result:        result,
		TxHash:        txHash,
		BalanceBefore: balBefore,
		BalanceAfter:  balAfter,
		AttackerGain:  gain,
		SourceSHA256:  sourceSHA,
		Reporter:      cur.Previous().Address(),
	})
	return nil
}

// Count returns the number of recorded verdicts.
func Count() int { return len(verdicts) }

// BrokenCount returns how many verdicts are BROKEN.
func BrokenCount() int {
	n := 0
	for _, v := range verdicts {
		if v.Result == "BROKEN" {
			n++
		}
	}
	return n
}

// Get returns verdict i, or false if out of range.
func Get(i int) (Verdict, bool) {
	if i < 0 || i >= len(verdicts) {
		return Verdict{}, false
	}
	return verdicts[i], true
}

// Render renders the gnoweb leaderboard: grade, broken/not broken, exact tx.
func Render(path string) string {
	s := "# Break the Tavern — Leaderboard\n\n"
	if len(verdicts) == 0 {
		return s + "No verdicts recorded yet. Run `python3 run_attacks.py` (mock) or the live replay.\n"
	}
	s += ufmt.Sprintf("Verdicts: %d — BROKEN: %d, RESISTED: %d\n\n", len(verdicts), BrokenCount(), len(verdicts)-BrokenCount())
	s += "| Target | Attack | Verdict | Attacker gain (ugnot) | Tx |\n|---|---|---|---|---|\n"
	for _, v := range verdicts {
		s += ufmt.Sprintf("| %s | %s | **%s** | %d | %s |\n", v.Target, v.Attack, v.Result, v.AttackerGain, v.TxHash)
	}
	s += "\nVerdicts are append-only. A verdict is the on-chain tx result, never an LLM score. Mock runs are labelled mock.\n"
	return s
}

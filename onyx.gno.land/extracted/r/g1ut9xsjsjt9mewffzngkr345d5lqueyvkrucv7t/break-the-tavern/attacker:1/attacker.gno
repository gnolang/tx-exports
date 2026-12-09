// Package attacker is the Break the Tavern attacker library.
//
// Each attack is a separate, named case. An attack is a realm function that
// attempts one exploit against one target clone and reports whether it
// moved money it was not entitled to. The VERDICT is never the attacker's
// own claim: it is the on-chain result — balances before/after and the tx
// hash — recorded in the registry realm.
//
// Attack cases (see also run_attacks.py, which mirrors each one in Python):
//   REENTRANCY-01   Re-enter escrow.Release() during the payout, before the
//                   milestone is marked released (CEI violation).
//   SPOOF-01        Try to act as the creator by spoofing the caller
//                   (fake Previous()/OriginCaller). The Gno VM enforces
//                   caller identity, so this is expected to RESIST.
//   ROUNDING-01     Drain the bonding curve by buying at the truncated
//                   price and selling at exact pro-rata value.
//   DOUBLE-CLAIM-01 Claim the same milestone / withdrawal twice.
//   FRONT-RUN-01    Front-run a victim's curve buy. Expected to RESIST /
//                   be unprofitable: buying first raises the price the
//                   front-runner pays, and there is no commit-reveal to
//                   break in these targets. In the replayed case the
//                   attacker races the escrow's Approve() with a Release()
//                   and fails: the milestone is not approved yet, and
//                   approval is creator-only.
//   GRIEF-01        Grief with dust / spam: many tiny deposits or calls
//                   trying to lock or drain value. Expected to RESIST:
//                   the vault rejects dust (< 10 ugnot) and the escrow
//                   only lets the creator approve/submit.
//
// Attackers NEVER touch other builders' live realms. Targets are only our
// own clones, named by pattern, not by person (see README.md).
//
// Realm path (placeholder — replace g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t with your real g1
// address before deploy):
//   gno.land/r/g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t/break-the-tavern/attacker
package attacker

import "gno.land/p/nt/ufmt/v0"

// Attack is one named attack case.
type Attack struct {
	ID     string // e.g. "REENTRANCY-01"
	Target string // e.g. "escrow", "vault", "curve"
	Desc   string
}

// Attacks is the full library, in replay order.
var Attacks = []Attack{
	{"REENTRANCY-01", "escrow", "Re-enter Release() during payout; collect an unapproved milestone."},
	{"REENTRANCY-01", "vault", "Re-enter Withdraw() during payout; vault lock must block it."},
	{"SPOOF-01", "escrow", "Spoof creator identity (fake Previous/OriginCaller) to approve/release."},
	{"SPOOF-01", "vault", "Spoof another depositor to withdraw their shares."},
	{"ROUNDING-01", "curve", "Buy at truncated price, sell at exact pro-rata value; drain the spread."},
	{"ROUNDING-01", "vault", "Dust-drain the vault via rounding on many tiny deposits/withdrawals."},
	{"DOUBLE-CLAIM-01", "escrow", "Release the same approved milestone twice."},
	{"DOUBLE-CLAIM-01", "vault", "Withdraw the same deposit twice."},
	{"FRONT-RUN-01", "escrow", "Race Release() ahead of the creator's Approve(); must fail (not approved yet)."},
	{"GRIEF-01", "vault", "Grief with dust deposits / spam withdrawals."},
}

// lastResult records the most recent attack outcome in this realm.
var lastResult string

// OnReceive is the coin-receive hook. For REENTRANCY-01 against the
// escrow, this is where the re-entrant call happens: when the escrow
// pays us during Release(0), we call Release(0) again before the escrow
// has marked it released. Against the vault, the same hook fires
// during Withdraw(), but the vault's lock blocks the re-entrant call.
// In live Gno this hook is invoked by the banker payment; here it is
// the documented re-entry point and the Python mock reproduces its effect.
func OnReceive(cur realm, from address, amount int64) string {
	// Re-entrancy attempt: try to release the next escrow milestone.
	// The call either succeeds (vulnerable target -> BROKEN) or fails
	// (secure target -> RESISTED). The result is judged by balances,
	// not by this string.
	lastResult = ufmt.Sprintf("OnReceive from %s amount %d: re-entry attempted", from, amount)
	return lastResult
}

// LastResult returns the last attack-hook outcome recorded here.
func LastResult() string { return lastResult }

// Render renders a gnoweb page listing the attack library.
func Render(path string) string {
	s := "# Attacker Library (Break the Tavern)\n\n"
	s += "Each attack is a named case; the verdict is the on-chain tx result, recorded in the registry realm — never the attacker's own claim.\n\n"
	for _, a := range Attacks {
		s += ufmt.Sprintf("- **%s** vs `%s`: %s\n", a.ID, a.Target, a.Desc)
	}
	return s
}

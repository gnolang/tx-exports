package fund

import "gno.land/p/nt/ufmt/v0"

// ---- screening agent (session key, recommend only) ----

// RecommendWallet posts the agent's screening of a wallet as a salted
// commitment. Nothing about the result is published.
func RecommendWallet(cur realm, wallet address, commitment string) {
	assertAgent(cur)
	checkCommitment(commitment)
	refuseSubAccount(wallet)
	s := getStatus(wallet)
	if s == nil {
		s = &status{}
		eligibility.Set(wallet.String(), s)
	}
	s.screened = true
	// v14: the screening is on the trail (it names no wallet; the salted
	// commitment ties it to the agent's off-chain record).
	addTrail("screening agent", "The screening agent screened a wallet and posted its recommendation (commitment "+commitment[:12]+"…).")
}

// RecommendSubscription records that the agent screened a pending direct
// subscription (source of funds). The commitment covers its result.
func RecommendSubscription(cur realm, id int64, commitment string) {
	assertAgent(cur)
	checkCommitment(commitment)
	s := getSub(id)
	if s.status != subPending {
		panic("subscription is not pending")
	}
	s.screened = true
	addTrail("screening agent", ufmt.Sprintf("The screening agent screened subscription #%d and posted its recommendation (commitment %s…).", id, commitment[:12]))
}

// ---- compliance officer (master key, decides) ----

// DecideWallet records a wallet as eligible or not eligible for validDays
// (1 to 365), with a salted commitment to the off-chain file. v14: the
// screening agent must have screened the wallet since its last decision;
// otherwise the officer uses DecideWalletUnscreened, which gives a reason and
// is counted apart on the factsheet.
func DecideWallet(cur realm, wallet address, eligible bool, validDays int64, commitment string) {
	onlyRole(cur, officer, "compliance officer")
	decideWallet(wallet, eligible, validDays, commitment, "")
}

// unscreenedReasons are the reasons the officer may decide on a wallet
// without an agent screening on file.
var unscreenedReasons = []string{"agent-unavailable", "nominee-realm", "screened-elsewhere", "not-eligible-anyway"}

// DecideWalletUnscreened decides on a wallet with no agent screening on file,
// with one of the reason codes. The trail and the factsheet show it.
func DecideWalletUnscreened(cur realm, wallet address, eligible bool, validDays int64, commitment, reasonCode string) {
	onlyRole(cur, officer, "compliance officer")
	checkReason(reasonCode, unscreenedReasons)
	decideWallet(wallet, eligible, validDays, commitment, reasonCode)
}

func decideWallet(wallet address, eligible bool, validDays int64, commitment, unscreenedReason string) {
	if !wallet.IsValid() {
		panic("invalid address")
	}
	if isRole(wallet) {
		panic("role holders cannot invest")
	}
	refuseSubAccount(wallet)
	if wallet == fundAddr() || wallet == cashAddr() || wallet == escrowAddr() {
		panic("not an investor address")
	}
	if validDays < 1 || validDays > EligibilityMaxDays {
		panic("validDays must be 1 to 365")
	}
	checkCommitment(commitment)
	s := getStatus(wallet)
	if unscreenedReason == "" && (s == nil || !s.screened) {
		panic("no agent screening on file for this wallet: the screening agent screens it first, or use DecideWalletUnscreened with a reason")
	}
	if s == nil {
		s = &status{}
		eligibility.Set(wallet.String(), s)
	}
	if s.screened {
		walletsScreened++
	} else {
		walletsUnscreened++
	}
	s.eligible = eligible
	s.expiresAt = now() + validDays*86400
	s.commitment = commitment
	s.decidedAt = heightNow()
	s.screened = false
	closeRequest(wallet)
	word := "eligible"
	if !eligible {
		word = "not eligible"
	}
	// The trail names no wallet.
	if unscreenedReason != "" {
		addTrail("compliance", ufmt.Sprintf("A wallet was found %s, for %d days, without an agent screening (%s).", word, validDays, unscreenedReason))
		return
	}
	addTrail("compliance", ufmt.Sprintf("A wallet was found %s, for %d days, after the agent's screening.", word, validDays))
}

// DecideSubscription approves or rejects a pending direct subscription while
// the period is open. A rejection refunds in the same transaction, except
// for a restricted wallet, whose subscription is held instead.
func DecideSubscription(cur realm, id int64, approve bool, commitment string) {
	onlyRole(cur, officer, "compliance officer")
	requireState(stateOpen)
	checkCommitment(commitment)
	s := getSub(id)
	if s.status != subPending {
		panic("subscription is not pending")
	}
	if approve {
		if !isEligible(s.wallet) {
			panic("wallet is not eligible, or its eligibility has expired")
		}
		requireNoOrphanMoney() // an accepted subscription is irrevocable
		countScreening(s.screened)
		s.status = subApproved
		s.screened = false
		approvedEscrow += s.amount
		addTrail("compliance", ufmt.Sprintf("Subscription #%d approved.", id))
		return
	}
	if held(s.wallet, s.payee) {
		panic("wallet is restricted; the subscription is held")
	}
	countScreening(s.screened)
	closeSub(cur, s, true)
}

// Restrict blocks a wallet: its pending orders are held, not dealt or
// refunded, until the restriction is lifted. Shown only as "restricted".
func Restrict(cur realm, wallet address, commitment string) {
	onlyRole(cur, officer, "compliance officer")
	checkCommitment(commitment)
	refuseSubAccount(wallet)
	s := getStatus(wallet)
	if s == nil {
		s = &status{}
		eligibility.Set(wallet.String(), s)
	}
	if s.restricted {
		panic("already restricted")
	}
	s.restricted = true
	s.commitment = commitment
	s.decidedAt = heightNow()
	addTrail("compliance", "A wallet was restricted.")
}

// Lift removes a restriction.
func Lift(cur realm, wallet address, commitment string) {
	onlyRole(cur, officer, "compliance officer")
	checkCommitment(commitment)
	s := getStatus(wallet)
	if s == nil || !s.restricted {
		panic("not restricted")
	}
	s.restricted = false
	s.commitment = commitment
	s.decidedAt = heightNow()
	addTrail("compliance", "A restriction was lifted.")
}

// refuseSubAccount keeps compliance outcomes about nominee sub-accounts off
// the chain: the nominee handles them.
func refuseSubAccount(a address) {
	if isSubAccount(a) {
		panic("nominee sub-accounts are handled by the nominee, off-chain")
	}
}

func countScreening(screened bool) {
	if screened {
		decisionsScreened++
	} else {
		decisionsUnscreened++
	}
}

// WalletStatus tells a wallet where it stands: eligible or not, until when
// (unix seconds), and whether it is restricted. Nothing else is kept on-chain.
func WalletStatus(wallet address) (eligible bool, expiresAt int64, restricted bool) {
	s := getStatus(wallet)
	if s == nil {
		return false, 0, false
	}
	return s.eligible && now() < s.expiresAt, s.expiresAt, s.restricted
}

// Holding returns a wallet's shares and their value: at the last approved
// NAV per share; in a wind-down, at what is left per share after the last
// settlement, or during a distribution as valueOfHolder says.
func Holding(wallet address) (shares, value int64) {
	h := getHolder(wallet)
	if h == nil || h.shares == 0 {
		return 0, 0
	}
	return h.shares, valueOfHolder(h)
}

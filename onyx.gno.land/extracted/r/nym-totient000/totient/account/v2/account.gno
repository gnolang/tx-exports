// Package account is Totient Account: a standalone GNOT escrow realm keyed by
// Google identity (totient/v2). Anyone can deposit GNOT to a Google user's
// identity (for example via a share link), and the owner can send or pay
// without a wallet using a short-lived browser session key—or withdraw directly
// using a linked Adena wallet (totient.IdentityOf).
//
// Security boundaries:
//   - Existing totient/v2 realms are imported read-only / via Authorize and
//     remain completely untouched.
//   - Hard balance cap: MaxBalance (5 GNOT) per Google identity.
//   - Hard session spend cap: MaxSessionSpend (2 GNOT) per browser session key.
//   - Hard realm-wide cap: MaxTotalEscrow (25 GNOT) across all identities.
//   - The key-registry emergency pause freezes every outflow, wallet exits
//     included, until threshold attesters unpause: a forged Google key could
//     have linked a wallet too, so no path stays open while one is suspected.
//   - Deposit cannot tell whether an identity has ever signed in (totient/v2
//     does not export that). Coins sent to an identity nobody owns stay
//     locked, so clients must check the identity first (the web app does,
//     and share links carry the identity of the person who made them).
//   - Direct EOA check on Deposit/Withdraw and strict bank balance invariant so
//     unsafe.OriginSend can never credit phantom coins.
package account

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	keys "gno.land/r/nym-totient000/totient/keys/v2"
	totient "gno.land/r/nym-totient000/totient/v2"
)

const (
	// MaxBalance bounds how much GNOT a single Google identity can hold (5 GNOT),
	// limiting exposure while key-registry attesters are team-operated.
	MaxBalance int64 = 5_000_000
	// MaxSessionSpend bounds how much GNOT any single 1-hour browser session can
	// spend without a linked hardware/extension wallet.
	MaxSessionSpend int64 = 2_000_000
	// MaxTotalEscrow bounds the GNOT the whole realm can hold (25 GNOT), so
	// the worst case of a registry compromise is known in advance.
	MaxTotalEscrow int64 = 25_000_000
	// MinDeposit prevents dust-amount avl.Tree state spam across fake IDs.
	MinDeposit int64 = 50_000
	// MinSend bounds the smallest outgoing send or transfer.
	MinSend int64 = 1_000
)

var (
	balances      avl.Tree // identity (64 lowercase hex) -> int64 ugnot
	sessionSpent  avl.Tree // sessionPubHex (64 lowercase hex) -> int64 ugnot spent
	totalEscrowed int64
	deposits      int
	sends         int
	transfers     int
)

// SendAction is the canonical action string signed for Send.
func SendAction(to address, amount int64) string {
	return "account:send:" + to.String() + ":" + strconv.FormatInt(amount, 10)
}

// TransferAction is the canonical action string signed for Transfer.
func TransferAction(toIdentity string, amount int64) string {
	return "account:pay:" + toIdentity + ":" + strconv.FormatInt(amount, 10)
}

// Deposit credits attached ugnot to identity (a 64-char hex Totient identity).
// Anyone can deposit to fund a user via a share link, up to MaxBalance (5 GNOT).
func Deposit(cur realm, identity string) int64 {
	if keys.Paused() {
		panic("account: key registry is paused")
	}
	if !cur.Previous().IsUserCall() {
		panic("account: direct wallet call required")
	}
	id := mustIdentity(identity)
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount < MinDeposit {
		panic("account: deposit must send only ugnot, at least 50000 ugnot")
	}
	amount := sent[0].Amount
	bal := BalanceOf(id)
	if amount > MaxBalance-bal {
		panic("account: recipient balance exceeds 5 GNOT cap")
	}
	if amount > MaxTotalEscrow-totalEscrowed {
		panic("account: realm-wide 25 GNOT escrow cap reached")
	}
	ro := banker.NewReadonlyBanker()
	if ro.GetCoin(cur.Address(), "ugnot") < totalEscrowed+amount {
		panic("account: escrowed bank balance mismatch")
	}

	newBal := bal + amount
	setBalance(id, newBal)
	totalEscrowed += amount
	deposits++
	chain.Emit(
		"AccountDeposit",
		"identity", id,
		"from", cur.Previous().Address().String(),
		"amount", strconv.FormatInt(amount, 10),
		"balance", strconv.FormatInt(newBal, 10),
	)
	return newBal
}

// Send transfers amount ugnot from the authenticated Google identity's Totient
// Account to any valid g1... address, authorized by the browser session key.
func Send(cur realm, to address, amount int64, sessionPubHex string, seq int64, sigHex string) string {
	if keys.Paused() {
		panic("account: key registry is paused")
	}
	if !to.IsValid() || to == cur.Address() {
		panic("account: invalid recipient address")
	}
	if amount < MinSend {
		panic("account: amount must be at least 1000 ugnot")
	}
	id := totient.Authorize(cross(cur), sessionPubHex, SendAction(to, amount), seq, sigHex)
	bal := BalanceOf(id)
	if amount > bal {
		panic("account: insufficient balance")
	}
	spent := SessionSpentOf(sessionPubHex)
	if amount > MaxSessionSpend-spent {
		panic("account: exceeds 2 GNOT per-session spend cap")
	}

	setBalance(id, bal-amount)
	totalEscrowed -= amount
	sessionSpent.Set(sessionPubHex, spent+amount)
	sends++

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})

	chain.Emit("AccountSend", "identity", id, "to", to.String(), "amount", strconv.FormatInt(amount, 10))
	return id
}

// Transfer sends amount ugnot internally between two Google identities without
// requiring either side to hold a wallet.
func Transfer(cur realm, toIdentity string, amount int64, sessionPubHex string, seq int64, sigHex string) string {
	if keys.Paused() {
		panic("account: key registry is paused")
	}
	dst := mustIdentity(toIdentity)
	if amount < MinSend {
		panic("account: amount must be at least 1000 ugnot")
	}
	id := totient.Authorize(cross(cur), sessionPubHex, TransferAction(dst, amount), seq, sigHex)
	if dst == id {
		panic("account: cannot transfer to self")
	}
	srcBal := BalanceOf(id)
	if amount > srcBal {
		panic("account: insufficient balance")
	}
	dstBal := BalanceOf(dst)
	if amount > MaxBalance-dstBal {
		panic("account: recipient balance exceeds 5 GNOT cap")
	}
	spent := SessionSpentOf(sessionPubHex)
	if amount > MaxSessionSpend-spent {
		panic("account: exceeds 2 GNOT per-session spend cap")
	}

	setBalance(id, srcBal-amount)
	setBalance(dst, dstBal+amount)
	sessionSpent.Set(sessionPubHex, spent+amount)
	transfers++

	chain.Emit("AccountTransfer", "from", id, "to", dst, "amount", strconv.FormatInt(amount, 10))
	return id
}

// WithdrawWithWallet allows a wallet linked to a Google identity (totient/v2
// LinkWallet) to withdraw directly to any destination address without session
// caps. Like every other outflow, it waits while the key registry is paused.
func WithdrawWithWallet(cur realm, to address, amount int64) string {
	if keys.Paused() {
		panic("account: key registry is paused")
	}
	if !cur.Previous().IsUserCall() {
		panic("account: direct wallet call required")
	}
	if !to.IsValid() || to == cur.Address() {
		panic("account: invalid recipient address")
	}
	if amount < MinSend {
		panic("account: amount must be at least 1000 ugnot")
	}
	id, ok := totient.IdentityOf(cur.Previous().Address())
	if !ok {
		panic("account: this wallet is not linked to a Google identity")
	}
	bal := BalanceOf(id)
	if amount > bal {
		panic("account: insufficient balance")
	}

	setBalance(id, bal-amount)
	totalEscrowed -= amount
	sends++

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})

	chain.Emit(
		"AccountWithdraw",
		"identity", id,
		"wallet", cur.Previous().Address().String(),
		"to", to.String(),
		"amount", strconv.FormatInt(amount, 10),
	)
	return id
}

// BalanceOf returns an identity's balance in ugnot.
func BalanceOf(identity string) int64 {
	v := balances.Get(identity)
	if v == nil {
		return 0
	}
	return v.(int64)
}

// SessionSpentOf returns how many ugnot a session key has spent so far.
func SessionSpentOf(sessionPubHex string) int64 {
	v := sessionSpent.Get(sessionPubHex)
	if v == nil {
		return 0
	}
	return v.(int64)
}

// TotalEscrowed returns the total ugnot currently held across all accounts.
func TotalEscrowed() int64 { return totalEscrowed }

// AccountCount returns how many Google identities currently hold a non-zero balance.
func AccountCount() int { return balances.Size() }

// Stats returns machine-readable JSON metadata for the web UI and monitors.
func Stats() string {
	return `{"maxBalance":` + strconv.FormatInt(MaxBalance, 10) +
		`,"maxSessionSpend":` + strconv.FormatInt(MaxSessionSpend, 10) +
		`,"maxTotalEscrow":` + strconv.FormatInt(MaxTotalEscrow, 10) +
		`,"minDeposit":` + strconv.FormatInt(MinDeposit, 10) +
		`,"minSend":` + strconv.FormatInt(MinSend, 10) +
		`,"totalEscrowed":` + strconv.FormatInt(totalEscrowed, 10) +
		`,"accounts":` + strconv.Itoa(balances.Size()) +
		`,"deposits":` + strconv.Itoa(deposits) +
		`,"sends":` + strconv.Itoa(sends) +
		`,"transfers":` + strconv.Itoa(transfers) +
		`,"openClaims":` + strconv.Itoa(claims.Size()) +
		`,"claimsMade":` + strconv.Itoa(claimsMade) +
		`,"claimsDone":` + strconv.Itoa(claimsDone) + `}`
}

// Render prints account stats and optional single-identity lookup in gnoweb.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Totient Account\n\n")
	b.WriteString("GNOT escrow accounts keyed by Google identity (`totient/v2`). Anyone can deposit GNOT to a share link; owners send from a browser session with no wallet, or withdraw via a linked Adena wallet.\n\n")
	b.WriteString("> **Trust & Cap Notice:** Accounts are hard-capped at **5 GNOT** per Google identity (and **2 GNOT** per browser session) because the team still holds all three `keys/v2` attester keys and could theoretically forge a sign-in after the public delay.\n\n")

	if path != "" {
		if isLowerHex64(path) {
			b.WriteString("## Identity `" + path[:12] + "…`\n\n")
			b.WriteString("- Balance: **" + formatGnot(BalanceOf(path)) + "** (`" + strconv.FormatInt(BalanceOf(path), 10) + " ugnot`)\n\n")
		} else {
			b.WriteString("## Lookup\n\nInvalid identity path (expected 64 lowercase hex characters).\n\n")
		}
	}

	b.WriteString("| Metric | Value |\n| --- | --- |\n")
	b.WriteString("| Active funded accounts | " + strconv.Itoa(balances.Size()) + " |\n")
	b.WriteString("| Total escrowed | " + formatGnot(totalEscrowed) + " (`" + strconv.FormatInt(totalEscrowed, 10) + " ugnot`) |\n")
	b.WriteString("| Account cap | 5 GNOT (`5000000 ugnot`) |\n")
	b.WriteString("| Session spend cap | 2 GNOT (`2000000 ugnot`) |\n")
	b.WriteString("| Realm-wide cap | 25 GNOT (`25000000 ugnot`) |\n")
	if keys.Paused() {
		b.WriteString("| Status | **Paused**: the key registry is paused, so every deposit and outflow waits |\n")
	}
	b.WriteString("| Open claim links | " + strconv.Itoa(claims.Size()) + " (" + strconv.Itoa(claimsDone) + " of " + strconv.Itoa(claimsMade) + " claimed) |\n")
	b.WriteString("| Deposits / Sends / Transfers | " + strconv.Itoa(deposits) + " / " + strconv.Itoa(sends) + " / " + strconv.Itoa(transfers) + " |\n")
	return b.String()
}

func setBalance(id string, amount int64) {
	if amount == 0 {
		balances.Remove(id)
		return
	}
	balances.Set(id, amount)
}

func mustIdentity(id string) string {
	if !isLowerHex64(id) {
		panic("account: identity must be 64 lowercase hex characters")
	}
	return id
}

func isLowerHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	s := strconv.FormatInt(frac, 10)
	for len(s) < 6 {
		s = "0" + s
	}
	return strconv.FormatInt(whole, 10) + "." + strings.TrimRight(s, "0") + " GNOT"
}

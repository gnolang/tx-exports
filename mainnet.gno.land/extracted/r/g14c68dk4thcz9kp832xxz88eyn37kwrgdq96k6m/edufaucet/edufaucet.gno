// Package edufaucet is a demo consumer of Cachet: a faucet that pays only
// addresses with a verified university email domain. The gate is a call to
// cachet.HasDomainSuffix, plus cachet.BadgeMailbox to limit each inbox to one
// claim a week.
package edufaucet

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet"
)

const (
	Amount int64 = 1_000_000     // 1 GNOT per claim
	Period int64 = 7 * 24 * 3600 // once a week
)

// Suffixes accepted as university domains.
var Suffixes = []string{".edu", ".ac.uk", ".edu.au", ".ac.jp"}

var (
	lastClaim avl.Tree // mailbox ID (cachet.BadgeMailbox) -> int64 (unix seconds)
	claims    int
	paid      int64
	donated   int64
)

// Eligible reports whether addr holds a Cachet badge at a university domain,
// proven with a key taken from DNS (not a witnessed one anyone could propose).
func Eligible(addr address) bool {
	if t := cachet.BadgeTier(addr); t != "seeded" && t != "dnssec" {
		return false
	}
	for _, s := range Suffixes {
		if cachet.HasDomainSuffix(addr, s) {
			return true
		}
	}
	return false
}

// Claim pays Amount to a verified student or staff member, once per Period.
func Claim(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	caller := cur.Previous().Address()
	if !Eligible(caller) {
		panic("get a Cachet badge for your university email first")
	}
	now := time.Now().Unix()
	// One claim per mailbox per week: a badge can be moved to a fresh address by
	// emailing again, so limiting per address would let one inbox drain the faucet.
	mbox := cachet.BadgeMailbox(caller)
	if v := lastClaim.Get(mbox); v != nil && now-v.(int64) < Period {
		panic("this email address already claimed this week")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoins(cur.Address()).AmountOf("ugnot") < Amount {
		panic("faucet is empty: donate with Donate")
	}
	lastClaim.Set(mbox, now)
	claims++
	paid += Amount
	b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin("ugnot", Amount)))
	chain.Emit("FaucetClaim", "addr", caller.String(), "domain", cachet.DomainOf(caller))
}

// Donate refills the faucet with the ugnot sent along. The VM rejects a call
// whose coins are never read, so the send is read (and checked) here.
func Donate(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user (maketx call)")
	}
	amt := unsafe.OriginSend().AmountOf("ugnot")
	if amt <= 0 {
		panic("send some ugnot to donate")
	}
	donated += amt
	chain.Emit("FaucetDonation", "amount", strconv.FormatInt(amt, 10))
}

func Render(_ string) string {
	bal := banker.NewReadonlyBanker().GetCoins(chain.PackageAddress("gno.land/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/edufaucet")).AmountOf("ugnot")
	return "# Edu faucet\n\n" +
		"1 GNOT a week for anyone with a verified university email (" + strings.Join(Suffixes, ", ") + "), " +
		"proven by DKIM through [Cachet](/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet).\n\n" +
		"```go\nif !cachet.HasDomainSuffix(caller, \".edu\") { panic(\"students only\") }\n```\n\n" +
		"| Balance | Claims | Paid | Donated |\n|---|---|---|---|\n" +
		"| " + strconv.FormatInt(bal/1_000_000, 10) + " GNOT | " + strconv.Itoa(claims) + " | " + strconv.FormatInt(paid/1_000_000, 10) + " GNOT | " + strconv.FormatInt(donated/1_000_000, 10) + " GNOT |\n\n" +
		"[Claim]($help&func=Claim) · [Donate]($help&func=Donate&.send=1000000ugnot) · [Get a badge](/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet)\n"
}

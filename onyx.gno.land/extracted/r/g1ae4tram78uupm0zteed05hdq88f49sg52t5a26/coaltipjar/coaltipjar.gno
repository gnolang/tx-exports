// Package coaltipjar is the smallest consumer of coalqrc: a "sealed tip jar".
//
// Anyone can tip an address that has a FINAL seal in coalqrc. The tips can
// leave only with a Lamport one-time signature of that address, verified by
// coalqrc.Authorize. The one line that does the work is:
//
//	coalqrc.Authorize(cross(cur), addr, leaf, "withdraw:<to>:<amount>", sig, other, pathSha, pathKec)
package coaltipjar

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalqrc"
)

const realmPath = "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coaltipjar"

var (
	jars   = avl.NewTree() // addr -> int64 (ugnot)
	owed   int64           // sum of all jars
	tipped int64           // all-time tips
	paid   int64           // all-time withdrawals
)

func i(n int64) string { return strconv.FormatInt(n, 10) }

func bank() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(realmPath), "ugnot")
}

// BalanceOf returns the tips waiting for addr, in ugnot.
func BalanceOf(addr address) int64 {
	if raw := jars.Get(string(addr)); raw != nil {
		return raw.(int64)
	}
	return 0
}

// WithdrawPayload is the payload the owner signs with a Lamport leaf.
func WithdrawPayload(to address, amount int64) string {
	return "withdraw:" + string(to) + ":" + i(amount)
}

// Tip puts the attached ugnot into the jar of `to`, which must hold a FINAL
// seal in coalqrc. Direct user call only (maketx call -send ...ugnot).
func Tip(cur realm, to address) {
	if !cur.Previous().IsUserCall() {
		panic("Tip: direct user call (maketx call -send) only")
	}
	if !coalqrc.IsSealed(to) {
		panic("Tip: " + string(to) + " has no final seal in coalqrc; seal it first")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("Tip: send a positive amount of ugnot only")
	}
	jars.Set(string(to), BalanceOf(to)+sent[0].Amount)
	owed += sent[0].Amount
	tipped += sent[0].Amount
	chain.Emit("Tip", "to", string(to), "amount", i(sent[0].Amount), "from", string(cur.Previous().Address()))
	assertBacked()
}

// Withdraw sends amount from addr's jar to `to`, authorised by the Lamport
// signature of addr's coalqrc seal over the payload "withdraw:<to>:<amount>".
// Anyone may submit it; the signature is the authority and is spent once.
func Withdraw(cur realm, addr, to address, amount, leaf int64, sigHex, otherHex, pathShaHex, pathKecHex string) {
	if !to.IsValid() || amount <= 0 {
		panic("Withdraw: valid destination and positive amount required")
	}
	if amount > BalanceOf(addr) {
		panic("Withdraw: insufficient jar balance")
	}
	if err := coalqrc.Authorize(cross(cur), addr, leaf, WithdrawPayload(to, amount), sigHex, otherHex, pathShaHex, pathKecHex); err != nil {
		panic(err.Error())
	}
	jars.Set(string(addr), BalanceOf(addr)-amount)
	owed -= amount
	paid += amount
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.Coin{Denom: "ugnot", Amount: amount}})
	chain.Emit("Withdraw", "addr", string(addr), "to", string(to), "amount", i(amount), "leaf", i(leaf))
	assertBacked()
}

func assertBacked() {
	if b := bank(); b < owed {
		panic("invariant violated: bank " + i(b) + " < owed " + i(owed))
	}
}

// Render: "" overview; account/<addr>.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if strings.HasPrefix(path, "account/") {
		a := address(strings.TrimPrefix(path, "account/"))
		kind, _, final := coalqrc.SealInfo(a)
		st := "no seal in coalqrc"
		if kind != "" {
			st = kind + " seal, provisional"
			if final {
				st = kind + " seal, final"
			}
		}
		return "# Tip jar of " + string(a) + "\n\nSeal: " + st + ". Waiting tips: " + i(BalanceOf(a)) + " ugnot.\n"
	}
	if path != "" {
		return "# Not found\n"
	}
	return "# Sealed tip jar\n\nNetwork block " + i(runtime.ChainHeight()) + " (LIVE). Tip any address that has a FINAL seal in [coalqrc](/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalqrc). " +
		"The tips leave only with a quantum-safe one-time signature checked by `coalqrc.Authorize`.\n\n" +
		"- bank: " + i(bank()) + " ugnot, owed to jars: " + i(owed) + " ugnot, tipped all time: " + i(tipped) + " ugnot, withdrawn all time: " + i(paid) + " ugnot\n" +
		"- [functions and forms]($help)\n\nThe whole integration is one line in `Withdraw`:\n\n" +
		"```go\ncoalqrc.Authorize(cross(cur), addr, leaf, \"withdraw:<to>:<amount>\", sig, other, pathSha, pathKec)\n```\n"
}

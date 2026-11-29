// Package mandateprobe is a throwaway realm used to measure, before Mandate
// ships, how long Onyx takes to approve a realm that imports chain/banker,
// and to check the session-key and block-time facts Mandate depends on.
package mandateprobe

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7/probepolicy/v0"
	"gno.land/p/moul/txlink/v0"
)

const (
	// owner is replaced with the deployer's address by deploy.sh.
	owner       address = "g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7"
	perSpendCap int64   = 1_000_000 // 1 GNOT
	maxLog              = 30
)

var (
	self address // this realm's own address, saved at init
	// On an inert-submission chain (Onyx), init runs when the package is
	// ENABLED, not when it is submitted, so initHeight is the enable block.
	initHeight int64
	initUnix   int64
	lastHeight int64
	lastUnix   int64
	pings      int
	entries    []string // newest last, capped at maxLog
)

func init(cur realm) {
	self = cur.Address()
	initHeight = runtime.ChainHeight()
	initUnix = time.Now().Unix()
	lastHeight, lastUnix = initHeight, initUnix
	record("init", "enabled and initialised")
}

// Ping records the caller, the block, and whether the tx was signed by a
// session key. Anyone may call it.
func Ping(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	caller := cur.Previous().Address()
	keyAddr, _, _, isSession := runtime.GetSessionInfo()
	pings++
	lastHeight = runtime.ChainHeight()
	lastUnix = time.Now().Unix()
	note := "by " + caller.String() + " session=" + strconv.FormatBool(isSession)
	if isSession {
		note += " key=" + keyAddr.String()
	}
	record("ping", note)
}

// Deposit credits the ugnot sent with a direct user call to this realm.
func Deposit(cur realm) {
	runtime.AssertOriginCall()
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("deposit must be a direct user call")
	}
	amount := unsafe.OriginSend().AmountOf("ugnot")
	if amount <= 0 {
		panic("send ugnot with the call")
	}
	record("deposit", strconv.FormatInt(amount, 10)+" ugnot from "+prev.Address().String())
	chain.Emit("ProbeDeposit", "from", prev.Address().String(), "amount", strconv.FormatInt(amount, 10))
}

// Pay sends ugnot from the realm, owner only. A policy refusal is recorded
// and returned instead of panicking, so the denial stays on chain.
func Pay(cur realm, to address, amount int64) string {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if cur.Previous().Address() != owner {
		panic("owner only")
	}
	reason := probepolicy.Check(perSpendCap, to.String(), amount)
	if reason == probepolicy.OK && !to.IsValid() {
		reason = "bad_recipient"
	}
	if reason == probepolicy.OK && amount > banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot") {
		reason = "insufficient_balance"
	}
	if reason != probepolicy.OK {
		record("denied", reason+" ("+strconv.FormatInt(amount, 10)+" ugnot)")
		return reason
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
	record("pay", strconv.FormatInt(amount, 10)+" ugnot to "+to.String())
	chain.Emit("ProbePay", "to", to.String(), "amount", strconv.FormatInt(amount, 10))
	return ""
}

func record(kind, note string) {
	line := "#" + strconv.FormatInt(runtime.ChainHeight(), 10) + " · **" + kind + "** · " + note
	entries = append(entries, line)
	if len(entries) > maxLog {
		entries = entries[len(entries)-maxLog:]
	}
}

// BlockTimeMillis is the average block time between deploy and the latest
// Ping, in milliseconds. Returns 0 until a Ping lands in a later block.
func BlockTimeMillis() int64 {
	blocks := lastHeight - initHeight
	if blocks <= 0 {
		return 0
	}
	return (lastUnix - initUnix) * 1000 / blocks
}

func Render(path string) string {
	var sb strings.Builder
	bal := banker.NewReadonlyBanker().GetCoin(self, "ugnot")
	sb.WriteString("# Mandate approval probe\n\n")
	sb.WriteString("Throwaway realm: measures Onyx approval time for a `chain/banker` realm, block time, and session-key detection before Mandate ships.\n\n")
	sb.WriteString("| | |\n| --- | --- |\n")
	sb.WriteString("| Enabled at block (init ran) | " + strconv.FormatInt(initHeight, 10) + " |\n")
	sb.WriteString("| Latest ping block | " + strconv.FormatInt(lastHeight, 10) + " |\n")
	sb.WriteString("| Pings | " + strconv.Itoa(pings) + " |\n")
	if ms := BlockTimeMillis(); ms > 0 {
		sb.WriteString("| Measured block time | " + strconv.FormatInt(ms, 10) + " ms (enable → latest ping) |\n")
	} else {
		sb.WriteString("| Measured block time | needs one ping in a later block |\n")
	}
	sb.WriteString("| Balance | " + strconv.FormatInt(bal, 10) + " ugnot |\n")
	sb.WriteString("| Per-pay cap | " + strconv.FormatInt(perSpendCap, 10) + " ugnot |\n\n")
	sb.WriteString("[Ping](" + txlink.Call("Ping") + ") · ")
	sb.WriteString("[Deposit 1 GNOT](" + txlink.NewLink("Deposit").SetSend("1000000ugnot").URL() + ")\n\n")
	sb.WriteString("## Log (newest first)\n\n")
	for i := len(entries) - 1; i >= 0; i-- {
		sb.WriteString("- " + entries[i] + "\n")
	}
	return sb.String()
}

package bountyvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

// settle closes a bounty. It records the split and empties the escrow before
// any coin leaves, then pays the worker and the creator. Recipients come from
// the bounty itself, never from the caller.
func (b *bounty) settle(cur realm, toWorker int64, status, action string, actor address) {
	if b.escrow != b.reward {
		panic("this bounty holds nothing")
	}
	if toWorker < 0 || toWorker > b.reward {
		panic("invalid split")
	}
	toCreator := b.reward - toWorker

	b.workerPayout = toWorker
	b.creatorRefund = toCreator
	escrowed -= b.escrow
	b.escrow = 0
	paidOut += toWorker
	refunded += toCreator
	b.closedAt = time.Now().Unix()
	b.move(status, action, actor)

	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if toWorker > 0 {
		bnk.SendCoins(cur.Address(), b.worker, chain.Coins{{Denom: Denom, Amount: toWorker}})
	}
	if toCreator > 0 {
		bnk.SendCoins(cur.Address(), b.creator, chain.Coins{{Denom: Denom, Amount: toCreator}})
	}

	chain.Emit(status,
		"id", idString(b.id),
		"action", action,
		"toWorker", strconv.FormatInt(toWorker, 10),
		"toCreator", strconv.FormatInt(toCreator, 10),
	)
}

// move changes the status and appends one history entry.
func (b *bounty) move(status, action string, actor address) {
	if b.status != "" {
		addCount(b.status, -1)
	}
	addCount(status, 1)
	b.status = status
	b.activity = append(b.activity, &event{
		action: action,
		actor:  actor,
		at:     time.Now().Unix(),
		height: runtime.ChainHeight(),
		status: status,
	})
}

func addCount(status string, delta int) {
	counts.Set(status, countOf(status)+delta)
}

func countOf(status string) int {
	if v := counts.Get(status); v != nil {
		return v.(int)
	}
	return 0
}

func (b *bounty) applicationOf(who address) *application {
	for _, a := range b.applications {
		if a.applicant == who {
			return a
		}
	}
	return nil
}

func (b *bounty) assertStatus(want string) {
	if b.status != want {
		panic("this bounty is " + b.status + ", not " + want)
	}
}

// Actions that must happen before a deadline need now < deadline; the ones
// that follow it need now >= deadline.
func assertBefore(deadline int64, msg string) {
	if time.Now().Unix() >= deadline {
		panic(msg)
	}
}

func assertAfter(deadline int64, msg string) {
	if time.Now().Unix() < deadline {
		panic(msg)
	}
}

// userCaller names the account that signed a direct call. A realm calling on
// somebody's behalf is refused: coins sent with a call are only certain to be
// here when the caller is the signing account.
func userCaller(cur realm) address {
	if !cur.IsCurrent() {
		panic("unauthorized: realm token is not current")
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call this directly from your account")
	}
	return prev.Address()
}

// anyCaller is for the Finalize functions, which anyone and any realm may
// call: their outcome does not depend on who calls.
func anyCaller(cur realm) address {
	refuseCoins(cur)
	return cur.Previous().Address()
}

// refuseCoins fails a direct call that carries coins to a function that takes
// none, so that they go back to the sender instead of staying here unrecorded.
func refuseCoins(cur realm) {
	if !cur.IsCurrent() {
		panic("unauthorized: realm token is not current")
	}
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("this call does not take coins")
	}
}

func mustBounty(id uint64) *bounty {
	v := bounties.Get(key(id))
	if v == nil {
		panic("bounty not found")
	}
	return v.(*bounty)
}

func mustAddress(s, what string) address {
	a := address(strings.TrimSpace(s))
	if !a.IsValid() {
		panic(what + " is not a valid address")
	}
	return a
}

func isCategory(c string) bool {
	for _, x := range categories {
		if x == c {
			return true
		}
	}
	return false
}

// cleanText trims s and checks its length in characters. Line breaks are
// kept; other control characters are refused.
func cleanText(s, what string, max int) string {
	s = strings.TrimSpace(strings.ReplaceAll(s, "\r\n", "\n"))
	if s == "" {
		panic(what + " is required")
	}
	if !utf8.ValidString(s) {
		panic(what + " is not valid text")
	}
	if utf8.RuneCountInString(s) > max {
		panic(what + " is longer than " + strconv.Itoa(max) + " characters")
	}
	for _, r := range s {
		if (r < 0x20 && r != '\n') || r == 0x7f {
			panic(what + " has a control character")
		}
	}
	return s
}

func cleanLine(s, what string, max int) string {
	s = cleanText(s, what, max)
	if strings.Contains(s, "\n") {
		panic(what + " must be one line")
	}
	return s
}

// cleanRef accepts an https or ipfs link, or an identifier such as a hash.
// Any other link scheme is refused.
func cleanRef(s string) string {
	s = cleanLine(s, "submission", MaxSubmissionRef)
	if strings.Contains(s, " ") {
		panic("submission must be a single link or identifier without spaces")
	}
	low := strings.ToLower(s)
	if strings.HasPrefix(low, "https://") || strings.HasPrefix(low, "ipfs://") {
		if len(s) < 10 {
			panic("submission link is incomplete")
		}
		return s
	}
	for _, bad := range []string{"://", "javascript:", "data:", "vbscript:", "file:"} {
		if strings.Contains(low, bad) {
			panic("submission link must start with https:// or ipfs://")
		}
	}
	return s
}

// addAccount indexes a bounty under one account and role, for dashboards.
func addAccount(role string, who address, id uint64) {
	accounts.Set(role+"|"+who.String()+"|"+key(id), id)
}

// key pads ids so that string order is numeric order.
func key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	return strings.Repeat("0", 20-len(s)) + s
}

func idString(id uint64) string {
	return strconv.FormatUint(id, 10)
}

// Package escrow is a Phase 0 spike for Noren (test T-8): an all-or-nothing
// goal with a block-height deadline, held pledges and pull-based refunds.
package escrow

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Goal states.
const (
	Open      = "open"
	Withdrawn = "withdrawn"
)

type goal struct {
	owner    address
	target   int64
	deadline int64 // block height after which no pledges are taken
	raised   int64
	state    string
}

var (
	goals   avl.Tree // owner address -> *goal
	pledges avl.Tree // owner/fan -> int64 ugnot still held
)

func getGoal(owner string) *goal {
	if v := goals.Get(owner); v != nil {
		return v.(*goal)
	}
	return nil
}

func pledgeKey(owner, fan string) string { return owner + "/" + fan }

func heldFor(key string) int64 {
	if v := pledges.Get(key); v != nil {
		return v.(int64)
	}
	return 0
}

// SetGoal opens a goal for the caller, ending after blocks more blocks.
func SetGoal(cur realm, target, blocks int64) {
	owner := cur.Previous().Address().String()
	if target <= 0 || blocks <= 0 {
		panic("target and length must be positive")
	}
	if g := getGoal(owner); g != nil && g.state == Open {
		panic("a goal is already open")
	}
	goals.Set(owner, &goal{owner: cur.Previous().Address(), target: target, deadline: runtime.ChainHeight() + blocks, state: Open})
	chain.Emit("GoalSet", "page", owner, "target", strconv.FormatInt(target, 10))
}

// Pledge holds the attached ugnot against page's open goal.
func Pledge(cur realm, page address) {
	if !cur.Previous().IsUserCall() {
		panic("pledges must come straight from a wallet")
	}
	amount := unsafe.OriginSend().AmountOf("ugnot")
	if amount <= 0 {
		panic("attach ugnot to pledge")
	}
	g := getGoal(page.String())
	if g == nil || g.state != Open {
		panic("no open goal")
	}
	if runtime.ChainHeight() > g.deadline {
		panic("this goal has ended")
	}
	key := pledgeKey(page.String(), cur.Previous().Address().String())
	pledges.Set(key, heldFor(key)+amount)
	g.raised += amount
	chain.Emit("Pledge", "page", page.String(), "fan", cur.Previous().Address().String(), "ugnot", strconv.FormatInt(amount, 10))
}

// Status reports open, succeeded (target met), failed (deadline passed below
// target) or withdrawn.
func Status(page string) string {
	g := getGoal(page)
	if g == nil {
		return "none"
	}
	if g.state == Withdrawn {
		return Withdrawn
	}
	if g.raised >= g.target {
		return "succeeded"
	}
	if runtime.ChainHeight() > g.deadline {
		return "failed"
	}
	return Open
}

// Withdraw pays a succeeded goal to its owner, once.
func Withdraw(cur realm) {
	owner := cur.Previous().Address()
	if Status(owner.String()) != "succeeded" {
		panic("the goal has not succeeded")
	}
	g := getGoal(owner.String())
	g.state = Withdrawn
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), owner, chain.Coins{{"ugnot", g.raised}})
	chain.Emit("GoalWithdrawn", "page", owner.String(), "ugnot", strconv.FormatInt(g.raised, 10))
}

// Refund returns the caller's pledge to page's failed goal, once.
func Refund(cur realm, page address) {
	if Status(page.String()) != "failed" {
		panic("refunds open only when a goal is missed")
	}
	fan := cur.Previous().Address()
	key := pledgeKey(page.String(), fan.String())
	amount := heldFor(key)
	if amount <= 0 {
		panic("nothing to refund")
	}
	pledges.Remove(key) // record the refund before sending
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), fan, chain.Coins{{"ugnot", amount}})
	chain.Emit("Refunded", "page", page.String(), "fan", fan.String(), "ugnot", strconv.FormatInt(amount, 10))
}

// Render shows a goal's status.
func Render(path string) string {
	g := getGoal(path)
	if g == nil {
		return "# Noren escrow (spike)"
	}
	return ufmt.Sprintf("%s: %d / %d ugnot, ends at block %d", Status(path), g.raised, g.target, g.deadline)
}

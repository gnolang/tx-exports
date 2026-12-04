// Native-coin custody. No banker, mutable pointer, or realm token is exported.
package escrow

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"gno.land/p/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/terms/v3"
	"time"
)

type deposit struct {
	sponsor     address
	recipient   address
	amount      int64
	deadline    int64
	coordinator string
	released    bool
	withdrawn   bool
	unlocked    bool
}

var deposits = make(map[string]*deposit)
var cancellations = make(map[string]bool)

func direct(cur realm) address {
	terms.Require(cur.IsCurrent(), "invalid realm frame")
	terms.Require(cur.Previous().IsUserCall(), "direct user call required")
	return cur.Previous().Address()
}

// The EOA guard and exact single-denomination envelope check are inseparable.
func Deposit(cur realm, digest string, recipient address, amount, deadline int64, coordinator string) {
	sponsor := direct(cur)
	terms.Require(len(digest) == 64 && terms.Address(string(recipient)), "invalid deposit terms")
	terms.Require(deposits[string(sponsor)+digest] == nil, "deposit already exists")
	terms.Require(!cancellations[string(sponsor)+digest], "agreement was cancelled")
	terms.Require(amount > 0 && amount <= terms.MaxAmount, "invalid amount")
	terms.Require(deadline > time.Now().UnixMilli() && deadline <= time.Now().UnixMilli()+terms.MaxLifetime, "invalid expiry")
	terms.Require(coordinator == "gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/coordinator/v3", "unsupported coordinator")
	sent := unsafe.OriginSend()
	terms.Require(len(sent) == 1 && sent[0].Denom == "ugnot" && sent[0].Amount == amount, "send the exact ugnot deposit")
	deposits[string(sponsor)+digest] = &deposit{sponsor: sponsor, recipient: recipient, amount: amount, deadline: deadline, coordinator: coordinator}
}
func CanRelease(digest string, sponsor, recipient address, amount, deadline int64, coordinator string) bool {
	d := deposits[string(sponsor)+digest]
	return d != nil && !d.released && !d.withdrawn && !d.unlocked && d.sponsor == sponsor && d.recipient == recipient && d.amount == amount && d.deadline == deadline && d.coordinator == coordinator && time.Now().UnixMilli() < d.deadline
}
func IsFunded(digest string, sponsor address) bool {
	d := deposits[string(sponsor)+digest]
	return d != nil && !d.withdrawn && !d.released
}
func IsWithdrawn(digest string, sponsor address) bool {
	d := deposits[string(sponsor)+digest]
	return d != nil && d.withdrawn
}
func Release(cur realm, digest string, sponsor, recipient address, amount, deadline int64) {
	terms.Require(cur.IsCurrent(), "invalid realm frame")
	terms.Require(CanRelease(digest, sponsor, recipient, amount, deadline, cur.Previous().PkgPath()), "deposit not authorized")
	d := deposits[string(sponsor)+digest]
	d.released = true
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), recipient, chain.Coins{{Denom: "ugnot", Amount: amount}})
}
func Unlock(cur realm, digest string, sponsor address) {
	terms.Require(cur.IsCurrent(), "invalid realm frame")
	terms.Require(cur.Previous().PkgPath() == "gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/coordinator/v3", "only bound coordinator")
	cancellations[string(sponsor)+digest] = true
	d := deposits[string(sponsor)+digest]
	if d == nil {
		return
	}
	terms.Require(cur.Previous().PkgPath() == d.coordinator, "only bound coordinator")
	terms.Require(!d.released, "already executed")
	d.unlocked = true
}

// Expiry refunds remain callable directly, even if the coordinator is unavailable.
func Withdraw(cur realm, digest string) {
	caller := direct(cur)
	d := deposits[string(caller)+digest]
	terms.Require(d != nil && d.sponsor == caller, "only the deposit sponsor")
	terms.Require(!d.released && !d.withdrawn, "deposit already consumed")
	terms.Require(d.unlocked || time.Now().UnixMilli() >= d.deadline, "commitment is still live")
	d.withdrawn = true
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: d.amount}})
}
func Render(path string) string {
	return "# Bagley · Native funding\n\nExact, agreement-bound GNOT deposits. A deposit releases only to its authorized recipient, or returns to its sponsor after cancellation or expiry.\n\n[Protocol](../coordinator/v1)"
}

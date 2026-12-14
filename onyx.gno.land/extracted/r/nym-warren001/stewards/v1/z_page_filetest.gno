// PKGPATH: gno.land/r/nym-warren001/zplayer

// The council as deployed, before anything happens: what a stranger and a
// realm meet when they try to govern, and the page gnoweb shows.
//
// Under gno test the first steward and the world's admin are the empty
// address, which a filetest cannot act as, so no filetest can seat a
// council or hand it the world; stewards_test.gno plays all of that.
package zplayer

import (
	"testing"

	stewards "gno.land/r/nym-warren001/stewards/v1"
)

const mallory = address("g1d4skcmr0wfu47h6lta047h6lta047h6lz9cwc9") // kittest.Addr("mallory")

func try(f func()) string {
	switch v := revive(f).(type) {
	case nil:
		return "ok"
	case string:
		return v
	}
	return "panic"
}

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	println("propose:", try(func() { stewards.Propose(cross(cur), "list", "threshold", "Looks fine to me.") }))
	println("approve:", try(func() { stewards.Approve(cross(cur), 1) }))
	println("cancel:", try(func() { stewards.Cancel(cross(cur), 1) }))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/nym-warren001/zbot"))
	println("from a realm:", try(func() { stewards.Propose(cross(cur), "list", "threshold", "A bot.") }))
	println()
	println(stewards.Render(""))
}

// Output:
// propose: stewards: only a steward can do this
// approve: stewards: only a steward can do this
// cancel: stewards: only a steward can do this
// from a realm: stewards: call directly from a wallet
//
// # Warren stewards
//
// The council that governs [the Warren](/r/nym-warren001/world/v1): it lists rooms after reading their code, unlists rooms that turn out hostile, and names the spawn and the world's successor. Every act needs the approval of enough of its stewards, and carries its reason. [Changelog](/r/nym-warren001/world/v1:changelog) · [Code](/r/nym-warren001/stewards/v1$source)
//
// **Not in office.** The world's admin governs until it offers governance to this council and the council accepts.
//
// ## Stewards
//
// 1 steward; an act needs 1 approval:
//
// - ``
//
// ## Open proposals
//
// None.
//
// ## Recent acts
//
// The last 32 at most, the latest done first:
//
// None yet.
//
// ## How listing works
//
// A room that brings code (a handler or a describe func) registers **unlisted**: nobody can dig a way into it, and its code runs for no one, until this council lists it. Its code would run in its visitors' transactions, under its own authority, so before approving `list` a steward reads it (the code link above) and checks that:
//
// 1. **It is public and stays as read.** It is a deployed realm whose code is on chain for anyone to read, and not a private package, which its deployer could replace after the review.
// 2. **It does not make visitors pay.** Its describe func and handler store nothing in their own realm on a visitor's command. The visitor's storage deposit pays for every byte a room stores in the visitor's transaction, and the chain refunds a deposit to whoever frees the bytes, so a room's owner could free them and keep the money. Rooms built only from Warren's templates store nothing.
// 3. **It is not hostile.** It does not pose as the world or another room, flood players with text, or show what would harm them, and its title, blurb and scene are what they claim. (Its code cannot call the world while it runs: the world refuses.)
// 4. **Nothing its owner can change later.** No exported function changes what its handler or describe func does (a switch that starts storing, or other text), and nothing it would show through `world.UpdateRoom`, which its owner may call at any time, is something you would refuse.
//
// Rooms waiting for review appear in the world's [changelog](/r/nym-warren001/world/v1:changelog), marked "to be listed once whoever governs listing has read its code". A listed room that turns out otherwise is unlisted the same way; players in it are sent to the spawn.
//
// ## How the council decides
//
// A steward calls `Propose(kind, target, reason)`; that counts as their approval. The act is done in the transaction of the approval that reaches the threshold, and if the world refuses it, its refusal is the answer and nothing changes. A proposal stays open for 168000 blocks, and only its proposer can cancel it. Each steward may have 4 proposals open at once. A steward who is removed takes their approvals and their open proposals along, and the threshold can never exceed the number of stewards.
//
// The kinds, with their targets:
//
// - `list`, `unlist` (a room, by path or slug): lists or unlists it.
// - `spawn` (a listed room): makes it where newcomers arrive.
// - `successor` (a world path, or none to withdraw the offer): offers the world's succession, which the new world accepts.
// - `policy` (a realm path, or none to withdraw the offer): offers governance to another realm, which it accepts.
// - `accept` (no target): takes the governance the world offered this council.
// - `addmember`, `removemember` (an address): changes the council, at most 9 stewards.
// - `threshold` (1 to the number of stewards): changes how many must approve.
//
// Sign with your main key (a session key cannot govern) and cap the deposit:
//
// ```
// gnokey maketx call -pkgpath gno.land/r/nym-warren001/stewards/v1 -func Approve \
//   -args 1 -gas-fee 50000ugnot -gas-wanted 50000000 \
//   -max-deposit 500000ugnot -broadcast -chainid dev \
//   -remote <rpc> <your-key>
// ```

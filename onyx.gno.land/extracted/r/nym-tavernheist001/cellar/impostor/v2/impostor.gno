// Package impostor is Cask 3 of Tavern Heist. It is vulnerable on purpose:
// Deposit accepts any Coin whose Denom() says "doubloon", without asserting the
// canonical *Doubloon type (Quick Check 5).
package impostor

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v2"
)

const (
	pkgPath = "gno.land/r/nym-tavernheist001/cellar/impostor/v2"
	slug    = "impostor"
	// Target is the vault credit that wins the cask.
	Target int64 = 1_000_000
	// MintCap is how many doubloons the mint will strike per instance.
	MintCap int64 = 30
	denom         = "doubloon"
)

// Coin is anything the vault will take.
type Coin interface {
	Denom() string
	Amount() int64
}

// Doubloon is the tavern's real coin. Only this realm can strike one.
type Doubloon struct {
	id     string
	amount int64
}

func (d *Doubloon) Denom() string { return denom }
func (d *Doubloon) Amount() int64 { return d.amount }

type vault struct {
	struck  int64     // doubloons minted so far
	credit  int64     // value deposited
	spent   *avl.Tree // doubloon id -> true
	nextSer int
}

var vaults avl.Tree // player -> *vault

// Instance opens a fresh, empty vault.
func Instance(cur realm) {
	p := cur.Previous()
	if !p.IsUserCall() {
		panic("ask for a vault in person: call Instance straight from your wallet")
	}
	vaults.Set(p.Address().String(), &vault{spent: avl.NewTree()})
}

// Mint strikes a real 10-doubloon coin, up to MintCap per instance.
func Mint(cur realm) *Doubloon {
	v := vaultOf(cur)
	if v.struck+10 > MintCap {
		panic("the mint is closed for you: " + strconv.FormatInt(MintCap, 10) + " doubloons is plenty")
	}
	v.struck += 10
	v.nextSer++
	return &Doubloon{id: "dbl-" + strconv.Itoa(v.nextSer), amount: 10}
}

// Deposit credits a coin to your vault.
func Deposit(cur realm, c Coin) {
	v := vaultOf(cur)
	if c == nil || c.Denom() != denom {
		panic("the vault only takes doubloons")
	}
	// Real doubloons can't be deposited twice.
	if d, ok := c.(*Doubloon); ok {
		if v.spent.Has(d.id) {
			panic("that doubloon has already been counted")
		}
		v.spent.Set(d.id, true)
	}
	v.credit += c.Amount()
}

// Check reports the heist once the vault credit reaches Target.
func Check(cur realm) string {
	p := cur.Previous()
	player := heistkit.MustPlayer(p.PkgPath(), p.Address())
	if mustVault(player).credit < Target {
		return "The vault keeper counts your coins twice and shrugs."
	}
	hub.ReportSolved(cross(cur), player.String())
	return "A million doubloons on the books, and not one of them real."
}

// Credit returns a player's vault credit.
func Credit(player address) int64 { return mustVault(player).credit }

// Struck returns how many doubloons the mint has struck for player.
func Struck(player address) int64 { return mustVault(player).struck }

func vaultOf(cur realm) *vault {
	p := cur.Previous()
	return mustVault(heistkit.MustPlayer(p.PkgPath(), p.Address()))
}

func mustVault(player address) *vault {
	v := vaults.Get(player.String())
	if v == nil {
		panic("no vault for " + player.String() + ": call Instance first")
	}
	return v.(*vault)
}

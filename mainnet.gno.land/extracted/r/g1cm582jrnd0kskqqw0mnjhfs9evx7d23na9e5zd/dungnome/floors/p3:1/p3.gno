// Package p3 is the Dungnome floor pack for P3, The Lich's Vault: the guided
// project that closes Act III.
//
// The player builds a treasury that has to survive an attacker realm (the
// lich): it credits the real caller, refuses bad amounts and overdrafts, and
// has an owner-only pause switch. It combines F5 to F7.
package p3

import (
	"chain"
	"strconv"

	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/p3/lich"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"
)

// Treasury is what a solution implements. Its owner is this pack realm.
type Treasury interface {
	Deposit(cur realm, amount int) error
	Withdraw(cur realm, amount int) error
	SetPaused(cur realm, paused bool) error
	BalanceOf(who address) int
}

type trial struct{}

func (trial) Info() floorkit.Info { return info }

const lichPath = "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/p3/lich"

// Run plays the owner (this pack) against the lich realm. Balances are
// compared with the balances before the trial.
func (trial) Run(cur realm, hero string, solution any) string {
	v, ok := solution.(Treasury)
	if !ok {
		return "solution does not implement Treasury"
	}
	me := cur.Address()
	foe := chain.PackageAddress(lichPath)
	s := floorkit.NewSeed(hero, "p3")
	mine, theirs := 20+s.Intn(50), 20+s.Intn(50)
	myStart, foeStart := v.BalanceOf(me), v.BalanceOf(foe)

	// Step 1: deposits are credited to the caller.
	if err := v.Deposit(cross(cur), mine); err != nil {
		return "step 1: Deposit(" + strconv.Itoa(mine) + ") failed: " + err.Error()
	}
	if err := lich.Deposit(cross(cur), v, theirs); err != nil {
		return "step 1: a second realm could not deposit: " + err.Error()
	}
	if v.BalanceOf(me) != myStart+mine || v.BalanceOf(foe) != foeStart+theirs {
		return "step 1: deposits were not credited to their callers; use cur.Previous().Address()"
	}

	// Step 2: bad amounts and overdrafts.
	if err := lich.Withdraw(cross(cur), v, -100); err == nil || v.BalanceOf(foe) != foeStart+theirs {
		return "step 2: Withdraw(-100) must fail and change nothing; a negative withdraw is a deposit in disguise"
	}
	if err := lich.Deposit(cross(cur), v, 0); err == nil {
		return "step 2: Deposit(0) must return an error"
	}
	if err := lich.Withdraw(cross(cur), v, foeStart+theirs+1); err == nil {
		return "step 2: withdrawing more than the balance must return an error"
	}
	if v.BalanceOf(me) != myStart+mine || v.BalanceOf(foe) != foeStart+theirs {
		return "step 2: a refused call changed a balance"
	}

	// Step 3: only the owner may pause.
	if err := lich.SetPaused(cross(cur), v, true); err == nil {
		return "step 3: a realm that is not the owner paused the vault; compare cur.Previous().Address() with the owner"
	}
	if err := v.SetPaused(cross(cur), true); err != nil {
		return "step 3: the owner (" + me.String() + ") could not pause: " + err.Error()
	}

	// Step 4: a paused vault refuses every move.
	if err := lich.Withdraw(cross(cur), v, 1); err == nil {
		return "step 4: Withdraw worked while the vault was paused"
	}
	if err := v.Deposit(cross(cur), 1); err == nil {
		return "step 4: Deposit worked while the vault was paused"
	}
	if err := v.SetPaused(cross(cur), false); err != nil {
		return "step 4: the owner could not unpause: " + err.Error()
	}
	if err := v.Withdraw(cross(cur), mine); err != nil {
		return "step 4: after unpausing, the owner could not withdraw: " + err.Error()
	}
	if err := lich.Withdraw(cross(cur), v, theirs); err != nil {
		return "step 4: after unpausing, a depositor could not withdraw: " + err.Error()
	}
	if v.BalanceOf(me) != myStart || v.BalanceOf(foe) != foeStart {
		return "step 4: balances are wrong after the final withdrawals"
	}
	return ""
}

func init(cur realm) {
	dungnome.RegisterFloor(cross(cur), trial{})
}

var info = floorkit.Info{
	ID: "p3", Act: 3, Order: 9, XP: 300, Format: floorkit.FormatProject,
	Title:     "The Lich's Vault",
	Concept:   "Guided project: a treasury that survives an attacker realm",
	Interface: "Treasury",
	Lore:      "The lich of the Deep hoards other people's gold. Build a vault it cannot rob, and the tower will remember your name.",
	Lesson: "The boss of the tower. You build a small treasury: realms deposit and withdraw, and the owner can pause it in an emergency. " +
		"The trial attacks it with a second realm, the lich, using the classic tricks: acting in someone else's name, negative amounts, " +
		"overdrafts and pausing without permission. It uses everything from Act III: caller identity (F5) and access control (F7).",
	Iface: "type Treasury interface {\n\tDeposit(cur realm, amount int) error\n\tWithdraw(cur realm, amount int) error\n\tSetPaused(cur realm, paused bool) error\n\tBalanceOf(who address) int\n}",
	Starter: `package vault

import (
	"chain"
	"errors"

	"gno.land/p/nt/avl/v0"
	"{{CORE}}"
)

type treasury struct {
	owner  address
	paused bool
	bal    *avl.Tree // address -> int
}

func (t *treasury) get(who string) int {
	x := t.bal.Get(who)
	if x == nil {
		return 0
	}
	return x.(int)
}

func (t *treasury) BalanceOf(who address) int { return t.get(who.String()) }

func (t *treasury) Deposit(cur realm, amount int) error {
	// TODO step 4: refuse when paused
	// TODO step 2: refuse amount <= 0
	// TODO step 1: credit the caller
	return nil
}

func (t *treasury) Withdraw(cur realm, amount int) error {
	// TODO step 4: refuse when paused
	// TODO step 2: refuse amount <= 0 and overdrafts
	// TODO step 1: debit the caller
	return nil
}

func (t *treasury) SetPaused(cur realm, paused bool) error {
	// TODO step 3: only the owner
	t.paused = paused
	return nil
}

var errPaused = errors.New("the vault is paused")

func Submit(cur realm) string {
	// The vault is owned by the floor pack that tests it.
	owner := chain.PackageAddress("gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/p3")
	v := &treasury{owner: owner, bal: avl.NewTree()}
	return dungnome.Submit(cross(cur), "p3", v)
}`,
	Hint: "Check in this order in every method: paused, then amount, then the caller's balance. Return early with an error.",
	Steps: []floorkit.Step{
		{
			Title:  "Credit the caller",
			Lesson: "`Deposit` and `Withdraw` work on the balance of `cur.Previous().Address()`: whoever called, wallet or realm. Never take the account from an argument.",
			Hint:   "`who := cur.Previous().Address().String()`",
		},
		{
			Title: "Guard the amounts",
			Lesson: "Refuse `amount <= 0` in both methods: withdrawing `-100` would *add* 100 to the balance. " +
				"Refuse withdrawing more than the caller has. A refused call returns an error and changes nothing.",
		},
		{
			Title:  "Owner-only pause",
			Lesson: "`SetPaused` changes who can use the vault, so only the owner may call it. Compare the caller with `t.owner` and return an error for anyone else.",
			Hint:   "`if cur.Previous().Address() != t.owner { return errors.New(\"only the owner\") }`",
		},
		{
			Title:  "Respect the pause",
			Lesson: "While the vault is paused, `Deposit` and `Withdraw` return `errPaused` for everyone. After the owner unpauses, everything works again.",
		},
	},
	Badge: []string{
		"..vvvvvv..",
		".vwwvvwwv.",
		".vkwvvkwv.",
		".vvvvvvvv.",
		"..vwvwvv..",
		"gggggggggg",
		"gnnnggnnng",
		"gggggggggg",
	},
}

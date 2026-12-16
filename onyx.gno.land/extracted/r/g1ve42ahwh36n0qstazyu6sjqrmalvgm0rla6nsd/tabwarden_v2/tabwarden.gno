// Package tabwarden is a delegated-spending vault.
//
// An owner opens a vault, funds it with ugnot and grants delegates a "tab":
// a spend cap per period, an expiry and an allow-list of payees. A delegate
// spends from the vault with Spend; the realm decides with the pure
// tabpolicy engine and records every attempt, allowed or denied, with a
// reason. The owner can freeze the vault in one call.
//
// Design note: a denied spend is returned as a result, not raised as a
// panic. A panic reverts the whole transaction, which would erase the very
// log entry that makes a denial visible. Only malformed calls (bad ids,
// non-delegates, non-positive amounts) panic.
package tabwarden_v2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"

	tp "gno.land/p/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabpolicy"
)

const (
	denom       = "ugnot"
	maxLog      = 50 // entries kept per vault; older ones roll off
	maxPayees   = 20 // per tab
	maxTabs     = 20 // per vault
	maxNameLen  = 40
	maxVaultsTo = 1000
)

type entry struct {
	seq      int
	at       int64
	height   int64
	delegate address
	to       address
	amount   int64
	reason   tp.Reason
}

type tab struct {
	delegate address
	policy   tp.Policy
	anchor   int64
	window   tp.Window
	payees   avl.Tree // payee address string -> true
	spent    int64    // lifetime total, for display
	denied   int
}

type vault struct {
	id       int
	name     string
	owner    address
	balance  int64 // ugnot accounted to this vault
	frozen   bool
	tabs     avl.Tree // delegate address string -> *tab
	log      []entry
	seq      int
	allowed  int
	denied   int
	opened   int64
	deposits int64
}

var (
	vaults avl.Tree // padded id -> *vault
	nextID int
)

// ---------------------------------------------------------------- helpers

// key zero-pads ids so the avl tree iterates vaults in numeric order.
// (ufmt does not support width flags such as %010d.)
func key(id int) string { return pad(int64(id), 10) }

func pad(n int64, width int) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < width {
		s = "0" + s
	}
	return s
}

func mustVault(id int) *vault {
	v := vaults.Get(key(id))
	if v == nil {
		panic("tabwarden: no vault " + strconv.Itoa(id))
	}
	return v.(*vault)
}

func mustOwner(v *vault, caller address) {
	if caller != v.owner {
		panic("tabwarden: only the vault owner can do this")
	}
}

func mustTab(v *vault, delegate address) *tab {
	t := v.tabs.Get(delegate.String())
	if t == nil {
		panic("tabwarden: no tab for " + delegate.String())
	}
	return t.(*tab)
}

func now() int64 { return time.Now().Unix() }

func validName(s string) bool {
	if len(s) == 0 || len(s) > maxNameLen {
		return false
	}
	for _, r := range s {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == ' ' || r == '-' || r == '_'
		if !ok {
			return false
		}
	}
	return true
}

func (v *vault) record(e entry) {
	v.seq++
	e.seq = v.seq
	if len(v.log) >= maxLog {
		v.log = append(v.log[:0:0], v.log[1:]...)
	}
	v.log = append(v.log, e)
}

// ---------------------------------------------------------------- owner API

// OpenVault creates an empty vault owned by the caller and returns its id.
func OpenVault(cur realm, name string) int {
	if !validName(name) {
		panic("tabwarden: name must be 1-40 letters, digits, spaces, - or _")
	}
	if nextID >= maxVaultsTo {
		panic("tabwarden: vault limit reached on this deployment")
	}
	nextID++
	v := &vault{id: nextID, name: name, owner: cur.Previous().Address(), opened: now()}
	vaults.Set(key(v.id), v)
	chain.Emit("VaultOpened", "vault", strconv.Itoa(v.id), "owner", v.owner.String())
	return v.id
}

// Deposit credits the ugnot sent with this call to a vault. Only a direct
// user call (gnokey maketx call / wallet) is accepted, because only then
// does OriginSend describe coins that really arrived at this realm.
func Deposit(cur realm, vaultID int) {
	if !cur.Previous().IsUserCall() {
		panic("tabwarden: deposit must be a direct user call")
	}
	v := mustVault(vaultID)
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic("tabwarden: send a positive amount of ugnot only")
	}
	v.balance += sent[0].Amount
	v.deposits += sent[0].Amount
	chain.Emit("Deposit", "vault", strconv.Itoa(v.id), "from", cur.Previous().Address().String(), "amount", strconv.FormatInt(sent[0].Amount, 10))
}

// Withdraw sends ugnot from the vault back to its owner. Works while frozen:
// freezing stops delegates, not the owner.
func Withdraw(cur realm, vaultID int, amount int64) {
	v := mustVault(vaultID)
	mustOwner(v, cur.Previous().Address())
	if amount <= 0 || amount > v.balance {
		panic("tabwarden: amount must be positive and within the vault balance")
	}
	v.balance -= amount
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), v.owner, chain.Coins{{Denom: denom, Amount: amount}})
	chain.Emit("Withdraw", "vault", strconv.Itoa(v.id), "amount", strconv.FormatInt(amount, 10))
}

// SetTab grants or updates a delegate's tab. Changing the period restarts
// the window; keeping it keeps what was already spent this period, so an
// owner cannot accidentally reset a delegate's usage by editing the cap.
func SetTab(cur realm, vaultID int, delegate address, periodCap int64, periodSeconds int64, expiresAt int64) {
	v := mustVault(vaultID)
	mustOwner(v, cur.Previous().Address())
	if !delegate.IsValid() || delegate == v.owner || delegate == cur.Address() {
		panic("tabwarden: invalid delegate")
	}
	n := now()
	p := tp.Policy{PeriodCap: periodCap, PeriodSeconds: periodSeconds, ExpiresAt: expiresAt}
	if err := p.Validate(n); err != nil {
		panic(err.Error())
	}
	existing := v.tabs.Get(delegate.String())
	if existing == nil {
		if v.tabs.Size() >= maxTabs {
			panic("tabwarden: too many tabs on this vault")
		}
		t := &tab{delegate: delegate, policy: p, anchor: n, window: tp.Window{Start: n}}
		v.tabs.Set(delegate.String(), t)
	} else {
		t := existing.(*tab)
		if t.policy.PeriodSeconds != periodSeconds {
			t.anchor = n
			t.window = tp.Window{Start: n}
		}
		t.policy = p
	}
	chain.Emit("TabSet", "vault", strconv.Itoa(v.id), "delegate", delegate.String(),
		"cap", strconv.FormatInt(periodCap, 10), "period", strconv.FormatInt(periodSeconds, 10),
		"expires", strconv.FormatInt(expiresAt, 10))
}

// AllowPayee adds a payee to a delegate's allow-list. A tab with an empty
// allow-list can pay no one: the safe default.
func AllowPayee(cur realm, vaultID int, delegate address, payee address) {
	v := mustVault(vaultID)
	mustOwner(v, cur.Previous().Address())
	t := mustTab(v, delegate)
	if !payee.IsValid() || payee == cur.Address() {
		panic("tabwarden: invalid payee")
	}
	if !t.payees.Has(payee.String()) && t.payees.Size() >= maxPayees {
		panic("tabwarden: allow-list is full")
	}
	t.payees.Set(payee.String(), true)
	chain.Emit("PayeeAllowed", "vault", strconv.Itoa(v.id), "delegate", delegate.String(), "payee", payee.String())
}

// RemovePayee takes a payee off a delegate's allow-list.
func RemovePayee(cur realm, vaultID int, delegate address, payee address) {
	v := mustVault(vaultID)
	mustOwner(v, cur.Previous().Address())
	t := mustTab(v, delegate)
	if _, ok := t.payees.Remove(payee.String()); !ok {
		panic("tabwarden: payee not on the allow-list")
	}
	chain.Emit("PayeeRemoved", "vault", strconv.Itoa(v.id), "delegate", delegate.String(), "payee", payee.String())
}

// RevokeTab removes a delegate's tab entirely.
func RevokeTab(cur realm, vaultID int, delegate address) {
	v := mustVault(vaultID)
	mustOwner(v, cur.Previous().Address())
	mustTab(v, delegate)
	v.tabs.Remove(delegate.String())
	chain.Emit("TabRevoked", "vault", strconv.Itoa(v.id), "delegate", delegate.String())
}

// Freeze stops all delegate spending on a vault until Unfreeze.
func Freeze(cur realm, vaultID int) {
	v := mustVault(vaultID)
	mustOwner(v, cur.Previous().Address())
	v.frozen = true
	chain.Emit("Frozen", "vault", strconv.Itoa(v.id))
}

// Unfreeze lets delegates spend again.
func Unfreeze(cur realm, vaultID int) {
	v := mustVault(vaultID)
	mustOwner(v, cur.Previous().Address())
	v.frozen = false
	chain.Emit("Unfrozen", "vault", strconv.Itoa(v.id))
}

// ---------------------------------------------------------------- delegate API

// Spend asks to pay `amount` ugnot from the vault to `to`. The caller must
// hold a tab on the vault. The result is "ok" when paid, or the reason the
// spend was denied; either way the attempt is logged and an event emitted.
func Spend(cur realm, vaultID int, to address, amount int64) string {
	caller := cur.Previous().Address()
	v := mustVault(vaultID)
	t := mustTab(v, caller)
	if amount <= 0 {
		panic("tabwarden: amount must be positive")
	}
	if !to.IsValid() || to == cur.Address() {
		panic("tabwarden: invalid payee")
	}
	n := now()
	t.window = tp.Roll(t.policy, t.window, t.anchor, n)
	reason := tp.Check(t.policy, t.window, tp.Request{
		Now:          n,
		Amount:       amount,
		PayeeAllowed: t.payees.Has(to.String()),
		Frozen:       v.frozen,
		Available:    v.balance,
	})
	if reason == tp.OK {
		t.window = tp.Apply(t.policy, t.window, amount)
		t.spent += amount
		v.balance -= amount
		v.allowed++
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), to, chain.Coins{{Denom: denom, Amount: amount}})
	} else {
		t.denied++
		v.denied++
	}
	v.record(entry{at: n, height: runtimeHeight(), delegate: caller, to: to, amount: amount, reason: reason})
	chain.Emit("Spend", "vault", strconv.Itoa(v.id), "delegate", caller.String(), "to", to.String(),
		"amount", strconv.FormatInt(amount, 10), "result", string(reason))
	return string(reason)
}

// ---------------------------------------------------------------- read API

// VaultInfo returns a vault's public state.
func VaultInfo(vaultID int) (owner address, name string, balance int64, frozen bool, allowed int, denied int) {
	v := mustVault(vaultID)
	return v.owner, v.name, v.balance, v.frozen, v.allowed, v.denied
}

// TabInfo returns a tab's usage as of now (window rolled for reading only).
func TabInfo(vaultID int, delegate address) (periodCap, spentThisPeriod, remaining, periodEnds, expiresAt int64, payees int) {
	v := mustVault(vaultID)
	t := mustTab(v, delegate)
	w := tp.Roll(t.policy, t.window, t.anchor, now())
	return t.policy.PeriodCap, w.Spent, tp.Remaining(t.policy, w), w.Start + t.policy.PeriodSeconds, t.policy.ExpiresAt, t.payees.Size()
}

// TotalAccounted is the sum of all vault balances. It must equal the realm's
// ugnot bank balance when nobody has sent coins to the realm directly.
func TotalAccounted() int64 {
	var sum int64
	vaults.Iterate("", "", func(_ string, val any) bool {
		sum += val.(*vault).balance
		return false
	})
	return sum
}

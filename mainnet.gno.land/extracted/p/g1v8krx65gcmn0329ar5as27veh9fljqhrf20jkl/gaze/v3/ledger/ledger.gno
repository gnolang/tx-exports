// Package ledger implements the ERC-6909 style multi token share ledger used by
// every Gaze market.
//
// The Solidity sources keep balances in nested mappings keyed by (owner, id).
// Gno realms must not keep unbounded maps, so the same data lives in AVL trees
// keyed by a composite string, which gives O(log n) reads and writes and a
// state size that the chain can reason about.
//
// Token ids in the port are strings: the hex encoding of a keccak256 hash that
// DeriveId computes over the package path of the realm that mints the id and
// the fields that identify it. Every realm that mints into the ledger derives
// its ids under its own path, so two realms never derive the same id.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// The economic design is theirs; the Gno adaptation is described in
// docs/PORTING.md. See README.md for the credit.
package ledger

import (
	"crypto/keccak256"
	"encoding/hex"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"strconv"
	"strings"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
)

// DeriveId returns the hex encoding of the keccak256 hash of the domain and the
// fields. Each one is written as its length in bytes in decimal, a colon, and
// its bytes, so a list of fields has exactly one encoding: two different
// domains, or two different field lists under one domain, give two different
// inputs, and their ids can only meet through a keccak256 collision.
func DeriveId(domain string, fields ...string) string {
	var b strings.Builder
	writeField(&b, domain)
	for _, field := range fields {
		writeField(&b, field)
	}
	h := keccak256.Sum256([]byte(b.String()))
	return hex.EncodeToString(h[:])
}

func writeField(b *strings.Builder, field string) {
	b.WriteString(strconv.Itoa(len(field)))
	b.WriteString(":")
	b.WriteString(field)
}

// Ledger is a persisted multi token ledger. The zero value is not usable; call
// NewLedger once when the owning realm initializes.
type Ledger struct {
	balances   *avl.Tree // key: id "/" owner
	supplies   *avl.Tree // key: id
	operators  *avl.Tree // key: owner "/" operator
	allowances *avl.Tree // key: owner "/" operator "/" id
}

// NewLedger creates an empty ledger.
func NewLedger() *Ledger {
	return &Ledger{
		balances:   avl.NewTree(),
		supplies:   avl.NewTree(),
		operators:  avl.NewTree(),
		allowances: avl.NewTree(),
	}
}

// userKey renders an address for a composite key.
func userKey(a address) string {
	return a.String()
}

func balanceKey(id string, owner address) string {
	return id + "/" + userKey(owner)
}

func allowanceKey(owner, spender address, id string) string {
	return userKey(owner) + "/" + userKey(spender) + "/" + id
}

// BalanceOf returns the balance of owner for id, never nil.
func (l *Ledger) BalanceOf(owner address, id string) *uint256.Uint {
	v := l.balances.Get(balanceKey(id, owner))
	if v == nil {
		return uint256.Zero()
	}
	return v.(*uint256.Uint).Clone()
}

// RawBalanceOf returns the stored balance pointer for internal read only use.
func (l *Ledger) rawBalance(owner address, id string) *uint256.Uint {
	v := l.balances.Get(balanceKey(id, owner))
	if v == nil {
		return uint256.Zero()
	}
	return v.(*uint256.Uint)
}

func (l *Ledger) setBalance(owner address, id string, amount *uint256.Uint) {
	if amount.IsZero() {
		l.balances.Remove(balanceKey(id, owner))
		return
	}
	l.balances.Set(balanceKey(id, owner), amount)
}

// TotalSupply returns the outstanding supply of id, never nil.
func (l *Ledger) TotalSupply(id string) *uint256.Uint {
	v := l.supplies.Get(id)
	if v == nil {
		return uint256.Zero()
	}
	return v.(*uint256.Uint).Clone()
}

func (l *Ledger) setSupply(id string, amount *uint256.Uint) {
	if amount.IsZero() {
		l.supplies.Remove(id)
		return
	}
	l.supplies.Set(id, amount)
}

// IsOperator reports whether operator may move owner tokens.
func (l *Ledger) IsOperator(owner, operator address) bool {
	v := l.operators.Get(userKey(owner) + "/" + userKey(operator))
	if v == nil {
		return false
	}
	return v.(bool)
}

// Allowance returns the approved amount of spender for owner and id.
func (l *Ledger) Allowance(owner, spender address, id string) *uint256.Uint {
	v := l.allowances.Get(allowanceKey(owner, spender, id))
	if v == nil {
		return uint256.Zero()
	}
	return v.(*uint256.Uint).Clone()
}

// Mint credits amount of id to to and grows the supply.
func (l *Ledger) Mint(to address, id string, amount *uint256.Uint) {
	if amount.IsZero() {
		return
	}
	l.setBalance(to, id, math.Add(l.rawBalance(to, id), amount))
	l.setSupply(id, math.Add(l.TotalSupply(id), amount))
}

// Burn removes amount of id from from and shrinks the supply.
func (l *Ledger) Burn(from address, id string, amount *uint256.Uint) {
	if amount.IsZero() {
		return
	}
	bal := l.rawBalance(from, id)
	if bal.Lt(amount) {
		errors.Fail(errors.State, "burn exceeds balance")
	}
	l.setBalance(from, id, math.Sub(bal, amount))
	l.setSupply(id, math.Sub(l.TotalSupply(id), amount))
}

// Transfer moves amount of id from caller to receiver. The caller is the
// authenticated address supplied by the owning realm.
func (l *Ledger) Transfer(caller, receiver address, id string, amount *uint256.Uint) {
	if receiver == caller {
		return
	}
	l.move(caller, receiver, id, amount)
}

// TransferFrom moves amount of id from sender to receiver on behalf of caller.
// The caller must be sender, an operator of sender, or hold an allowance.
func (l *Ledger) TransferFrom(caller, sender, receiver address, id string, amount *uint256.Uint) {
	if caller != sender {
		if !l.IsOperator(sender, caller) {
			allowed := l.Allowance(sender, caller, id)
			maxUint := new(uint256.Uint).SetAllOne()
			if !allowed.Eq(maxUint) {
				if allowed.Lt(amount) {
					errors.Fail(errors.State, "insufficient allowance")
				}
				l.setAllowance(sender, caller, id, math.Sub(allowed, amount))
			}
		}
	}
	l.move(sender, receiver, id, amount)
}

func (l *Ledger) move(from, to address, id string, amount *uint256.Uint) {
	if amount.IsZero() {
		return
	}
	bal := l.rawBalance(from, id)
	if bal.Lt(amount) {
		errors.Fail(errors.Transfer, "transfer exceeds balance for "+shortId(id)+" have "+bal.String()+
			" want " + amount.String())
	}
	l.setBalance(from, id, math.Sub(bal, amount))
	l.setBalance(to, id, math.Add(l.rawBalance(to, id), amount))
}

func (l *Ledger) setAllowance(owner, spender address, id string, amount *uint256.Uint) {
	key := allowanceKey(owner, spender, id)
	if amount.IsZero() {
		l.allowances.Remove(key)
		return
	}
	l.allowances.Set(key, amount)
}

// Approve sets the spender allowance for id.
func (l *Ledger) Approve(owner, spender address, id string, amount *uint256.Uint) {
	l.setAllowance(owner, spender, id, amount.Clone())
}

// SetOperator authorizes or revokes an operator for the whole ledger.
func (l *Ledger) SetOperator(owner, operator address, approved bool) {
	key := userKey(owner) + "/" + userKey(operator)
	if approved {
		l.operators.Set(key, true)
		return
	}
	l.operators.Remove(key)
}

// TotalSupplyCount returns the number of ids with nonzero supply.
func (l *Ledger) TotalSupplyCount() int {
	return l.supplies.Size()
}

// RenderBalances lists the balances of owner for the supplied ids. It is used by
// realm render functions, which must stay bounded, so the caller passes the ids
// it wants to show.
func (l *Ledger) RenderBalances(owner address, ids []string) string {
	var b strings.Builder
	b.WriteString("balances of " + owner.String() + "\n")
	for _, id := range ids {
		b.WriteString("  " + shortId(id) + ": " + l.BalanceOf(owner, id).String() + "\n")
	}
	return b.String()
}

func shortId(id string) string {
	if len(id) <= 18 {
		return id
	}
	return id[:10] + "..." + id[len(id)-6:]
}

// KeyIndex renders a tree key for debugging and tests.
func KeyIndex(i int) string {
	return strconv.Itoa(i)
}

// Ids returns up to limit token ids that currently have supply.
func (l *Ledger) Ids(limit int) []string {
	out := []string{}
	l.supplies.Iterate("", "", func(key string, value any) bool {
		out = append(out, key)
		return len(out) >= limit
	})
	return out
}

// SupplyCount returns the number of ids with nonzero supply.
func (l *Ledger) SupplyCount() int {
	return l.supplies.Size()
}

// BalanceCount returns the number of stored balances.
func (l *Ledger) BalanceCount() int {
	return l.balances.Size()
}

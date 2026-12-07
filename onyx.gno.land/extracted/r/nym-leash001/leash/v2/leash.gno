// Package leash is the vault realm: owners give each agent a per-period allowance and Spend refuses anything over it.
package leash

import (
	"math"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nym-leash001/lshusd"
)

const ugnot = "ugnot"

var (
	vaults    avl.Tree // owner address -> int64 ugnot balance
	tokenBals avl.Tree // balKey(owner, tokenKey) -> int64 GRC20 balance (D-004)
	tokens    avl.Tree // tokenKey -> *grc20.Token

	pkgPath string // this realm's path, for Render links
)

// The token list is fixed at deploy; a new token means a new realm version (D-007).
func init(cur realm) {
	pkgPath = cur.PkgPath()
	tokens.Set(lshusd.Key, lshusd.Token)
}

func balKey(owner address, tokenKey string) string {
	return pairKey(owner, tokenKey)
}

func allowKey(agent address, tokenKey string) string {
	return pairKey(agent, tokenKey)
}

func pairKey(addr address, tokenKey string) string {
	return addr.String() + "|" + tokenKey
}

// validToken accepts "ugnot" as well as listed GRC20 keys, unlike mustToken.
func validToken(tokenKey string) {
	if tokenKey != ugnot {
		mustToken(tokenKey)
	}
}

func mustToken(tokenKey string) *grc20.Token {
	tok := tokens.Get(tokenKey)
	if tok == nil {
		panic(ErrUnknownToken)
	}
	return tok.(*grc20.Token)
}

func mustPositive(amount int64) {
	if amount <= 0 {
		panic(ErrInvalidAmount)
	}
}

func balanceTree(owner address, tokenKey string) (*avl.Tree, string) {
	if tokenKey == ugnot {
		return &vaults, owner.String()
	}
	return &tokenBals, balKey(owner, tokenKey)
}

func balanceOf(owner address, tokenKey string) int64 {
	tree, key := balanceTree(owner, tokenKey)
	if v := tree.Get(key); v != nil {
		return v.(int64)
	}
	return 0
}

func setBalance(owner address, tokenKey string, amount int64) {
	tree, key := balanceTree(owner, tokenKey)
	tree.Set(key, amount)
}

// creditedBalance panics on overflow and leaves storing the result to the caller.
func creditedBalance(owner address, tokenKey string, amount int64) int64 {
	bal := balanceOf(owner, tokenKey)
	if bal > math.MaxInt64-amount {
		panic(ErrOverflow)
	}
	return bal + amount
}

// debitedBalance panics if the balance is short and leaves storing the result to the caller.
func debitedBalance(owner address, tokenKey string, amount int64) int64 {
	bal := balanceOf(owner, tokenKey)
	if bal < amount {
		panic(ErrInsufficient)
	}
	return bal - amount
}

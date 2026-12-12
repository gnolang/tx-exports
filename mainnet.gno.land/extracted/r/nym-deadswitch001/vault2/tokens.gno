// Tokens: the GRC20 rail.
//
// A vault holds exactly one GNOT balance plus any number of registered
// GRC20 pots, keyed by the registry's canonical `realm.symbol` key. Each
// pot carries its own balance and its own claim-time snapshot, so the two
// asset classes can never pay out of each other: a GNOT payout is computed
// from the GNOT balance alone, and a token payout from that token's pot
// alone.
//
// The rails run in opposite directions by construction, which is what makes
// them safe without an escrow:
//
//   - Deposit is a pull. The depositor approves the vault realm on the token
//     first, then DepositToken draws on that allowance as itself, so every
//     debit is one the owner authorized against this specific realm.
//   - Payout is a push. The vault pays out of its own balance, which needs
//     nobody's cooperation and can never reach further than what it holds.
//
// This mirrors gno.land/r/nt/grc20reg/v0's own calling convention: both
// wrappers are non-crossing and take `0, cur`, because a crossing call would
// rebind the actor to the registry's own balance rather than the vault's.
package vault2

import (
	"time"

	"gno.land/r/nt/grc20reg/v0"
)

// pot is one vault's holding of one registered GRC20 token.
type pot struct {
	balance int64
	base    int64 // snapshot taken at the first claim, like gnotBase
}

// DepositToken draws `amount` of `tokenKey` from the caller's allowance into
// this vault. The caller must have approved the vault address on the token
// realm beforehand; without that allowance the registry refuses the pull and
// nothing is recorded.
func DepositToken(cur realm, id int, tokenKey string, amount int64) {
	v := mustVault(id)
	require(cur.Previous().IsUserCall(), "only direct user calls are accepted")
	require(grc20reg.Get(tokenKey) != nil, "unknown token")
	require(amount > 0, "amount must be positive")

	st := v.Status(time.Now())
	require(!st.terminal() && st != StateClaimable, "vault is not accepting deposits")

	// Pull as this realm, against the allowance the depositor granted it.
	grc20reg.TransferFrom(0, cur, tokenKey, cur.Previous().Address(), cur.Address(), amount)
	v.potOf(tokenKey).balance += amount
}

// WithdrawToken pays `amount` of one token back to the owner, under exactly
// the same conditions as Withdraw: healthy, or settled with nobody left to
// protect.
func WithdrawToken(cur realm, id int, tokenKey string, amount int64) {
	v := mustOwnedVault(cur, id)
	st := v.Status(time.Now())

	require(st == StatePing || st == StateClosed ||
		(st == StateClaimable && v.shareSum() == 0),
		"only a healthy vault can withdraw")
	require(amount > 0, "amount must be positive")
	require(grc20reg.Get(tokenKey) != nil, "unknown token")

	p := v.peekPot(tokenKey)
	require(p != nil && amount <= p.balance, "insufficient vault balance")

	p.balance -= amount
	grc20reg.Transfer(0, cur, tokenKey, v.owner, amount)
}

// refundTokens returns every held token to the owner alongside refund. Only
// reachable from Cancel, so the vault is by definition still healthy.
func (v *Vault) refundTokens(cur realm) {
	for _, key := range v.tokenKeys {
		p := v.peekPot(key)
		if p == nil || p.balance == 0 {
			continue
		}
		amount := p.balance
		p.balance = 0
		p.base = 0
		grc20reg.Transfer(0, cur, key, v.owner, amount)
	}
}

// payTokenShares pays `share` basis points of every held token to `heir`.
// Snapshots each pot at the first claim, exactly as the GNOT rail does, so
// heirs claiming in any order are all paid against the same numbers.
func (v *Vault) payTokenShares(cur realm, heir address, share int64) {
	for _, key := range v.tokenKeys {
		p := v.peekPot(key)
		if p == nil || p.balance == 0 {
			continue
		}
		if p.base == 0 {
			p.base = p.balance
		}
		payout := p.base * share / ShareTotal
		if payout <= 0 {
			continue
		}
		p.balance -= payout
		grc20reg.Transfer(0, cur, key, heir, payout)
	}
}

// potOf returns the pot for tokenKey, creating it on first deposit.
func (v *Vault) potOf(tokenKey string) *pot {
	if p := v.peekPot(tokenKey); p != nil {
		return p
	}
	p := &pot{}
	v.tokens.Set(tokenKey, p)
	v.tokenKeys = append(v.tokenKeys, tokenKey)
	return p
}

// peekPot returns the pot for tokenKey, or nil if the vault holds none.
// Read-only: queries must not allocate state.
func (v *Vault) peekPot(tokenKey string) *pot {
	raw := v.tokens.Get(tokenKey)
	if raw == nil {
		return nil
	}
	return raw.(*pot)
}

// TokenBalance reports how much of one registered token this vault holds.
// A vault that has never seen the token holds 0.
func TokenBalance(id int, tokenKey string) int64 {
	p := mustVault(id).peekPot(tokenKey)
	if p == nil {
		return 0
	}
	return p.balance
}

// TokenClaimableShare reports what an heir would receive of one token from
// their next claim, without performing it.
func TokenClaimableShare(id int, tokenKey string, heir address) int64 {
	v := mustVault(id)
	raw := v.heirs.Get(string(heir))
	if raw == nil || raw.(*Heir).claimed {
		return 0
	}
	p := v.peekPot(tokenKey)
	if p == nil || p.balance == 0 {
		return 0
	}
	base := p.base
	if base == 0 {
		base = p.balance
	}
	return base * raw.(*Heir).share / ShareTotal
}

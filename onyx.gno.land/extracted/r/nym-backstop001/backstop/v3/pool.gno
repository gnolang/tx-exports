package backstop

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-backstop001/solvency/v1"
)

var nextRequestID uint64 = 1

// requestsByOwner indexes pending exits by owner, so the account page reads
// only that owner's requests instead of every pool's request tree.
var requestsByOwner = avl.NewTree() // address.String()+":"+pid -> *WithdrawRequest

// Supply adds underwriter capital to a vault's pool (SPEC §7.4). Send the
// ugnot with the call. Shares are minted at NAV, rounded down.
func Supply(cur realm, vault string) int64 {
	who := signer()
	l := mustListing(vault)
	p := l.Pool
	if p.Phase != PhaseOpen {
		panic("backstop: pool is not open")
	}
	amt := unsafe.OriginSend().AmountOf(denom)
	if amt < MinSupply {
		panic("backstop: supply below minimum")
	}
	now := time.Now()
	process(l, now)
	var shares int64
	if p.TotalShares == 0 {
		shares = amt
	} else {
		nav := navOf(p)
		if nav <= 0 {
			panic("backstop: pool has no net asset value")
		}
		shares = solvency.MulDiv(amt, p.TotalShares, nav)
	}
	if shares <= 0 {
		panic("backstop: supply too small for one share")
	}
	takeIn(cur, p, amt)
	p.TotalShares += shares
	setInt(p.Shares, who.String(), getInt(p.Shares, who.String())+shares)
	touch(who, vault)
	l.note("supply", who, amt, 0)
	chain.Emit("Supplied",
		"vault", vault, "who", who.String(),
		"amount", strconv.FormatInt(amt, 10), "shares", strconv.FormatInt(shares, 10))
	return shares
}

// RequestWithdraw starts an underwriter exit. The shares stay liable until
// Withdraw executes after the cooldown (SPEC §16 T9).
func RequestWithdraw(cur realm, vault string, shares int64) uint64 {
	l := mustListing(vault)
	p := l.Pool
	who := signer()
	free := getInt(p.Shares, who.String())
	if shares <= 0 || shares > free {
		panic("backstop: not enough free shares")
	}
	setInt(p.Shares, who.String(), free-shares)
	id := nextRequestID
	nextRequestID++
	req := &WithdrawRequest{ID: id, Vault: vault, Owner: who, Shares: shares, ReadyAt: time.Now().Add(l.Params.Cooldown)}
	p.Requests.Set(pid(id), req)
	requestsByOwner.Set(who.String()+":"+pid(id), req)
	chain.Emit("WithdrawRequested",
		"vault", vault, "who", who.String(), "id", strconv.FormatUint(id, 10),
		"shares", strconv.FormatInt(shares, 10), "readyAt", strconv.FormatInt(req.ReadyAt.Unix(), 10))
	return id
}

// Withdraw executes a matured request at NAV. While the pool is open, the
// pool must stay fully collateralised; while latched, exits wait for Settle.
func Withdraw(cur realm, vault string, requestID uint64) int64 {
	l := mustListing(vault)
	p := l.Pool
	v := p.Requests.Get(pid(requestID))
	if v == nil {
		panic("backstop: unknown withdraw request")
	}
	req := v.(*WithdrawRequest)
	who := signer()
	if req.Owner != who {
		panic("backstop: not your withdraw request")
	}
	now := time.Now()
	if now.Before(req.ReadyAt) {
		panic("backstop: cooldown not over")
	}
	if p.Phase == PhaseLatched {
		panic("backstop: pool is latched; withdraw after Settle")
	}
	process(l, now)
	amt := solvency.MulDiv(req.Shares, navOf(p), p.TotalShares)
	if p.Phase == PhaseOpen && p.Coins-amt < p.OutstandingCover {
		panic("backstop: withdrawal would leave outstanding cover uncollateralised")
	}
	p.TotalShares -= req.Shares
	p.Requests.Remove(pid(requestID))
	requestsByOwner.Remove(who.String() + ":" + pid(requestID))
	payOut(cur, p, who, amt)
	l.note("exit", who, amt, requestID)
	chain.Emit("Withdrawn",
		"vault", vault, "who", who.String(), "id", strconv.FormatUint(requestID, 10),
		"amount", strconv.FormatInt(amt, 10))
	return amt
}

// navOf = coins - unearned premiums - reserved payouts.
func navOf(p *Pool) int64 {
	nav := p.Coins - p.Accrual.UnearnedUgnot() - p.Reserved
	if nav < 0 {
		return 0
	}
	return nav
}

// process pops expired policies (in expiry order, at most ExpiryBatch) and
// advances premium accrual to now. Only meaningful while the pool is open.
func process(l *Listing, now time.Time) {
	p := l.Pool
	if p.Phase != PhaseOpen {
		return
	}
	nowU := now.Unix()
	var due []string
	p.ExpiryIndex.Iterate("", padInt(nowU)+":~", func(key string, _ any) bool {
		due = append(due, key)
		return len(due) >= ExpiryBatch
	})
	for _, key := range due {
		id := p.ExpiryIndex.Get(key).(uint64)
		p.ExpiryIndex.Remove(key)
		pol := mustPolicy(id)
		if pol.Expired || pol.Claimed {
			continue
		}
		p.Accrual.Expire(pol.Rate, pol.ExpiresAt.Unix())
		p.OutstandingCover -= pol.Cover
		pol.Expired = true
	}
	p.Accrual.Advance(nowU)
}

// Poke lets anyone catch up expiries and accrual.
func Poke(cur realm, vault string) {
	process(mustListing(vault), time.Now())
}

func send(cur realm, to address, amt int64) {
	if amt <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{denom, amt}})
}

// PoolInfo returns the pool's headline numbers.
func PoolInfo(vault string) (coins, shares, nav, outstanding int64, phase string) {
	p := mustListing(vault).Pool
	return p.Coins, p.TotalShares, navOf(p), p.OutstandingCover, p.Phase
}

// SharesOf is an underwriter's free (not pending) shares.
func SharesOf(vault string, who address) int64 {
	return getInt(mustListing(vault).Pool.Shares, who.String())
}

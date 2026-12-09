package minttest

import (
	"chain"
	"chain/banker"
)

// MintUgnot attempts to mint native ugnot via the realm-issue banker.
func MintUgnot(cur realm, addr address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmIssue, cur)
	b.IssueCoin(addr, "ugnot", amount)
}

// MintAny attempts to mint an arbitrary denom string.
func MintAny(cur realm, addr address, denom string, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmIssue, cur)
	b.IssueCoin(addr, denom, amount)
}

// MintOwn mints a denom carrying this realm's proper prefix.
func MintOwn(cur realm, addr address, base string, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmIssue, cur)
	b.IssueCoin(addr, "/"+cur.PkgPath()+":"+base, amount)
}

// RemoveUgnot attempts to remove native ugnot from addr.
func RemoveUgnot(cur realm, addr address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmIssue, cur)
	b.RemoveCoin(addr, "ugnot", amount)
}

// Drain sends all coins held by this realm to target.
func Drain(cur realm, target address) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	coins := b.GetCoins(cur.Address())
	b.SendCoins(cur.Address(), target, coins)
}

// Bal reads a balance using a readonly banker.
func Bal(addr address, denom string) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, denom)
}

// Total reads total supply using a readonly banker.
func Total(denom string) int64 {
	return banker.NewReadonlyBanker().TotalCoin(denom)
}

// Ping is a no-op to verify realm execution.
func Ping(cur realm) string {
	return "pong:" + cur.PkgPath()
}

var _ = chain.Coins{}

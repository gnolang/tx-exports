package backstop

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-backstop001/solvency/v1"
)

var listings = avl.NewTree() // vault pkgpath -> *Listing
var names = avl.NewTree()    // lower-cased listing name -> vault pkgpath

// Register lists the calling realm (SPEC §7.1). It must be called by the
// vault's own code, typically from `func init(cur realm)`:
//
//	backstop.Register(cross(cur), "Tavern Savings", "default")
//
// The listing key is the caller's exact package path.
func Register(cur realm, name string, preset string) {
	path := cur.Previous().PkgPath()
	if path == "" {
		panic("backstop: Register must be called by a realm, not a user")
	}
	if listings.Has(path) {
		panic("backstop: already listed: " + path)
	}
	checkName(name)
	p := paramsFor(preset)
	l := newListing(path, name, p, time.Now())
	l.LastHolds = holdsOf(path)
	listings.Set(path, l)
	names.Set(strings.ToLower(name), path)
	chain.Emit("Listed",
		"vault", path,
		"name", name,
		"preset", p.Preset,
		"threshold", strconv.FormatInt(p.ThresholdBps, 10),
		"rate", strconv.FormatInt(p.RateBpsPerYear, 10),
	)
}

// checkName keeps listing names plain and unique (SPEC §16 T15). Names are
// written into Backstop's own markdown pages, so a hostile name could
// otherwise inject links, fake table rows or a fake "TRIGGERABLE" banner,
// or copy an existing vault's name to borrow its reputation.
func checkName(name string) {
	if len(name) < 2 || len(name) > 40 {
		panic("backstop: name must be 2-40 characters")
	}
	if name[0] == ' ' || name[len(name)-1] == ' ' || strings.Contains(name, "  ") {
		panic("backstop: name has leading, trailing or double spaces")
	}
	for _, c := range name {
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || strings.ContainsRune(" .-'&", c)
		if !ok {
			panic("backstop: name may only use letters, digits, spaces and . - ' &")
		}
	}
	if names.Has(strings.ToLower(name)) {
		panic("backstop: name already taken: " + name)
	}
}

// OnDeposit is called by a listed vault after it received a deposit
// (SPEC §7.2). The amount is credited to the transaction signer only if it
// is backed by coins sent with the transaction AND by a matching increase
// of the vault's real balance; otherwise the whole deposit reverts.
func OnDeposit(cur realm, amount int64) {
	l := callerListing(cur)
	if amount <= 0 {
		panic("backstop: deposit amount must be positive")
	}
	sent := unsafe.OriginSend().AmountOf(denom)
	if amount > sent {
		panic("backstop: deposit exceeds coins sent with the transaction")
	}
	h := holdsOf(l.Path)
	if h-l.LastHolds < amount {
		panic("backstop: deposit not reflected in the vault's balance")
	}
	who := unsafe.OriginCaller()
	bal := getInt(l.Ledger, who.String())
	if bal == 0 {
		l.Depositor++
	}
	setInt(l.Ledger, who.String(), bal+amount)
	l.OwesTotal += amount
	touch(who, l.Path)
	l.LastHolds = h
	l.note("deposit", who, amount, 0)
	chain.Emit("Deposit",
		"vault", l.Path,
		"who", who.String(),
		"amount", strconv.FormatInt(amount, 10),
		"owes", strconv.FormatInt(l.OwesTotal, 10),
		"holds", strconv.FormatInt(h, 10),
	)
}

// OnWithdraw is called by a listed vault after it paid a withdrawal
// (SPEC §7.2). It can only ever debit the transaction signer's own balance,
// so a vault cannot lower what it owes to anyone else. It never panics
// after authentication: Backstop must not be able to brick withdrawals.
func OnWithdraw(cur realm, amount int64) {
	l := callerListing(cur)
	if amount <= 0 {
		return
	}
	who := unsafe.OriginCaller()
	key := who.String()
	bal := getInt(l.Ledger, key)
	debit := min64(amount, bal)
	if l.Pool.Phase == PhaseLatched && !l.Snapshots.Has(key) {
		l.Snapshots.Set(key, bal)
	}
	if debit > 0 {
		if bal-debit == 0 {
			l.Depositor--
		}
		setInt(l.Ledger, key, bal-debit)
		l.OwesTotal -= debit
		if l.Pool.Phase == PhaseOpen {
			shrinkCover(l, who, bal-debit, time.Now())
		}
	}
	h := holdsOf(l.Path)
	l.LastHolds = h
	l.noteWithdraw(who, debit, amount)
	chain.Emit("Withdraw",
		"vault", l.Path,
		"who", key,
		"amount", strconv.FormatInt(amount, 10),
		"debit", strconv.FormatInt(debit, 10),
		"owes", strconv.FormatInt(l.OwesTotal, 10),
		"holds", strconv.FormatInt(h, 10),
	)
	if amount > debit {
		chain.Emit("WithdrawOverMirror",
			"vault", l.Path,
			"who", key,
			"amount", strconv.FormatInt(amount, 10),
			"debit", strconv.FormatInt(debit, 10),
		)
	}
}

// accounts indexes which listings an address has touched (deposited in or
// underwritten), so the account page reads only that address's entries
// instead of scanning every listing (Render stays bounded).
var accounts = avl.NewTree() // address.String()+":"+vault -> true

func touch(who address, vault string) {
	accounts.Set(who.String()+":"+vault, true)
}

// callerListing authenticates a hook call: the caller realm's exact package
// path must be listed. Users, foreign realms and `#` sub-realms all fail.
func callerListing(cur realm) *Listing {
	path := cur.Previous().PkgPath()
	v := listings.Get(path)
	if v == nil {
		panic("backstop: caller is not a listed vault: " + strconv.Quote(path))
	}
	return v.(*Listing)
}

func mustListing(vault string) *Listing {
	v := listings.Get(vault)
	if v == nil {
		panic("backstop: unknown vault " + strconv.Quote(vault))
	}
	return v.(*Listing)
}

// holdsOf reads one denom only. GetCoins would iterate every junk denom
// anyone dusted onto the address (SPEC §16 T7).
func holdsOf(path string) int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(path), denom)
}

// ---- read-only API ----

func IsListed(vault string) bool { return listings.Has(vault) }

func Holds(vault string) int64 { return holdsOf(vault) }

func Owes(vault string) int64 { return mustListing(vault).OwesTotal }

// BackingBps is Holds/Owes in basis points, uncapped.
func BackingBps(vault string) int64 {
	l := mustListing(vault)
	return solvency.BackingBps(holdsOf(vault), l.OwesTotal)
}

// IsTriggerable reports whether Trigger(vault) would currently succeed.
func IsTriggerable(vault string) bool {
	l := mustListing(vault)
	if l.Pool.Phase != PhaseOpen || l.OwesTotal <= 0 {
		return false
	}
	return solvency.BackingBps(holdsOf(vault), l.OwesTotal) < l.Params.ThresholdBps
}

// DepositOf is the depositor's balance in Backstop's mirror ledger.
func DepositOf(vault string, who address) int64 {
	return getInt(mustListing(vault).Ledger, who.String())
}

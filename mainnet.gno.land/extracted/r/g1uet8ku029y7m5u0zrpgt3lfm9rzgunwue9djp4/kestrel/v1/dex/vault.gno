package dex

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"math/overflow"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
)

const NativeDenom = "ugnot"

var (
	// registeredTokens maps symbol (e.g. "kUSD", "kBTC") -> canonical grc20.Teller.
	registeredTokens *avl.Tree

	// available maps "<addr>:<asset>" -> int64 free balance in Kestrel vault.
	available *avl.Tree

	// locked maps "<addr>:<asset>" -> int64 balance escrowed in active orders.
	locked *avl.Tree

	// protocolFees maps asset -> int64 accumulated net protocol fees.
	protocolFees *avl.Tree

	// totalAccounted maps asset -> int64 sum of all user available + locked + protocolFees.
	totalAccounted *avl.Tree
)

func initVault() {
	registeredTokens = avl.NewTree()
	available = avl.NewTree()
	locked = avl.NewTree()
	protocolFees = avl.NewTree()
	totalAccounted = avl.NewTree()
}

// RegisterToken registers a canonical GRC20 teller so it can be deposited and traded on Kestrel.
// Enforces grc20.IsCanonicalTeller to block spoofed/embedded teller attacks.
func RegisterToken(cur realm, symbol string, teller grc20.Teller) {
	if symbol == "" || symbol == NativeDenom {
		panic("dex: invalid token symbol")
	}
	if teller == nil || !grc20.IsCanonicalTeller(teller) {
		panic("dex: teller must be a canonical grc20.Teller")
	}
	if registeredTokens.Has(symbol) {
		panic("dex: token already registered: " + symbol)
	}
	registeredTokens.Set(symbol, teller)
	chain.Emit("KestrelTokenRegistered", "symbol", symbol, "name", teller.GetName())
}

// DepositGNOT deposits native ugnot sent with the transaction into the caller's Kestrel vault.
// Enforces direct user call (IsUserCall) + OriginSend + live banker solvency check against phantom payments.
func DepositGNOT(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("dex: DepositGNOT must be called directly by a user")
	}
	caller := cur.Previous().Address()
	sent := unsafe.OriginSend().AmountOf(NativeDenom)
	if sent <= 0 {
		panic("dex: must send positive ugnot to deposit")
	}
	ro := banker.NewReadonlyBanker()
	held := ro.GetCoin(cur.Address(), NativeDenom)
	prevAcc := getTreeInt64(totalAccounted, NativeDenom)
	if held < prevAcc+sent {
		panic("dex: phantom payment rejected — realm balance below accounted deposit")
	}
	creditAvailable(caller, NativeDenom, sent)
	addAccounted(NativeDenom, sent)

	chain.Emit("KestrelDeposit", "trader", caller.String(), "asset", NativeDenom, "amount", strconv.FormatInt(sent, 10))
	return sent
}

// WithdrawGNOT withdraws available ugnot from the caller's Kestrel vault back to their wallet.
func WithdrawGNOT(cur realm, amount int64) {
	if amount <= 0 {
		panic("dex: withdraw amount must be positive")
	}
	caller := cur.Previous().Address()
	debitAvailable(caller, NativeDenom, amount)
	subAccounted(NativeDenom, amount)

	realmBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmBanker.SendCoins(cur.Address(), caller, chain.Coins{chain.NewCoin(NativeDenom, amount)})

	chain.Emit("KestrelWithdraw", "trader", caller.String(), "asset", NativeDenom, "amount", strconv.FormatInt(amount, 10))
}

// DepositToken pulls approved GRC20 tokens from caller into the Kestrel vault.
func DepositToken(cur realm, symbol string, amount int64) {
	if amount <= 0 {
		panic("dex: deposit amount must be positive")
	}
	teller := mustGetTeller(symbol)
	caller := cur.Previous().Address()

	if err := teller.TransferFrom(0, cur, caller, cur.Address(), amount); err != nil {
		panic("dex: GRC20 TransferFrom failed: " + err.Error())
	}
	creditAvailable(caller, symbol, amount)
	addAccounted(symbol, amount)

	chain.Emit("KestrelDeposit", "trader", caller.String(), "asset", symbol, "amount", strconv.FormatInt(amount, 10))
}

// WithdrawToken withdraws available GRC20 tokens from the Kestrel vault to caller.
func WithdrawToken(cur realm, symbol string, amount int64) {
	if amount <= 0 {
		panic("dex: withdraw amount must be positive")
	}
	teller := mustGetTeller(symbol)
	caller := cur.Previous().Address()

	debitAvailable(caller, symbol, amount)
	subAccounted(symbol, amount)

	if err := teller.Transfer(0, cur, caller, amount); err != nil {
		panic("dex: GRC20 Transfer failed: " + err.Error())
	}

	chain.Emit("KestrelWithdraw", "trader", caller.String(), "asset", symbol, "amount", strconv.FormatInt(amount, 10))
}

// AvailableBalance returns a trader's free (unlocked) balance of asset inside Kestrel.
func AvailableBalance(trader address, asset string) int64 {
	return getTreeInt64(available, balKey(trader, asset))
}

// LockedBalance returns a trader's escrowed balance of asset in active orders.
func LockedBalance(trader address, asset string) int64 {
	return getTreeInt64(locked, balKey(trader, asset))
}

// ProtocolFeeBalance returns total accumulated protocol fees for asset.
func ProtocolFeeBalance(asset string) int64 {
	return getTreeInt64(protocolFees, asset)
}

// CheckSolvency verifies on-chain that Kestrel's actual held balance >= total accounted liabilities.
func CheckSolvency(cur realm, asset string) (held int64, accounted int64, solvent bool) {
	accounted = getTreeInt64(totalAccounted, asset)
	if asset == NativeDenom {
		ro := banker.NewReadonlyBanker()
		held = ro.GetCoin(cur.Address(), NativeDenom)
	} else {
		teller := mustGetTeller(asset)
		held = teller.BalanceOf(cur.Address())
	}
	return held, accounted, held >= accounted
}

// --- Internal vault accounting helpers ---

func balKey(addr address, asset string) string {
	return addr.String() + ":" + asset
}

func getTreeInt64(t *avl.Tree, key string) int64 {
	raw := t.Get(key)
	if raw == nil {
		return 0
	}
	return raw.(int64)
}

func setTreeInt64(t *avl.Tree, key string, val int64) {
	if val < 0 {
		panic("dex: negative vault balance invariant violation for " + key)
	}
	if val == 0 {
		t.Remove(key)
		return
	}
	t.Set(key, val)
}

func creditAvailable(addr address, asset string, amount int64) {
	if amount == 0 {
		return
	}
	if amount < 0 {
		panic("dex: negative credit")
	}
	k := balKey(addr, asset)
	prev := getTreeInt64(available, k)
	next, ok := overflow.Add64(prev, amount)
	if !ok {
		panic("dex: balance overflow")
	}
	setTreeInt64(available, k, next)
}

func debitAvailable(addr address, asset string, amount int64) {
	if amount == 0 {
		return
	}
	if amount < 0 {
		panic("dex: negative debit")
	}
	k := balKey(addr, asset)
	prev := getTreeInt64(available, k)
	if prev < amount {
		panic("dex: insufficient available " + asset + " balance")
	}
	setTreeInt64(available, k, prev-amount)
}

func lockFunds(addr address, asset string, amount int64) {
	if amount == 0 {
		return
	}
	debitAvailable(addr, asset, amount)
	k := balKey(addr, asset)
	prev := getTreeInt64(locked, k)
	next, ok := overflow.Add64(prev, amount)
	if !ok {
		panic("dex: locked overflow")
	}
	setTreeInt64(locked, k, next)
}

func unlockFunds(addr address, asset string, amount int64) {
	if amount == 0 {
		return
	}
	consumeLocked(addr, asset, amount)
	creditAvailable(addr, asset, amount)
}

func consumeLocked(addr address, asset string, amount int64) {
	if amount == 0 {
		return
	}
	if amount < 0 {
		panic("dex: negative consumeLocked")
	}
	k := balKey(addr, asset)
	prev := getTreeInt64(locked, k)
	if prev < amount {
		panic("dex: insufficient locked " + asset + " balance")
	}
	setTreeInt64(locked, k, prev-amount)
}

func creditProtocolFee(asset string, amount int64) {
	if amount == 0 {
		return
	}
	if amount < 0 {
		panic("dex: negative protocol fee")
	}
	prev := getTreeInt64(protocolFees, asset)
	next, ok := overflow.Add64(prev, amount)
	if !ok {
		panic("dex: protocol fee overflow")
	}
	setTreeInt64(protocolFees, asset, next)
}

func addAccounted(asset string, amount int64) {
	prev := getTreeInt64(totalAccounted, asset)
	next, ok := overflow.Add64(prev, amount)
	if !ok {
		panic("dex: accounted overflow")
	}
	setTreeInt64(totalAccounted, asset, next)
}

func subAccounted(asset string, amount int64) {
	prev := getTreeInt64(totalAccounted, asset)
	if prev < amount {
		panic("dex: accounted underflow")
	}
	setTreeInt64(totalAccounted, asset, prev-amount)
}

func mustGetTeller(symbol string) grc20.Teller {
	raw := registeredTokens.Get(symbol)
	if raw == nil {
		panic("dex: unregistered token: " + symbol)
	}
	return raw.(grc20.Teller)
}

func isValidAsset(asset string) bool {
	return asset == NativeDenom || registeredTokens.Has(asset)
}

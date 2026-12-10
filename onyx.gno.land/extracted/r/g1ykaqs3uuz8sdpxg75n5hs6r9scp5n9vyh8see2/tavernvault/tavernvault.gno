// Package tavernvault implements Tavern Vault, a GRC20 savings vault on Gno.land.
//
// Users deposit native GNOT (ugnot) and receive TVLT shares, a GRC20 token
// built on the official gno.land/p/nt/grc20/v0 package (same pattern as the
// reference r/demo/defi/foo20 realm). Shares are priced from the vault's
// tracked assets divided by the total share supply, so every share is always
// worth the same fraction of the vault.
//
// Features:
//   - Deposit: send ugnot with the call, mint TVLT shares at the current price.
//   - Withdraw: burn shares from one of your deposits, receive ugnot back.
//   - Time-lock: each deposit may be locked for N blocks. Withdrawing before
//     the unlock height pays a small early fee (1%) that stays in the vault,
//     raising the share price for everyone who remains.
//   - The share token is a full GRC20: Transfer / Approve / TransferFrom.
//
// Security notes:
//   - Deposit only accepts direct user calls (cur.Previous().IsUserCall()).
//     OriginSend() describes a real payment only for a pure EOA call; an
//     intermediate code realm could attach -send and spend the envelope
//     elsewhere, so non-user callers are rejected outright (same guard as
//     r/demo/defi/atomicswap).
//   - OriginSend is used ONLY to measure the payment, never for
//     authentication. The depositor is always cur.Previous().Address().
//   - Withdraw follows checks-effects-interactions: all state (burn, deposit
//     bookkeeping) is updated before any coins move. Gno realms are
//     single-threaded, but the ordering is kept defensive anyway.
//   - No admin, no owner, no upgrade keys: the vault is permissionless and
//     the deployer keeps no privilege over user funds.
//   - Vault accounting (totalAssets) is tracked explicitly in state instead
//     of read from the bank balance, so share math is deterministic and
//     identical in tests and on-chain. ugnot sent to the realm WITHOUT going
//     through Deposit (a plain transfer) is not counted in share price; use
//     Deposit.
package tavernvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"math/overflow"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	// Denom is the native coin accepted by the vault.
	Denom = "ugnot"
	// ShareSymbol is the GRC20 symbol of vault shares.
	ShareSymbol = "TVLT"
	// ShareName is the GRC20 name of vault shares.
	ShareName = "Tavern Vault Share"
	// ShareDecimals matches ugnot (1 GNOT = 1_000_000 ugnot).
	ShareDecimals = 6
	// PriceScale scales SharePrice(): price = ugnot per share * PriceScale.
	PriceScale = int64(1_000_000)
	// EarlyWithdrawFeeBps is the fee (in basis points) charged when a
	// locked deposit is withdrawn before its unlock height. 100 bps = 1%.
	EarlyWithdrawFeeBps = int64(100)
	// MaxLockBlocks caps the per-deposit time-lock (~58 days at ~5s/block).
	MaxLockBlocks = int64(1_000_000)
)

const (
	// DepositEvent is emitted on every successful deposit.
	DepositEvent = "Deposit"
	// WithdrawEvent is emitted on every successful withdrawal.
	WithdrawEvent = "Withdraw"
)

var (
	// Token is the public GRC20 share token.
	Token *grc20.Token
	// privateLedger is the mint/burn authority. It is never exported and
	// never leaves this realm.
	privateLedger *grc20.PrivateLedger
	// userTeller resolves the caller from the crossing frame for the
	// standard GRC20 user functions (Transfer / Approve / TransferFrom).
	userTeller grc20.Teller
	// deposits maps deposit id (as a decimal string) to *DepositRecord.
	deposits avl.Tree
	// nextDepositID is the id assigned to the next deposit.
	nextDepositID int64
	// totalAssets is the ugnot accounted to shareholders. It rises on
	// deposit and falls by the payout on withdraw; early-withdraw fees
	// stay in it, so they accrue to remaining shareholders.
	totalAssets int64
	// totalDeposited / totalWithdrawn are lifetime statistics (ugnot).
	totalDeposited  int64
	totalWithdrawn  int64
)

// DepositRecord records one user's deposit: how much ugnot went in, how many
// shares were minted, and until which block height it is locked.
type DepositRecord struct {
	ID           int64
	Owner        address
	Amount       int64 // ugnot deposited
	Shares       int64 // TVLT shares minted for this deposit
	Redeemed     int64 // shares already withdrawn from this deposit
	UnlockHeight int64 // 0 = never locked; otherwise withdraw early = fee
	Withdrawn    bool  // true once Shares == Redeemed
}

func init(cur realm) {
	// This realm only ever creates this one token, so id 0 can't collide.
	Token, privateLedger = grc20.NewToken(ShareName, ShareSymbol, ShareDecimals, 0, cur)
	userTeller = privateLedger.CallerTeller()
}

// Deposit sends ugnot to the vault and mints TVLT shares at the current
// share price. lockBlocks locks the deposit for that many blocks from the
// current height (0 = no lock). The ugnot must be attached to the call
// with -send; the amount sent IS the deposit.
//
// Returns the deposit id and the shares minted.
func Deposit(cur realm, lockBlocks int64) (int64, int64) {
	// Auth: only a direct EOA call. See package doc: OriginSend is only
	// a real payment for a user call.
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls (maketx call) can deposit")
	}
	if lockBlocks < 0 || lockBlocks > MaxLockBlocks {
		panic("lockBlocks out of range")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("deposit accepts only ugnot")
	}
	amount := sent.AmountOf(Denom)
	if amount <= 0 {
		panic("deposit requires ugnot sent with the call (-send)")
	}

	caller := cur.Previous().Address()
	shares := sharesForDeposit(amount, userTeller.TotalSupply(), totalAssets)
	if shares <= 0 {
		panic("deposit too small to mint shares")
	}

	unlockHeight := int64(0)
	if lockBlocks > 0 {
		unlockHeight = runtime.ChainHeight() + lockBlocks
	}

	nextDepositID++
	id := nextDepositID
	deposits.Set(strconv.FormatInt(id, 10), &DepositRecord{
		ID:           id,
		Owner:        caller,
		Amount:       amount,
		Shares:       shares,
		UnlockHeight: unlockHeight,
	})
	totalAssets = overflow.Add64p(totalAssets, amount)
	totalDeposited = overflow.Add64p(totalDeposited, amount)
	checkErr(privateLedger.Mint(caller, shares))

	chain.Emit(
		DepositEvent,
		"depositor", caller.String(),
		"deposit_id", strconv.FormatInt(id, 10),
		"amount", strconv.FormatInt(amount, 10),
		"shares", strconv.FormatInt(shares, 10),
		"unlock_height", strconv.FormatInt(unlockHeight, 10),
	)
	return id, shares
}

// Withdraw burns shares from one of the caller's deposits and pays back
// ugnot at the current share price. Withdrawing a locked deposit before
// its unlock height charges the early fee (see EarlyWithdrawFeeBps); the
// fee stays in the vault for remaining shareholders.
//
// Returns the ugnot paid out.
func Withdraw(cur realm, depositID int64, shares int64) int64 {
	caller := cur.Previous().Address()
	if shares <= 0 {
		panic("shares must be > 0")
	}
	dep := mustGetDeposit(depositID)
	if dep.Owner != caller {
		panic("only the deposit owner can withdraw")
	}
	remaining := dep.Shares - dep.Redeemed
	if dep.Withdrawn || shares > remaining {
		panic("not enough shares in this deposit")
	}
	totalSupply := userTeller.TotalSupply()
	if totalSupply <= 0 {
		panic("no shares outstanding")
	}
	// Price from pre-withdraw state: amount = shares * assets / supply.
	amount := overflow.Mul64p(shares, totalAssets) / totalSupply
	if amount <= 0 {
		panic("withdrawal value rounds to zero")
	}

	fee := int64(0)
	if dep.UnlockHeight > 0 && runtime.ChainHeight() < dep.UnlockHeight {
		fee = amount * EarlyWithdrawFeeBps / 10000
	}
	payout := amount - fee
	if payout <= 0 {
		panic("payout rounds to zero")
	}

	// Effects first (checks-effects-interactions): update bookkeeping and
	// burn the shares before any coins move.
	dep.Redeemed += shares
	if dep.Redeemed == dep.Shares {
		dep.Withdrawn = true
	}
	deposits.Set(strconv.FormatInt(dep.ID, 10), dep)
	totalAssets = overflow.Sub64p(totalAssets, payout)
	totalWithdrawn = overflow.Add64p(totalWithdrawn, payout)
	checkErr(privateLedger.Burn(caller, shares))

	// Interaction last: send the payout from the vault to the caller.
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), caller, chain.Coins{{Denom: Denom, Amount: payout}})

	chain.Emit(
		WithdrawEvent,
		"withdrawer", caller.String(),
		"deposit_id", strconv.FormatInt(dep.ID, 10),
		"shares", strconv.FormatInt(shares, 10),
		"payout", strconv.FormatInt(payout, 10),
		"fee", strconv.FormatInt(fee, 10),
	)
	return payout
}

// TotalSupply returns the outstanding TVLT supply.
func TotalSupply() int64 {
	return userTeller.TotalSupply()
}

// BalanceOf returns the TVLT balance of owner.
func BalanceOf(owner address) int64 {
	return userTeller.BalanceOf(owner)
}

// Allowance returns how much spender may move from owner.
func Allowance(owner, spender address) int64 {
	return userTeller.Allowance(owner, spender)
}

// Transfer moves the caller's TVLT to `to`.
func Transfer(cur realm, to address, amount int64) {
	checkErr(userTeller.Transfer(0, cur, to, amount))
}

// Approve lets spender move up to amount of the caller's TVLT.
func Approve(cur realm, spender address, amount int64) {
	checkErr(userTeller.Approve(0, cur, spender, amount))
}

// TransferFrom moves amount of owner's TVLT to `to` on the caller's allowance.
func TransferFrom(cur realm, owner, to address, amount int64) {
	checkErr(userTeller.TransferFrom(0, cur, owner, to, amount))
}

// VaultAssets returns the ugnot accounted to shareholders.
func VaultAssets() int64 {
	return totalAssets
}

// SharePrice returns the current price of one TVLT share, scaled by
// PriceScale (ugnot per share * 1_000_000). 1_000_000 means 1 ugnot/share
// (the initial 1:1 price).
func SharePrice() int64 {
	totalSupply := userTeller.TotalSupply()
	if totalSupply <= 0 || totalAssets <= 0 {
		return PriceScale
	}
	return overflow.Mul64p(totalAssets, PriceScale) / totalSupply
}

// TotalDeposited returns lifetime ugnot deposited.
func TotalDeposited() int64 {
	return totalDeposited
}

// TotalWithdrawn returns lifetime ugnot paid out.
func TotalWithdrawn() int64 {
	return totalWithdrawn
}

// DepositCount returns the number of deposits ever created.
func DepositCount() int64 {
	return nextDepositID
}

// GetDeposit returns one deposit's fields:
// owner, amount (ugnot), shares, redeemed shares, unlock height, withdrawn.
func GetDeposit(depositID int64) (address, int64, int64, int64, int64, bool) {
	dep := mustGetDeposit(depositID)
	return dep.Owner, dep.Amount, dep.Shares, dep.Redeemed, dep.UnlockHeight, dep.Withdrawn
}

// Render renders the vault for gnoweb.
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 2 && parts[0] == "balance":
		return renderUser(address(parts[1]))
	case len(parts) == 2 && parts[0] == "deposit":
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return "404\n"
		}
		return renderDeposit(int64(id))
	default:
		return "404\n"
	}
}

func renderHome() string {
	str := ""
	str += "# Tavern Vault\n\n"
	str += "Deposit GNOT, receive TVLT shares. Shares are always worth the same fraction of the vault.\n\n"
	str += Token.RenderHome()
	str += "\n"
	str += ufmt.Sprintf("* **Vault assets**: %d ugnot\n", totalAssets)
	str += ufmt.Sprintf("* **Share price**: %d (x1e-6 ugnot per share; 1000000 = 1:1)\n", SharePrice())
	str += ufmt.Sprintf("* **Total deposited**: %d ugnot\n", totalDeposited)
	str += ufmt.Sprintf("* **Total withdrawn**: %d ugnot\n", totalWithdrawn)
	str += ufmt.Sprintf("* **Deposits**: %d\n", nextDepositID)
	str += ufmt.Sprintf("* **Early withdraw fee**: %d bps (1%%) while locked\n", EarlyWithdrawFeeBps)
	str += "\n## Recent deposits\n\n"
	count := 0
	size := deposits.Size()
	max := 10
	if size < max {
		max = size
	}
	deposits.ReverseIterateByOffset(size-max, max, func(key string, value any) bool {
		dep := value.(*DepositRecord)
		str += ufmt.Sprintf("- #%d: %s deposited %d ugnot for %d TVLT (redeemed %d, unlock %d, withdrawn: %t)\n",
			dep.ID, dep.Owner.String(), dep.Amount, dep.Shares, dep.Redeemed, dep.UnlockHeight, dep.Withdrawn)
		count++
		return false
	})
	if count == 0 {
		str += "No deposits yet. Be the first to drink at the tavern.\n"
	}
	str += "\n## How to use\n\n"
	str += "1. Deposit: `gnokey maketx call -pkgpath <this realm> -func Deposit -send 1000000ugnot -args 0 ...`\n"
	str += "2. Withdraw: `gnokey maketx call -pkgpath <this realm> -func Withdraw -args <deposit-id> <shares> ...`\n"
	str += "3. Check your shares: open `/balance/<your g1 address>`.\n"
	return str
}

func renderUser(owner address) string {
	str := ""
	// The address below is attacker-controlled (it comes from the URL
	// path), so it is sanitized before it goes into the Markdown output.
	// Owner addresses printed elsewhere come from on-chain state, where
	// Deposit wrote them from cur.Previous().Address().
	str += ufmt.Sprintf("# Vault position of %s\n\n", sanitize.InlineText(owner.String()))
	str += ufmt.Sprintf("* **TVLT balance**: %d\n", userTeller.BalanceOf(owner))
	str += "\n## Deposits\n\n"
	found := false
	deposits.Iterate("", "", func(key string, value any) bool {
		dep := value.(*DepositRecord)
		if dep.Owner != owner {
			return false
		}
		found = true
		str += ufmt.Sprintf("- [#%d](/deposit/%d): %d ugnot -> %d TVLT, redeemed %d, unlock %d, withdrawn: %t\n",
			dep.ID, dep.ID, dep.Amount, dep.Shares, dep.Redeemed, dep.UnlockHeight, dep.Withdrawn)
		return false
	})
	if !found {
		str += "No deposits yet.\n"
	}
	return str
}

func renderDeposit(id int64) string {
	dep := deposits.Get(strconv.FormatInt(id, 10))
	if dep == nil {
		return "404\n"
	}
	d := dep.(*DepositRecord)
	str := ""
	str += ufmt.Sprintf("# Deposit #%d\n\n", d.ID)
	str += ufmt.Sprintf("* **Owner**: %s\n", d.Owner.String())
	str += ufmt.Sprintf("* **Amount**: %d ugnot\n", d.Amount)
	str += ufmt.Sprintf("* **Shares**: %d TVLT\n", d.Shares)
	str += ufmt.Sprintf("* **Redeemed**: %d TVLT\n", d.Redeemed)
	str += ufmt.Sprintf("* **Unlock height**: %d (0 = never locked)\n", d.UnlockHeight)
	str += ufmt.Sprintf("* **Withdrawn**: %t\n", d.Withdrawn)
	return str
}

// sharesForDeposit prices a new deposit against pre-deposit state:
// shares = amount * totalSupply / totalAssets, or 1:1 when the vault is
// empty (no supply or no assets yet).
func sharesForDeposit(amount, totalSupply, assets int64) int64 {
	if totalSupply <= 0 || assets <= 0 {
		return amount
	}
	return overflow.Mul64p(amount, totalSupply) / assets
}

func mustGetDeposit(id int64) *DepositRecord {
	dep := deposits.Get(strconv.FormatInt(id, 10))
	if dep == nil {
		panic("unknown deposit id")
	}
	return dep.(*DepositRecord)
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}

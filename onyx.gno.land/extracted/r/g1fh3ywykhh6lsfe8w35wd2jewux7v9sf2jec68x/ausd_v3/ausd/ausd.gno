// Package ausd is the canonical aUSD (Astro USD, 6 decimals) GRC-20 stablecoin realm.
//
// Supply can only be created by allow-listed minters (cdp_engine, psm) within a
// global debt cap and while minting is not paused. Holders can always transfer and
// burn their own tokens. Minters can burn from a holder only through a standard
// GRC-20 allowance (BurnFrom). Governance: two-step admin handover and a guardian
// that can only pause minting.
package ausd

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	// DefaultInitialAdmin is used when the deployer address is not a valid user address.
	DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	// DefaultGlobalDebtCap is the initial total supply ceiling (1,000,000 aUSD).
	DefaultGlobalDebtCap uint64 = 1_000_000 * 1_000_000
	// maxInt64 bounds every amount accepted by the underlying int64 ledger.
	maxInt64 uint64 = 1<<63 - 1
	// supplyRingCap holds up to 8 days of hourly cumulative supply checkpoints (> MaxPSMSupplyRefWindowSec).
	supplyRingCap        = 192
	supplyObsMinGapSec int64 = 3_600
)

type supplyObs struct {
	ts  int64
	cum types_v2.U128
}

var (
	Token       *grc20.Token
	ledger      *grc20.PrivateLedger
	userTeller  grc20.Teller
	RegistryKey string

	admin         address
	pendingAdmin  address
	guardian      address
	minters       avl.Tree // address.String() -> true
	globalDebtCap uint64
	mintPaused    bool

	cumSupplyTime types_v2.U128
	lastAccTime   int64
	supplyRing    [supplyRingCap]supplyObs
	supplyRingLen int
	supplyRingIdx int
)

func init(cur realm) {
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	guardian = deployer
	globalDebtCap = DefaultGlobalDebtCap

	Token, ledger = grc20.NewToken("Astro USD", "aUSD", 6, seqid.ID(0), cur)
	userTeller = ledger.CallerTeller()
	RegistryKey = grc20reg.Register(cross(cur), Token, "")
}

func checkErr(err error) {
	if err != nil {
		panic(err)
	}
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func assertMinter(cur realm) address {
	caller := cur.Previous().Address()
	if !minters.Has(caller.String()) {
		panic(types.ErrUnauthorized)
	}
	return caller
}

func toAmount(amount int64) int64 {
	if amount <= 0 {
		panic(types.ErrInvalidAmount)
	}
	return amount
}

// recordSupplyObs integrates oldSupply over (now - lastAccTime) BEFORE any supply mutation,
// ensuring same-block flash mints contribute zero weight to TotalSupplyTWAP (H-01).
func recordSupplyObs(now int64, oldSupply uint64) {
	if lastAccTime == 0 {
		lastAccTime = now
		supplyRing[0] = supplyObs{ts: now, cum: fp.U128Zero()}
		supplyRingLen = 1
		supplyRingIdx = 1
		return
	}
	if now <= lastAccTime {
		return
	}
	delta := types_v2.Mul64(oldSupply, uint64(now-lastAccTime))
	if sum, ok := fp.AddU128(cumSupplyTime, delta); ok {
		cumSupplyTime = sum
	}
	lastAccTime = now
	latestIdx := (supplyRingIdx - 1 + supplyRingCap) % supplyRingCap
	if supplyRingLen == 0 || now-supplyRing[latestIdx].ts >= supplyObsMinGapSec {
		supplyRing[supplyRingIdx] = supplyObs{ts: now, cum: cumSupplyTime}
		supplyRingIdx = (supplyRingIdx + 1) % supplyRingCap
		if supplyRingLen < supplyRingCap {
			supplyRingLen++
		}
	}
}

// ---------------------------------------------------------------- GRC-20 surface

func GetName() string                  { return Token.GetName() }
func GetSymbol() string                { return Token.GetSymbol() }
func GetDecimals() int                 { return Token.GetDecimals() }
func TotalSupply() int64               { return Token.TotalSupply() }
func BalanceOf(owner address) int64    { return Token.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return Token.Allowance(owner, spender) }
func GetRegistryKey() string           { return RegistryKey }

// Transfer moves amount from the caller to `to`.
func Transfer(cur realm, to address, amount int64) {
	checkErr(userTeller.Transfer(0, cur, to, amount))
}

// Approve sets the caller's allowance for spender.
func Approve(cur realm, spender address, amount int64) {
	checkErr(userTeller.Approve(0, cur, spender, amount))
}

// TransferFrom moves amount from `from` to `to`, spending the caller's allowance.
func TransferFrom(cur realm, from, to address, amount int64) {
	checkErr(userTeller.TransferFrom(0, cur, from, to, amount))
}

// ---------------------------------------------------------------- privileged supply

// Mint creates amount aUSD for `to`. Minter-only, blocked while paused, bounded by the global cap.
func Mint(cur realm, to address, amount int64) {
	caller := assertMinter(cur)
	if mintPaused {
		panic(types.ErrMintPaused)
	}
	toAmount(amount)
	if !to.IsValid() {
		panic(types.ErrInvalidAddress)
	}
	supply := uint64(Token.TotalSupply())
	newSupply, ok := fp.AddU64(supply, uint64(amount))
	if !ok || newSupply > globalDebtCap || newSupply > maxInt64 {
		panic(types.ErrGlobalCapExceeded)
	}
	recordSupplyObs(time.Now().Unix(), supply)
	checkErr(ledger.Mint(to, amount))
	chain.Emit("AusdMinted", "minter", caller.String(), "to", to.String(), "amount", strconv.FormatInt(amount, 10))
}

// MintAccruedInterest creates amount aUSD for `to` to settle already-accrued borrow interest
// on existing vault debt (H-02). Exempt from mintPaused and globalDebtCap so repayments and
// closes remain live without forgiving borrower interest.
func MintAccruedInterest(cur realm, to address, amount int64) {
	caller := assertMinter(cur)
	toAmount(amount)
	if !to.IsValid() {
		panic(types.ErrInvalidAddress)
	}
	supply := uint64(Token.TotalSupply())
	newSupply, ok := fp.AddU64(supply, uint64(amount))
	if !ok || newSupply > maxInt64 {
		panic(types.ErrOverflow)
	}
	recordSupplyObs(time.Now().Unix(), supply)
	checkErr(ledger.Mint(to, amount))
	chain.Emit("AusdInterestMinted", "minter", caller.String(), "to", to.String(), "amount", strconv.FormatInt(amount, 10))
}

// Burn destroys amount aUSD from the caller's own balance (any holder).
func Burn(cur realm, amount int64) {
	toAmount(amount)
	caller := cur.Previous().Address()
	recordSupplyObs(time.Now().Unix(), uint64(Token.TotalSupply()))
	checkErr(ledger.Burn(caller, amount))
	chain.Emit("AusdBurned", "from", caller.String(), "amount", strconv.FormatInt(amount, 10))
}

// BurnFrom destroys amount aUSD from `from`, spending from's allowance to the calling minter.
func BurnFrom(cur realm, from address, amount int64) {
	caller := assertMinter(cur)
	toAmount(amount)
	recordSupplyObs(time.Now().Unix(), uint64(Token.TotalSupply()))
	checkErr(ledger.SpendAllowance(from, caller, amount))
	checkErr(ledger.Burn(from, amount))
	chain.Emit("AusdBurned", "from", from.String(), "by", caller.String(), "amount", strconv.FormatInt(amount, 10))
}

// ---------------------------------------------------------------- governance

// SetMinter grants or revokes mint/burnFrom rights (admin only).
func SetMinter(cur realm, minter address, allowed bool) {
	assertAdmin(cur)
	if !minter.IsValid() {
		panic(types.ErrInvalidAddress)
	}
	if allowed {
		minters.Set(minter.String(), true)
	} else {
		minters.Remove(minter.String())
	}
	chain.Emit("AusdMinterSet", "minter", minter.String(), "allowed", strconv.FormatBool(allowed))
}

// SetGlobalDebtCap updates the total supply ceiling (admin only). A cap below the
// current supply only blocks future mints; it never affects existing balances.
func SetGlobalDebtCap(cur realm, cap uint64) {
	assertAdmin(cur)
	if cap > maxInt64 {
		panic(types.ErrInvalidConfig)
	}
	globalDebtCap = cap
	chain.Emit("AusdGlobalDebtCapSet", "cap", strconv.FormatUint(cap, 10))
}

// SetMintPaused pauses (admin or guardian) or unpauses (admin only) minting.
func SetMintPaused(cur realm, paused bool) {
	caller := cur.Previous().Address()
	if paused {
		if caller != admin && caller != guardian {
			panic(types.ErrUnauthorized)
		}
	} else if caller != admin {
		panic(types.ErrUnauthorized)
	}
	mintPaused = paused
	chain.Emit("AusdMintPausedSet", "paused", strconv.FormatBool(paused), "by", caller.String())
}

// SetGuardian replaces the guardian (admin only).
func SetGuardian(cur realm, g address) {
	assertAdmin(cur)
	if !g.IsValid() {
		panic(types.ErrInvalidAddress)
	}
	guardian = g
	chain.Emit("AusdGuardianSet", "guardian", g.String())
}

// ProposeAdmin starts a two-step admin handover.
func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() {
		panic(types.ErrInvalidAddress)
	}
	pendingAdmin = candidate
	chain.Emit("AdminProposed", "current", admin.String(), "pending", candidate.String())
}

// AcceptAdmin completes the handover; callable only by the pending admin.
func AcceptAdmin(cur realm) {
	if pendingAdmin == "" {
		panic(types.ErrNoPendingAdmin)
	}
	caller := cur.Previous().Address()
	if caller != pendingAdmin {
		panic(types.ErrUnauthorized)
	}
	prev := admin
	admin = caller
	pendingAdmin = ""
	chain.Emit("AdminAccepted", "from", prev.String(), "to", admin.String())
}

// CancelPendingAdmin clears a pending handover (admin only).
func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = ""
}

// ---------------------------------------------------------------- views

func Admin() address          { return admin }
func PendingAdmin() address   { return pendingAdmin }
func Guardian() address       { return guardian }
func GlobalDebtCap() uint64   { return globalDebtCap }
func MintPaused() bool        { return mintPaused }
func IsMinter(a address) bool { return minters.Has(a.String()) }

// MintHeadroom returns how much more aUSD can be minted under the global cap.
func MintHeadroom() uint64 {
	return fp.SatSubU64(globalDebtCap, uint64(Token.TotalSupply()))
}

// PokeSupplyTWAP updates the cumulative supply-time integral and returns the 24h TWAP supply.
func PokeSupplyTWAP(cur realm) uint64 {
	_ = cur
	raw := Token.TotalSupply()
	if raw < 0 {
		raw = 0
	}
	recordSupplyObs(time.Now().Unix(), uint64(raw))
	return TotalSupplyTWAP(types.DefaultPSMSupplyRefWindowSec)
}

// TotalSupplyTWAP returns min(liveSupply, TWAP(windowSec)) using the on-chain supply-time
// integral ring buffer, guaranteeing zero same-block flash-mint inflation even after idle windows.
func TotalSupplyTWAP(windowSec int64) uint64 {
	raw := Token.TotalSupply()
	if raw <= 0 {
		return 0
	}
	live := uint64(raw)
	if windowSec <= 0 {
		return live
	}
	if supplyRingLen == 0 {
		return 0
	}
	now := time.Now().Unix()
	curCum := cumSupplyTime
	if now > lastAccTime {
		if sum, ok := fp.AddU128(curCum, types_v2.Mul64(live, uint64(now-lastAccTime))); ok {
			curCum = sum
		}
	}
	target := now - windowSec
	var hasBest bool
	var best supplyObs
	var hasEarliest bool
	var earliest supplyObs
	for i := 0; i < supplyRingLen; i++ {
		idx := (supplyRingIdx - 1 - i + supplyRingCap) % supplyRingCap
		obs := supplyRing[idx]
		if !hasEarliest || obs.ts < earliest.ts {
			hasEarliest = true
			earliest = obs
		}
		if obs.ts <= target && (!hasBest || obs.ts > best.ts) {
			hasBest = true
			best = obs
		}
	}
	var base supplyObs
	var denom uint64
	if hasBest {
		base = best
		denom = uint64(now - base.ts)
	} else {
		base = earliest
		denom = uint64(windowSec)
	}
	if denom == 0 {
		return 0
	}
	diff, ok := fp.SubU128(curCum, base.cum)
	if !ok {
		return 0
	}
	twap, ok := fp.MulDivU128x64ToU64Floor(diff, 1, denom)
	if !ok {
		return live
	}
	return fp.MinU64(live, twap)
}

// ExportTokenJSON serializes supply, debt cap, and pause status for RPC/SDK clients.
func ExportTokenJSON() string {
	var b strings.Builder
	b.WriteString(`{"total_supply":`)
	b.WriteString(strconv.FormatInt(Token.TotalSupply(), 10))
	b.WriteString(`,"global_debt_cap":`)
	b.WriteString(strconv.FormatUint(globalDebtCap, 10))
	b.WriteString(`,"mint_paused":`)
	b.WriteString(strconv.FormatBool(mintPaused))
	b.WriteByte('}')
	return b.String()
}

// Render shows a GnoWeb overview, or `balance/<addr>`.
func Render(path string) string {
	if strings.HasPrefix(path, "balance/") {
		owner := address(strings.TrimPrefix(path, "balance/"))
		return strconv.FormatInt(Token.BalanceOf(owner), 10)
	}
	var b strings.Builder
	b.WriteString("# Astro USD (aUSD)\n\n")
	b.WriteString(Token.RenderHome())
	b.WriteString("\n- **grc20reg key:** `" + RegistryKey + "`\n")
	b.WriteString("- **Global debt cap:** " + formatAusd(globalDebtCap) + " aUSD\n")
	b.WriteString("- **Mint paused:** " + strconv.FormatBool(mintPaused) + "\n")
	b.WriteString("- **Admin:** `" + admin.String() + "`\n")
	b.WriteString("- **Guardian:** `" + guardian.String() + "`\n")
	b.WriteString("- **Minters:**")
	if minters.Size() == 0 {
		b.WriteString(" _none_\n")
	} else {
		b.WriteString("\n")
		minters.Iterate("", "", func(k string, _ any) bool {
			b.WriteString("  - `" + k + "`\n")
			return false
		})
	}
	return b.String()
}

func formatAusd(v uint64) string {
	s := strconv.FormatUint(v, 10)
	for len(s) < 7 {
		s = "0" + s
	}
	return s[:len(s)-6] + "." + s[len(s)-6:]
}

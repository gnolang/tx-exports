// Package wrapped_claim distributes MintMark vouchers to addresses that have
// signed the Realm Wrapped Season 1 yearbook on chain.
//
// Each address may claim at most once across the lifetime of the realm.
// Claimed addresses are stored independently of Realm Wrapped, so calling
// Unsign and signing again never unlocks a second voucher. Total claims are
// bounded by maxClaims, and the realm mints vouchers directly from its own
// GNOT budget via mintmark/v2 (MintWithBanker or CoFundMintWithBanker).
package wrapped_claim

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/mintmark/v2"
	"gno.land/r/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/wrapped/v1"
)

const (
	pkgPath     = "gno.land/r/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/wrapped_claim/v1"
	wrappedPath = "gno.land/r/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/wrapped/v1"
	mintmarkURL = "/r/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/mintmark/v2"

	// SeasonID is fixed to Season 1 so the open demo season can never satisfy
	// the claim gate.
	SeasonID = "s1"

	nativeDenom = "ugnot"

	// operator alone can configure the campaign, pause claims, and withdraw
	// unused GNOT. It is written here rather than taken from the deployer.
	operator address = "g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2"

	EventCampaignConfigured = "MintMarkWrappedClaimConfigured"
	EventBudgetFunded       = "MintMarkWrappedClaimFunded"
	EventBudgetWithdrawn    = "MintMarkWrappedClaimWithdrawn"
	EventVoucherClaimed     = "MintMarkWrappedVoucherClaimed"
)

var (
	symbol        string
	unitsPerClaim int64
	maxClaims     int64
	coFunded      bool
	paused        bool
	claimedCount  int64
	claimed       avl.Tree // address string -> persona string at claim time

	// personaOf reads the live Realm Wrapped Season 1 yearbook. Kept as an
	// unexported func var only so same-package unit tests can model s1 sign/unsign
	// transitions (gno test initializes imported wrapped/v1 with an empty admin).
	personaOf = defaultPersonaOf
)

func defaultPersonaOf(addr address) string {
	return wrapped.PersonaOf(SeasonID, addr)
}

// Configure sets the MintMark series, voucher units per claim, total claim cap,
// and whether the series is co-funded (ModeCoFunded) or standard (ModeExpiring
// or ModeDemurrage). Once claims have started, the series and mode stay fixed
// and maxClaims cannot drop below the number already claimed.
func Configure(cur realm, sym string, units, claimCap int64, isCoFunded bool) {
	assertCurrent(cur)
	assertNoCoins()
	assertOperator(cur)

	if !mintmark.HasSeries(sym) {
		panic("unknown series: " + sym)
	}
	if units <= 0 {
		panic("unitsPerClaim must be positive")
	}
	if claimCap <= 0 {
		panic("maxClaims must be positive")
	}
	if claimCap < claimedCount {
		panic("maxClaims cannot be below already claimed count")
	}
	if claimedCount > 0 && (sym != symbol || isCoFunded != coFunded) {
		panic("cannot change series after claims have started")
	}

	symbol = sym
	unitsPerClaim = units
	maxClaims = claimCap
	coFunded = isCoFunded

	chain.Emit(
		EventCampaignConfigured,
		"season", SeasonID,
		"symbol", symbol,
		"units_per_claim", itoa(unitsPerClaim),
		"max_claims", itoa(maxClaims),
		"co_funded", strconv.FormatBool(coFunded),
	)
}

// SetPaused pauses or resumes claims without clearing any claimed record.
func SetPaused(cur realm, p bool) {
	assertCurrent(cur)
	assertNoCoins()
	assertOperator(cur)
	paused = p
}

// Fund accepts ugnot attached to a direct wallet call to back future voucher
// claims. It returns the realm's updated ugnot balance.
func Fund(cur realm) int64 {
	assertCurrent(cur)
	if !cur.Previous().IsUserCall() {
		panic("Fund must be called directly by an EOA")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != nativeDenom || sent[0].Amount <= 0 {
		panic("attach a positive ugnot amount")
	}
	bal := BudgetUgnot()
	chain.Emit(
		EventBudgetFunded,
		"sponsor", cur.Previous().Address().String(),
		"added", itoa(sent[0].Amount),
		"balance", itoa(bal),
	)
	return bal
}

// Withdraw returns unused ugnot from this realm's budget to the operator.
// Vouchers already minted are backed in mintmark/v2 vaults and are unaffected.
func Withdraw(cur realm, amount int64) int64 {
	assertCurrent(cur)
	assertNoCoins()
	assertOperator(cur)

	bal := BudgetUgnot()
	if amount <= 0 || amount > bal {
		panic("amount must be between 1 and realm ugnot balance")
	}
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	rb.SendCoins(cur.Address(), operator, chain.NewCoins(chain.NewCoin(nativeDenom, amount)))

	remaining := bal - amount
	chain.Emit(
		EventBudgetWithdrawn,
		"operator", operator.String(),
		"amount", itoa(amount),
		"balance", itoa(remaining),
	)
	return remaining
}

// Claim mints unitsPerClaim MintMark vouchers directly to a Season 1 Realm
// Wrapped signer. Each address can claim at most once, even if it later calls
// Unsign and signs Season 1 again.
func Claim(cur realm) int64 {
	assertCurrent(cur)
	assertNoCoins()
	if !cur.Previous().IsUserCall() {
		panic("Claim must be called directly by an EOA")
	}
	if symbol == "" {
		panic("claim campaign is not configured")
	}
	if paused {
		panic("claim campaign is paused")
	}

	caller := cur.Previous().Address()
	if claimed.Has(caller.String()) {
		panic("address has already claimed")
	}
	if claimedCount >= maxClaims {
		panic("claim cap reached")
	}

	persona := personaOf(caller)
	if persona == "" {
		panic("address has not signed Realm Wrapped " + SeasonID)
	}

	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if coFunded {
		if BudgetUgnot() <= 0 {
			panic("insufficient claim budget")
		}
		mintmark.CoFundMintWithBanker(cross(cur), rb, symbol, unitsPerClaim, caller)
	} else {
		need := mintmark.MintCost(symbol, unitsPerClaim)
		if BudgetUgnot() < need {
			panic("insufficient claim budget")
		}
		mintmark.MintWithBanker(cross(cur), rb, symbol, unitsPerClaim, caller)
	}

	claimed.Set(caller.String(), persona)
	claimedCount++

	chain.Emit(
		EventVoucherClaimed,
		"season", SeasonID,
		"claimant", caller.String(),
		"persona", persona,
		"symbol", symbol,
		"units", itoa(unitsPerClaim),
		"claim_number", itoa(claimedCount),
	)
	return unitsPerClaim
}

// Operator returns the only account that can configure, pause, or withdraw.
func Operator() address { return operator }

// RealmAddress returns this realm's package address that holds the ugnot budget.
func RealmAddress() address { return chain.PackageAddress(pkgPath) }

// Config returns the active campaign parameters.
func Config() (sym string, units int64, claimCap int64, isCoFunded bool, isPaused bool) {
	return symbol, unitsPerClaim, maxClaims, coFunded, paused
}

// ClaimedCount returns how many unique addresses have claimed so far.
func ClaimedCount() int64 { return claimedCount }

// RemainingClaims returns how many claims remain under maxClaims.
func RemainingClaims() int64 {
	if maxClaims <= claimedCount {
		return 0
	}
	return maxClaims - claimedCount
}

// HasClaimed reports whether addr has already claimed a voucher.
func HasClaimed(addr address) bool {
	if !addr.IsValid() {
		return false
	}
	return claimed.Has(addr.String())
}

// ClaimedPersona returns the Realm Wrapped persona recorded when addr claimed,
// or "" if addr has not claimed.
func ClaimedPersona(addr address) string {
	if !addr.IsValid() {
		return ""
	}
	v := claimed.Get(addr.String())
	if v == nil {
		return ""
	}
	return v.(string)
}

// Eligible reports whether addr currently satisfies the Realm Wrapped Season 1
// gate, has not already claimed, and the campaign is active with cap remaining.
func Eligible(addr address) bool {
	if symbol == "" || paused || claimedCount >= maxClaims || !addr.IsValid() {
		return false
	}
	if claimed.Has(addr.String()) {
		return false
	}
	return personaOf(addr) != ""
}

// BudgetUgnot returns the ugnot currently held by this realm to back claims.
func BudgetUgnot() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(pkgPath), nativeDenom)
}

func assertCurrent(cur realm) {
	if !cur.IsCurrent() {
		panic("realm handle is not current")
	}
}

func assertOperator(cur realm) {
	if cur.Previous().Address() != operator {
		panic("only the operator can do this")
	}
}

func assertNoCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic("this function takes no coins")
	}
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

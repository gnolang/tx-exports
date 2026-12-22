package mintmark

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"

	"gno.land/p/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/banknote/v2"
	"gno.land/p/nt/avl/v0"
)

// CreateSeries registers a new 100%-backed native banknote series with its own
// isolated cur.Sub("s/" + symbol) reserve vault. For ModeCoFunded, optional
// initial match-pool ugnot may be attached via -send.
func CreateSeries(
	cur realm,
	symbol string,
	title string,
	mode uint8,
	backingPerUnit int64,
	expiryBlocks int64,
	floorBps int64,
	matchBps int64,
	maxSupply int64,
	merchantOnly bool,
	commonsAddr address,
) string {
	assertCurrent(cur)

	if seriesBySymbol.Has(symbol) {
		panic("series already exists: " + symbol)
	}
	if expiryBlocks < 0 {
		panic("expiry blocks must be non-negative")
	}

	now := runtime.ChainHeight()
	expiryHeight := int64(0)
	if expiryBlocks > 0 {
		expiryHeight = now + expiryBlocks
	}

	spec := banknote.Spec{
		Symbol:         symbol,
		Title:          title,
		Mode:           banknote.Mode(mode),
		BackingPerUnit: backingPerUnit,
		StartHeight:    now,
		ExpiryHeight:   expiryHeight,
		FloorBps:       floorBps,
		MatchBps:       matchBps,
		MerchantOnly:   merchantOnly,
		MaxSupply:      maxSupply,
	}
	if err := spec.Validate(); err != nil {
		panic("invalid series spec: " + err.Error())
	}

	issuer := cur.Previous().Address()
	if commonsAddr == "" {
		if spec.Mode == banknote.ModeDemurrage {
			panic("demurrage series need an explicit commons address")
		}
		commonsAddr = issuer
	}
	if !commonsAddr.IsValid() {
		panic("invalid commons address")
	}

	// Optional initial match-pool funding is accepted only on direct EOA calls
	// for ModeCoFunded series.
	var initialPool int64
	if cur.Previous().IsUserCall() {
		initialPool = assertOriginUgnot(true)
		if initialPool > 0 && spec.Mode != banknote.ModeCoFunded {
			panic("initial ugnot deposit is only accepted for cofunded series")
		}
	}

	sub := subVault(cur, symbol)
	subAddr := sub.Address()
	if initialPool > 0 {
		moveOriginUgnotToSub(cur, subAddr, initialPool)
	}

	s := &Series{
		Spec:        spec,
		Issuer:      issuer,
		SubAddr:     subAddr,
		CommonsAddr: commonsAddr,
		MatchPool:   initialPool,
		Merchants:   avl.NewTree(),
	}
	seriesBySymbol.Set(symbol, s)
	seriesOrder = append(seriesOrder, symbol)

	recordActivity("create", symbol, issuer, 0, initialPool, now)
	chain.Emit(
		EventSeriesCreated,
		"symbol", symbol,
		"mode", spec.Mode.String(),
		"issuer", issuer.String(),
		"vault", subAddr.String(),
		"match_pool", strconv.FormatInt(initialPool, 10),
	)
	return chain.CoinDenom(cur.PkgPath(), symbol)
}

// AddMerchant allowlists a merchant realm for RedeemWithBanker settlement and
// fixes where its sales are paid. The merchant realm cannot choose or change
// the payout address; only the series issuer can.
func AddMerchant(cur realm, symbol string, merchantAddr address, payoutAddr address) {
	assertCurrent(cur)
	assertNoOriginSend()
	s := getSeries(symbol)
	if cur.Previous().Address() != s.Issuer {
		panic("only series issuer can add merchants")
	}
	if !merchantAddr.IsValid() {
		panic("invalid merchant address")
	}
	if !payoutAddr.IsValid() {
		panic("invalid payout address")
	}
	s.Merchants.Set(merchantAddr.String(), payoutAddr)
	chain.Emit(EventMerchantAdded, "symbol", symbol, "merchant", merchantAddr.String(), "payout", payoutAddr.String())
}

// RemoveMerchant revokes a merchant realm address from the series allowlist.
func RemoveMerchant(cur realm, symbol string, merchantAddr address) {
	assertCurrent(cur)
	assertNoOriginSend()
	s := getSeries(symbol)
	if cur.Previous().Address() != s.Issuer {
		panic("only series issuer can remove merchants")
	}
	s.Merchants.Remove(merchantAddr.String())
	chain.Emit(EventMerchantRemoved, "symbol", symbol, "merchant", merchantAddr.String())
}

// TopUpMatchPool deposits sponsor ugnot into a ModeCoFunded series' isolated vault.
func TopUpMatchPool(cur realm, symbol string) int64 {
	assertDirectEOA(cur)
	s := getSeries(symbol)
	if s.Spec.Mode != banknote.ModeCoFunded {
		panic("match pool top-up is only valid for cofunded series")
	}
	if s.Reclaimed {
		panic("series has already been reclaimed")
	}
	now := runtime.ChainHeight()
	if s.Spec.IsExpired(now) {
		panic("series has expired")
	}
	sent := assertOriginUgnot(false)
	moveOriginUgnotToSub(cur, s.SubAddr, sent)
	s.MatchPool += sent

	recordActivity("topup", symbol, cur.Previous().Address(), 0, sent, now)
	chain.Emit(
		EventMatchPoolTopUp,
		"symbol", symbol,
		"sponsor", cur.Previous().Address().String(),
		"added", strconv.FormatInt(sent, 10),
		"pool", strconv.FormatInt(s.MatchPool, 10),
	)
	return s.MatchPool
}

// WithdrawMatchPool lets the issuer take back sponsor ugnot that has not been
// used to match any mint yet. The pool backs no notes, so holders are not
// affected; without this a perpetual co-funded series would lock its pool forever.
func WithdrawMatchPool(cur realm, symbol string, amount int64) int64 {
	assertCurrent(cur)
	assertNoOriginSend()
	s := getSeries(symbol)
	if cur.Previous().Address() != s.Issuer {
		panic("only series issuer can withdraw the match pool")
	}
	if s.Spec.Mode != banknote.ModeCoFunded {
		panic("match pool withdrawal is only valid for cofunded series")
	}
	if amount <= 0 || amount > s.MatchPool {
		panic("amount must be between 1 and the unused match pool")
	}
	s.MatchPool -= amount
	payFromSub(cur, symbol, s.Issuer, amount)

	now := runtime.ChainHeight()
	recordActivity("withdraw", symbol, s.Issuer, 0, amount, now)
	chain.Emit(
		EventMatchPoolTopUp,
		"symbol", symbol,
		"sponsor", s.Issuer.String(),
		"added", "-"+strconv.FormatInt(amount, 10),
		"pool", strconv.FormatInt(s.MatchPool, 10),
	)
	return s.MatchPool
}

// TopUpMatchPoolWithBanker allows a DAO or sponsor realm to fund a ModeCoFunded
// match pool programmatically using a canonical banker capability.
func TopUpMatchPoolWithBanker(cur realm, b banker.Banker, symbol string, amount int64) int64 {
	assertCurrent(cur)
	if !banker.IsCanonical(b) {
		panic("non-canonical banker")
	}
	if cur.Previous().IsUserCall() {
		panic("TopUpMatchPoolWithBanker must be called by a realm")
	}
	if amount <= 0 {
		panic("ugnot payment must be positive")
	}
	s := getSeries(symbol)
	if s.Spec.Mode != banknote.ModeCoFunded {
		panic("match pool top-up is only valid for cofunded series")
	}
	if s.Reclaimed {
		panic("series has already been reclaimed")
	}
	now := runtime.ChainHeight()
	if s.Spec.IsExpired(now) {
		panic("series has expired")
	}
	sponsor := cur.Previous().Address()
	b.SendCoins(sponsor, s.SubAddr, chain.NewCoins(chain.NewCoin(nativeDenom, amount)))
	s.MatchPool += amount

	recordActivity("topup", symbol, sponsor, 0, amount, now)
	chain.Emit(
		EventMatchPoolTopUp,
		"symbol", symbol,
		"sponsor", sponsor.String(),
		"added", strconv.FormatInt(amount, 10),
		"pool", strconv.FormatInt(s.MatchPool, 10),
	)
	return s.MatchPool
}

// MintWithBanker allows a DAO treasury or realm to lock ugnot into the series'
// isolated sub-realm vault and issue native banknotes to recipient.
func MintWithBanker(cur realm, b banker.Banker, symbol string, units int64, recipient address) int64 {
	assertCurrent(cur)
	if !banker.IsCanonical(b) {
		panic("non-canonical banker")
	}
	if cur.Previous().IsUserCall() {
		panic("MintWithBanker must be called by a realm")
	}
	if units <= 0 {
		panic("units must be positive")
	}
	s := getSeries(symbol)
	if s.Spec.Mode == banknote.ModeCoFunded {
		panic("use CoFundMintWithBanker for cofunded series")
	}
	if s.Reclaimed {
		panic("series has already been reclaimed")
	}
	now := runtime.ChainHeight()
	if s.Spec.IsExpired(now) {
		panic("series has expired")
	}
	if !recipient.IsValid() {
		panic("invalid recipient address")
	}

	ro := banker.NewReadonlyBanker()
	denom := chain.CoinDenom(cur.PkgPath(), symbol)
	liveSupply := ro.TotalCoin(denom)
	if units > s.Spec.MaxSupply-liveSupply {
		panic("max supply exceeded")
	}

	backing, err := banknote.MintCost(s.Spec, units, now)
	if err != nil {
		panic(err.Error())
	}
	callerRealm := cur.Previous().Address()
	b.SendCoins(callerRealm, s.SubAddr, chain.NewCoins(chain.NewCoin(nativeDenom, backing)))
	issueNotes(cur, recipient, symbol, units)
	s.TotalMinted += units
	sweepCommons(cur, s, now)

	recordActivity("mint", symbol, recipient, units, backing, now)
	chain.Emit(
		EventNotesMinted,
		"symbol", symbol,
		"recipient", recipient.String(),
		"units", strconv.FormatInt(units, 10),
		"backing", strconv.FormatInt(backing, 10),
	)
	return units
}

// CoFundMintWithBanker allows a realm to pay the user share via a canonical
// banker, matching from the series sponsor pool to mint 100%-backed notes.
func CoFundMintWithBanker(cur realm, b banker.Banker, symbol string, units int64, recipient address) int64 {
	assertCurrent(cur)
	if !banker.IsCanonical(b) {
		panic("non-canonical banker")
	}
	if cur.Previous().IsUserCall() {
		panic("CoFundMintWithBanker must be called by a realm")
	}
	if units <= 0 {
		panic("units must be positive")
	}
	s := getSeries(symbol)
	if s.Spec.Mode != banknote.ModeCoFunded {
		panic("CoFundMintWithBanker is only valid for cofunded series")
	}
	if s.Reclaimed {
		panic("series has already been reclaimed")
	}
	now := runtime.ChainHeight()
	if s.Spec.IsExpired(now) {
		panic("series has expired")
	}
	if !recipient.IsValid() {
		panic("invalid recipient address")
	}

	ro := banker.NewReadonlyBanker()
	denom := chain.CoinDenom(cur.PkgPath(), symbol)
	liveSupply := ro.TotalCoin(denom)
	if units > s.Spec.MaxSupply-liveSupply {
		panic("max supply exceeded")
	}

	userCost, sponsorMatch, grossBacking, err := banknote.CoFundSplit(s.Spec, units)
	if err != nil {
		panic(err.Error())
	}
	if s.MatchPool < sponsorMatch {
		panic("insufficient sponsor match pool")
	}

	callerRealm := cur.Previous().Address()
	b.SendCoins(callerRealm, s.SubAddr, chain.NewCoins(chain.NewCoin(nativeDenom, userCost)))
	s.MatchPool -= sponsorMatch
	issueNotes(cur, recipient, symbol, units)
	s.TotalMinted += units

	recordActivity("cofund", symbol, recipient, units, grossBacking, now)
	chain.Emit(
		EventNotesCoFunded,
		"symbol", symbol,
		"recipient", recipient.String(),
		"units", strconv.FormatInt(units, 10),
		"user_paid", strconv.FormatInt(userCost, 10),
		"sponsor_match", strconv.FormatInt(sponsorMatch, 10),
	)
	return units
}

// Mint locks ugnot in the series' isolated cur.Sub("s/"+symbol) vault and
// issues units of the native note to recipient (the caller if empty).
//
// The price is the notes' value right now (banknote.MintCost): face value for
// expiring series, the decayed value for demurrage series. Attach at least
// that much ugnot; any change is sent back in the same transaction.
func Mint(cur realm, symbol string, recipient address, units int64) int64 {
	assertDirectEOA(cur)
	s := getSeries(symbol)
	if s.Spec.Mode == banknote.ModeCoFunded {
		panic("use CoFundMint for cofunded series")
	}
	if s.Reclaimed {
		panic("series has already been reclaimed")
	}
	if units <= 0 {
		panic("units must be positive")
	}
	now := runtime.ChainHeight()
	if s.Spec.IsExpired(now) {
		panic("series has expired")
	}

	caller := cur.Previous().Address()
	if recipient == "" {
		recipient = caller
	}
	if !recipient.IsValid() {
		panic("invalid recipient address")
	}

	cost, err := banknote.MintCost(s.Spec, units, now)
	if err != nil {
		panic(err.Error())
	}
	sent := assertOriginUgnot(false)
	if sent < cost {
		panic("not enough ugnot attached: need " + strconv.FormatInt(cost, 10))
	}

	ro := banker.NewReadonlyBanker()
	denom := chain.CoinDenom(cur.PkgPath(), symbol)
	liveSupply := ro.TotalCoin(denom)
	if units > s.Spec.MaxSupply-liveSupply {
		panic("max supply exceeded")
	}

	moveOriginUgnotToSub(cur, s.SubAddr, cost)
	if change := sent - cost; change > 0 {
		refundOriginUgnot(cur, caller, change)
	}
	issueNotes(cur, recipient, symbol, units)
	s.TotalMinted += units
	sweepCommons(cur, s, now)

	recordActivity("mint", symbol, recipient, units, cost, now)
	chain.Emit(
		EventNotesMinted,
		"symbol", symbol,
		"recipient", recipient.String(),
		"units", strconv.FormatInt(units, 10),
		"backing", strconv.FormatInt(cost, 10),
		"refund", strconv.FormatInt(sent-cost, 10),
	)
	return units
}

// CoFundMint pairs a user's partial ugnot deposit with the series sponsor match
// pool to mint 100%-backed MerchantOnly native banknotes.
func CoFundMint(cur realm, symbol string, recipient address) int64 {
	assertDirectEOA(cur)
	s := getSeries(symbol)
	if s.Spec.Mode != banknote.ModeCoFunded {
		panic("CoFundMint is only valid for cofunded series")
	}
	if s.Reclaimed {
		panic("series has already been reclaimed")
	}
	now := runtime.ChainHeight()
	if s.Spec.IsExpired(now) {
		panic("series has expired")
	}

	caller := cur.Previous().Address()
	if recipient == "" {
		recipient = caller
	}
	if !recipient.IsValid() {
		panic("invalid recipient address")
	}

	sent := assertOriginUgnot(false)
	units, sponsorMatch, grossBacking, err := banknote.CoFundUnitsForPayment(s.Spec, sent)
	if err != nil {
		panic(err.Error())
	}
	if s.MatchPool < sponsorMatch {
		panic("insufficient sponsor match pool")
	}

	ro := banker.NewReadonlyBanker()
	denom := chain.CoinDenom(cur.PkgPath(), symbol)
	liveSupply := ro.TotalCoin(denom)
	if units > s.Spec.MaxSupply-liveSupply {
		panic("max supply exceeded")
	}

	moveOriginUgnotToSub(cur, s.SubAddr, sent)
	s.MatchPool -= sponsorMatch
	issueNotes(cur, recipient, symbol, units)
	s.TotalMinted += units

	recordActivity("cofund", symbol, recipient, units, grossBacking, now)
	chain.Emit(
		EventNotesCoFunded,
		"symbol", symbol,
		"recipient", recipient.String(),
		"units", strconv.FormatInt(units, 10),
		"user_paid", strconv.FormatInt(sent, 10),
		"sponsor_match", strconv.FormatInt(sponsorMatch, 10),
	)
	return units
}

// Redeem allows an EOA to redeem non-MerchantOnly native banknotes directly
// in a single transaction. Notes are burned from cur.Address() upon receipt,
// and ugnot is disbursed from the series' isolated sub-realm vault.
func Redeem(cur realm, symbol string) int64 {
	assertDirectEOA(cur)
	s := getSeries(symbol)
	if s.Spec.MerchantOnly {
		panic("series is merchant-only; redeem via allowlisted kiosk")
	}
	if s.Reclaimed {
		panic("series has already been reclaimed")
	}

	denom := chain.CoinDenom(cur.PkgPath(), symbol)
	units := assertOriginNote(denom)
	now := runtime.ChainHeight()
	q, err := banknote.Quote(s.Spec, units, now)
	if err != nil {
		panic(err.Error())
	}
	if q.Expired {
		panic("series has expired")
	}

	// Non-custodial burn-only: burn only what the caller explicitly sent to cur.Address().
	burnHeldNotes(cur, symbol, units)

	caller := cur.Previous().Address()
	payFromSub(cur, symbol, caller, q.HolderPayout)
	s.TotalRedeemed += units
	commons := sweepCommons(cur, s, now)

	recordActivity("redeem", symbol, caller, units, q.HolderPayout, now)
	chain.Emit(
		EventNotesRedeemed,
		"symbol", symbol,
		"holder", caller.String(),
		"units", strconv.FormatInt(units, 10),
		"payout", strconv.FormatInt(q.HolderPayout, 10),
		"commons", strconv.FormatInt(commons, 10),
		"rate_bps", strconv.FormatInt(q.RateBps, 10),
	)
	return q.HolderPayout
}

// RedeemWithBanker settles notes a merchant realm received from a customer in
// the same transaction. The merchant realm creates a non-persistable
// BankerTypeOriginSend banker and passes it here; MintMark pulls exactly units
// notes from the merchant realm, burns them, and pays their current value to
// the payout address the issuer bound to that merchant in AddMerchant.
//
// Every series requires the calling realm to be allowlisted, so a merchant
// realm can never redirect payouts to itself or anyone else.
func RedeemWithBanker(cur realm, ob banker.Banker, symbol string, units int64) int64 {
	assertCurrent(cur)
	if !banker.IsCanonical(ob) {
		panic("non-canonical banker")
	}
	if cur.Previous().IsUserCall() {
		panic("RedeemWithBanker must be called by a realm")
	}
	if units <= 0 {
		panic("units must be positive")
	}

	s := getSeries(symbol)
	if s.Reclaimed {
		panic("series has already been reclaimed")
	}

	callerRealm := cur.Previous().Address()
	pv := s.Merchants.Get(callerRealm.String())
	if pv == nil {
		panic("caller realm is not an allowlisted merchant")
	}
	payoutTo := pv.(address)

	now := runtime.ChainHeight()
	q, err := banknote.Quote(s.Spec, units, now)
	if err != nil {
		panic(err.Error())
	}
	if q.Expired {
		panic("series has expired")
	}

	denom := chain.CoinDenom(cur.PkgPath(), symbol)
	ob.SendCoins(callerRealm, cur.Address(), chain.NewCoins(chain.NewCoin(denom, units)))
	burnHeldNotes(cur, symbol, units)

	payFromSub(cur, symbol, payoutTo, q.HolderPayout)
	s.TotalRedeemed += units
	s.TotalKioskSettled += q.HolderPayout
	commons := sweepCommons(cur, s, now)

	recordActivity("settle", symbol, payoutTo, units, q.HolderPayout, now)
	chain.Emit(
		EventMerchantSettled,
		"symbol", symbol,
		"merchant_realm", callerRealm.String(),
		"payout_to", payoutTo.String(),
		"units", strconv.FormatInt(units, 10),
		"payout", strconv.FormatInt(q.HolderPayout, 10),
		"commons", strconv.FormatInt(commons, 10),
	)
	return q.HolderPayout
}

// SweepCommons moves decay that has accrued since the last touch from a
// demurrage vault to the series commons address. Anyone may call it; it takes
// no coins and cannot pay anyone but the commons. Mint and redeem call it too.
func SweepCommons(cur realm, symbol string) int64 {
	assertCurrent(cur)
	assertNoOriginSend()
	s := getSeries(symbol)
	if s.Spec.Mode != banknote.ModeDemurrage {
		panic("only demurrage series accrue commons")
	}
	now := runtime.ChainHeight()
	paid := sweepCommons(cur, s, now)
	if paid > 0 {
		recordActivity("sweep", symbol, s.CommonsAddr, 0, paid, now)
	}
	return paid
}

// ReclaimExpired settles an expired expiring or co-funded vault once
// height >= ExpiryHeight, returning remaining backing and any unused match pool
// (plus stray donations) to the issuer. Demurrage series never close and are
// refused here so holders can always redeem the floor.
func ReclaimExpired(cur realm, symbol string) int64 {
	assertCurrent(cur)
	assertNoOriginSend()
	s := getSeries(symbol)
	if cur.Previous().Address() != s.Issuer {
		panic("only series issuer can reclaim expired backing")
	}
	if s.Spec.ExpiryHeight == 0 {
		panic("series has no expiry height")
	}
	if s.Spec.Mode == banknote.ModeDemurrage {
		panic("demurrage series never close; holders can always redeem the floor")
	}
	now := runtime.ChainHeight()
	if !s.Spec.IsExpired(now) {
		panic("series has not expired yet")
	}
	if s.Reclaimed {
		panic("series has already been reclaimed")
	}

	ro := banker.NewReadonlyBanker()
	denom := chain.CoinDenom(cur.PkgPath(), symbol)
	actualVault := ro.GetCoin(s.SubAddr, nativeDenom)
	remainingSupply := ro.TotalCoin(denom)

	split, err := banknote.ReclaimSplit(s.Spec, remainingSupply, 0, s.MatchPool, actualVault)
	if err != nil {
		panic(err.Error())
	}

	s.Reclaimed = true
	s.MatchPool = 0
	s.ReclaimedUgnot = split.IssuerPayout

	if split.CommonsPayout > 0 {
		payFromSub(cur, symbol, s.CommonsAddr, split.CommonsPayout)
		s.TotalCommonsPaid += split.CommonsPayout
	}
	if split.IssuerPayout > 0 {
		payFromSub(cur, symbol, s.Issuer, split.IssuerPayout)
	}

	recordActivity("reclaim", symbol, s.Issuer, remainingSupply, split.IssuerPayout, now)
	chain.Emit(
		EventExpiredReclaimed,
		"symbol", symbol,
		"issuer", s.Issuer.String(),
		"issuer_payout", strconv.FormatInt(split.IssuerPayout, 10),
		"commons_payout", strconv.FormatInt(split.CommonsPayout, 10),
		"excess_donation", strconv.FormatInt(split.ExcessDonation, 10),
	)
	return split.IssuerPayout
}

// Quote is a read-only helper returning exact integer redemption values at the
// current block height.
func Quote(symbol string, units int64) (holderOut, commonsOut, rateBps int64, expired bool) {
	s := getSeries(symbol)
	q, err := banknote.Quote(s.Spec, units, runtime.ChainHeight())
	if err != nil {
		panic(err.Error())
	}
	return q.HolderPayout, q.CommonsShare, q.RateBps, q.Expired
}

// MintCost returns the ugnot needed right now to Mint units of symbol.
func MintCost(symbol string, units int64) int64 {
	s := getSeries(symbol)
	cost, err := banknote.MintCost(s.Spec, units, runtime.ChainHeight())
	if err != nil {
		panic(err.Error())
	}
	return cost
}

// MerchantPayout returns the payout address bound to merchantRealm for symbol,
// or an empty address if the realm is not allowlisted.
func MerchantPayout(symbol string, merchantRealm address) address {
	s := getSeries(symbol)
	v := s.Merchants.Get(merchantRealm.String())
	if v == nil {
		return ""
	}
	return v.(address)
}

// SeriesDenom returns the fully-qualified native consensus denom for symbol.
func SeriesDenom(symbol string) string {
	_ = getSeries(symbol)
	return chain.CoinDenom(realmPkgPath, symbol)
}

// SeriesSubAddr returns the isolated cur.Sub("s/"+symbol) vault address.
func SeriesSubAddr(symbol string) address {
	return getSeries(symbol).SubAddr
}

// IsMerchant reports whether addr is an allowlisted merchant realm for symbol.
func IsMerchant(symbol string, addr address) bool {
	s := getSeries(symbol)
	return s.Merchants.Has(addr.String())
}

// HasSeries reports whether symbol is registered.
func HasSeries(symbol string) bool {
	return seriesBySymbol.Has(symbol)
}

// SeriesCount returns the number of registered banknote series.
func SeriesCount() int {
	return len(seriesOrder)
}

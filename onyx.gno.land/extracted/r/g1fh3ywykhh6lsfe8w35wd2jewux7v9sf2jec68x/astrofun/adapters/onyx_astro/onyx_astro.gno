// Package onyx_astro implements the canonical Onyx Testnet (`onyx-1`) adapters
// for the 5 Astro core modules: Astro Stable (aUSD), Astro Lock, Astro Oracle,
// Astro Perpetual, and Astro Lending, conforming strictly to p/astrofun/astroiface.
package onyx_astro

import (
	"chain"
	"chain/runtime"
	"errors"
	"math/overflow"
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/astroiface"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/registry"
)

const (
	MaxFaucetMint int64 = 100_000_000_000 // 100,000 aUSD per testnet faucet call
)

type oracleFeedState struct {
	TokenKey   string
	QuoteKey   string
	PoolPath   string
	PriceE12   int64
	SpotE12    int64
	QuoteDepth int64
	ObsCount   int64
	FirstH     int64
	LastH      int64
}

type perpMarketState struct {
	ID         string
	Cfg        astroiface.MicroPerpConfig
	ReduceOnly bool
	Reason     string
	OpenInt    int64
}

type perpPosState struct {
	ID         string
	PerpID     string
	Owner      address
	Side       string
	MarginAUSD int64
	Leverage   int64
	SizeQuote  int64
	Closed     bool
}

type lendingMarketState struct {
	ID             string
	Cfg            astroiface.IsolatedLendingConfig
	TotalDebtQuote int64
}

var (
	inited bool

	// Astro Stable (aUSD) ledger
	ausdTotalSupply int64
	ausdBalances    avl.Tree // addr -> int64
	ausdAllowances  avl.Tree // owner|spender -> int64

	// Astro Lock storage
	lockSeq       int64
	locks         avl.Tree // lockID -> astroiface.LockInfo
	lockedByToken avl.Tree // tokenKey -> int64

	// Astro Oracle storage
	oracleFeeds avl.Tree // tokenKey|quoteKey -> *oracleFeedState

	// Astro Perpetual storage
	perpSeq      int64
	perpPosSeq   int64
	perpByToken  avl.Tree // tokenKey -> *perpMarketState
	perpByID     avl.Tree // perpID -> *perpMarketState
	perpPositions avl.Tree // posID -> *perpPosState

	// Astro Lending storage
	lendingSeq    int64
	lendingByTok  avl.Tree // collateralTokenKey -> *lendingMarketState
)

func Init(cur realm) {
	if inited {
		panic("onyx_astro: already initialized")
	}
	if !cur.Previous().IsUserCall() || !registry.IsAdmin(cur.Previous().Address()) {
		panic("onyx_astro: admin EOA only")
	}
	ausdTotalSupply = 0
	ausdBalances = avl.Tree{}
	ausdAllowances = avl.Tree{}
	lockSeq = 0
	locks = avl.Tree{}
	lockedByToken = avl.Tree{}
	oracleFeeds = avl.Tree{}
	perpSeq = 0
	perpPosSeq = 0
	perpByToken = avl.Tree{}
	perpByID = avl.Tree{}
	perpPositions = avl.Tree{}
	lendingSeq = 0
	lendingByTok = avl.Tree{}
	inited = true
	chain.Emit("OnyxAstroInit", "admin", cur.Previous().Address().String())
}

func requireInit() {
	if !inited {
		panic("onyx_astro: call Init first")
	}
}

func requireAdmin(cur realm) {
	requireInit()
	if !cur.Previous().IsUserCall() || !registry.IsAdmin(cur.Previous().Address()) {
		panic("onyx_astro: admin EOA only")
	}
}

// ── Astro Stable (aUSD) ────────────────────────────────────────────────────

func getAUSD(owner address) int64 {
	v, ok := ausdBalances.Get(owner.String())
	if !ok {
		return 0
	}
	n, _ := v.(int64)
	return n
}

func allowKey(owner, spender address) string {
	return owner.String() + "|" + spender.String()
}

func AllowanceAUSD(owner, spender address) int64 {
	if !inited {
		return 0
	}
	v, ok := ausdAllowances.Get(allowKey(owner, spender))
	if !ok {
		return 0
	}
	n, _ := v.(int64)
	return n
}

func BalanceOfAUSD(owner address) int64 {
	if !inited {
		return 0
	}
	return getAUSD(owner)
}

func TotalSupplyAUSD() int64 {
	if !inited {
		return 0
	}
	return ausdTotalSupply
}

// FaucetMint mints testnet aUSD (<= 100,000 aUSD per call) for EOA testing on Onyx.
func FaucetMint(cur realm, amount int64) {
	requireInit()
	if !cur.Previous().IsUserCall() {
		panic("onyx_astro: faucet EOA only")
	}
	if amount <= 0 || amount > MaxFaucetMint {
		panic("onyx_astro: invalid faucet amount")
	}
	to := cur.Previous().Address()
	nextSup, ok := overflow.Add64(ausdTotalSupply, amount)
	if !ok {
		panic("onyx_astro: aUSD supply overflow")
	}
	ausdTotalSupply = nextSup
	ausdBalances.Set(to.String(), getAUSD(to)+amount)
	chain.Emit("AUSDMint", "to", to.String(), "amount", strconv.FormatInt(amount, 10))
}

func ApproveAUSD(cur realm, spender address, amount int64) {
	requireInit()
	if !spender.IsValid() || amount < 0 {
		panic("onyx_astro: invalid approve")
	}
	owner := cur.Previous().Address()
	ausdAllowances.Set(allowKey(owner, spender), amount)
	chain.Emit("AUSDApprove", "owner", owner.String(), "spender", spender.String(), "amount", strconv.FormatInt(amount, 10))
}

func TransferAUSD(cur realm, to address, amount int64) {
	requireInit()
	from := cur.Previous().Address()
	transferAUSDBetween(from, to, amount)
}

func TransferFromAUSD(cur realm, from, to address, amount int64) {
	requireInit()
	spender := cur.Previous().Address()
	curAllow := AllowanceAUSD(from, spender)
	if curAllow < amount {
		panic("onyx_astro: insufficient aUSD allowance")
	}
	ausdAllowances.Set(allowKey(from, spender), curAllow-amount)
	transferAUSDBetween(from, to, amount)
}

func transferAUSDBetween(from, to address, amount int64) {
	if !from.IsValid() || !to.IsValid() || amount < 0 {
		panic("onyx_astro: invalid transfer")
	}
	if amount == 0 {
		return
	}
	fBal := getAUSD(from)
	if fBal < amount {
		panic("onyx_astro: insufficient aUSD balance")
	}
	tBal := getAUSD(to)
	ausdBalances.Set(from.String(), fBal-amount)
	ausdBalances.Set(to.String(), tBal+amount)
}

type ausdQuoteAdapter struct{}

func AUSDAdapter() astroiface.QuoteAsset {
	return &ausdQuoteAdapter{}
}

func (a *ausdQuoteAdapter) Key() string      { return "aUSD" }
func (a *ausdQuoteAdapter) Symbol() string   { return "aUSD" }
func (a *ausdQuoteAdapter) Decimals() int    { return 6 }
func (a *ausdQuoteAdapter) BalanceOf(owner address) int64 {
	return BalanceOfAUSD(owner)
}
func (a *ausdQuoteAdapter) Allowance(owner, spender address) int64 {
	return AllowanceAUSD(owner, spender)
}
func (a *ausdQuoteAdapter) Transfer(to address, amount int64, rlm realm) error {
	TransferAUSD(cross(rlm), to, amount)
	return nil
}
func (a *ausdQuoteAdapter) TransferFrom(from, to address, amount int64, rlm realm) error {
	TransferFromAUSD(cross(rlm), from, to, amount)
	return nil
}

// ── Astro Lock ─────────────────────────────────────────────────────────────

func addLockedByToken(tokenKey string, delta int64) {
	var cur int64
	if v, ok := lockedByToken.Get(tokenKey); ok {
		cur, _ = v.(int64)
	}
	next := cur + delta
	if next < 0 {
		next = 0
	}
	lockedByToken.Set(tokenKey, next)
}

func CreateTimeLock(cur realm, tokenKey string, beneficiary address, amount, unlockHeight int64, tag string) string {
	_ = cur
	requireInit()
	if tokenKey == "" || !beneficiary.IsValid() || amount <= 0 {
		panic("onyx_astro: invalid time lock args")
	}
	lockSeq++
	id := "alock_" + strconv.FormatInt(lockSeq, 10)
	info := astroiface.LockInfo{
		ID:           id,
		Kind:         astroiface.LockTime,
		TokenKey:     tokenKey,
		Beneficiary:  beneficiary,
		Amount:       amount,
		StartHeight:  runtime.ChainHeight(),
		UnlockHeight: unlockHeight,
	}
	locks.Set(id, info)
	addLockedByToken(tokenKey, amount)
	chain.Emit("AstroTimeLock", "id", id, "tokenKey", tokenKey, "tag", tag, "amount", strconv.FormatInt(amount, 10))
	return id
}

func CreateConditionalLock(cur realm, tokenKey string, beneficiary, controller address, amount, expireHeight int64) string {
	_ = cur
	requireInit()
	if tokenKey == "" || !beneficiary.IsValid() || !controller.IsValid() || amount <= 0 {
		panic("onyx_astro: invalid conditional lock args")
	}
	lockSeq++
	id := "acond_" + strconv.FormatInt(lockSeq, 10)
	info := astroiface.LockInfo{
		ID:           id,
		Kind:         astroiface.LockConditional,
		TokenKey:     tokenKey,
		Beneficiary:  beneficiary,
		Controller:   controller,
		Amount:       amount,
		StartHeight:  runtime.ChainHeight(),
		UnlockHeight: expireHeight,
	}
	locks.Set(id, info)
	addLockedByToken(tokenKey, amount)
	chain.Emit("AstroConditionalLock", "id", id, "tokenKey", tokenKey, "amount", strconv.FormatInt(amount, 10))
	return id
}

func ReleaseConditional(cur realm, lockID string, amount int64) {
	requireInit()
	v, ok := locks.Get(lockID)
	if !ok {
		panic("onyx_astro: unknown lockID")
	}
	info := v.(astroiface.LockInfo)
	if info.Kind != astroiface.LockConditional {
		panic("onyx_astro: not conditional lock")
	}
	if cur.Previous().Address() != info.Controller {
		panic("onyx_astro: caller is not lock controller")
	}
	if amount <= 0 || info.Released+info.Burned+amount > info.Amount {
		panic("onyx_astro: release exceeds custody")
	}
	info.Released += amount
	locks.Set(lockID, info)
	addLockedByToken(info.TokenKey, -amount)
	chain.Emit("AstroConditionalRelease", "id", lockID, "amount", strconv.FormatInt(amount, 10))
}

func BurnConditional(cur realm, lockID string, amount int64) {
	requireInit()
	v, ok := locks.Get(lockID)
	if !ok {
		panic("onyx_astro: unknown lockID")
	}
	info := v.(astroiface.LockInfo)
	if info.Kind != astroiface.LockConditional {
		panic("onyx_astro: not conditional lock")
	}
	if cur.Previous().Address() != info.Controller {
		panic("onyx_astro: caller is not lock controller")
	}
	if amount <= 0 || info.Released+info.Burned+amount > info.Amount {
		panic("onyx_astro: burn exceeds custody")
	}
	info.Burned += amount
	locks.Set(lockID, info)
	addLockedByToken(info.TokenKey, -amount)
	chain.Emit("AstroConditionalBurn", "id", lockID, "amount", strconv.FormatInt(amount, 10))
}

func GetLock(lockID string) (astroiface.LockInfo, bool) {
	if !inited {
		return astroiface.LockInfo{}, false
	}
	v, ok := locks.Get(lockID)
	if !ok {
		return astroiface.LockInfo{}, false
	}
	return v.(astroiface.LockInfo), true
}

func TotalLockedByToken(tokenKey string) int64 {
	if !inited {
		return 0
	}
	v, ok := lockedByToken.Get(tokenKey)
	if !ok {
		return 0
	}
	n, _ := v.(int64)
	return n
}

type astroLockAdapter struct{}

func LockAdapter() astroiface.AstroLock { return &astroLockAdapter{} }

func (l *astroLockAdapter) CreateTimeLock(tokenKey string, beneficiary address, amount, unlockHeight int64, tag string, rlm realm) (string, error) {
	return CreateTimeLock(cross(rlm), tokenKey, beneficiary, amount, unlockHeight, tag), nil
}
func (l *astroLockAdapter) CreateConditionalLock(tokenKey string, beneficiary, controller address, amount, expireHeight int64, rlm realm) (string, error) {
	return CreateConditionalLock(cross(rlm), tokenKey, beneficiary, controller, amount, expireHeight), nil
}
func (l *astroLockAdapter) ReleaseConditional(lockID string, amount int64, rlm realm) error {
	ReleaseConditional(cross(rlm), lockID, amount)
	return nil
}
func (l *astroLockAdapter) BurnConditional(lockID string, amount int64, rlm realm) error {
	BurnConditional(cross(rlm), lockID, amount)
	return nil
}
func (l *astroLockAdapter) GetLock(lockID string) (astroiface.LockInfo, bool) {
	return GetLock(lockID)
}
func (l *astroLockAdapter) TotalLockedByToken(tokenKey string) int64 {
	return TotalLockedByToken(tokenKey)
}

// ── Astro Oracle ───────────────────────────────────────────────────────────

func feedKey(tokenKey, quoteKey string) string {
	return tokenKey + "|" + quoteKey
}

func RegisterPoolFeed(cur realm, tokenKey, quoteKey, poolPath string) {
	_ = cur
	requireInit()
	k := feedKey(tokenKey, quoteKey)
	if oracleFeeds.Has(k) {
		return
	}
	h := runtime.ChainHeight()
	oracleFeeds.Set(k, &oracleFeedState{
		TokenKey: tokenKey,
		QuoteKey: quoteKey,
		PoolPath: poolPath,
		FirstH:   h,
		LastH:    h,
	})
}

func UpdateFeed(cur realm, tokenKey, quoteKey string, priceE12, spotE12, quoteDepth, addObs int64) {
	requireAdmin(cur)
	if priceE12 <= 0 || spotE12 <= 0 || quoteDepth <= 0 {
		panic("onyx_astro: invalid oracle metrics")
	}
	k := feedKey(tokenKey, quoteKey)
	var st *oracleFeedState
	if v, ok := oracleFeeds.Get(k); ok {
		st = v.(*oracleFeedState)
	} else {
		st = &oracleFeedState{TokenKey: tokenKey, QuoteKey: quoteKey, FirstH: runtime.ChainHeight()}
	}
	st.PriceE12 = priceE12
	st.SpotE12 = spotE12
	st.QuoteDepth = quoteDepth
	if addObs <= 0 {
		addObs = 1
	}
	st.ObsCount += addObs
	st.LastH = runtime.ChainHeight()
	oracleFeeds.Set(k, st)
	chain.Emit("OracleFeedUpdated", "tokenKey", tokenKey, "quoteKey", quoteKey)
}

func GetTWAP(tokenKey, quoteKey string, windowBlocks int64) (astroiface.OracleTWAP, bool) {
	_ = windowBlocks
	if !inited {
		return astroiface.OracleTWAP{}, false
	}
	v, ok := oracleFeeds.Get(feedKey(tokenKey, quoteKey))
	if !ok {
		return astroiface.OracleTWAP{}, false
	}
	st := v.(*oracleFeedState)
	return astroiface.OracleTWAP{
		PriceE12:   st.PriceE12,
		SpotE12:    st.SpotE12,
		QuoteDepth: st.QuoteDepth,
		ObsCount:   st.ObsCount,
		FirstH:     st.FirstH,
		LastH:      st.LastH,
	}, true
}

type astroOracleAdapter struct{}

func OracleAdapter() astroiface.AstroOracle { return &astroOracleAdapter{} }

func (o *astroOracleAdapter) RegisterPoolFeed(tokenKey, quoteKey, poolPath string, rlm realm) error {
	RegisterPoolFeed(cross(rlm), tokenKey, quoteKey, poolPath)
	return nil
}
func (o *astroOracleAdapter) GetTWAP(tokenKey, quoteKey string, windowBlocks int64) (astroiface.OracleTWAP, bool) {
	return GetTWAP(tokenKey, quoteKey, windowBlocks)
}

// ── Astro Perpetual ────────────────────────────────────────────────────────

func CreateMicroMarket(cur realm, cfg astroiface.MicroPerpConfig) string {
	_ = cur
	requireInit()
	if err := astroiface.ValidateMicroPerpConfig(cfg, "aUSD"); err != nil {
		panic(err.Error())
	}
	if perpByToken.Has(cfg.TokenKey) {
		panic("onyx_astro: micro-perp already exists for token")
	}
	perpSeq++
	id := "PERP-" + strconv.FormatInt(perpSeq, 10)
	st := &perpMarketState{ID: id, Cfg: cfg}
	perpByToken.Set(cfg.TokenKey, st)
	perpByID.Set(id, st)
	chain.Emit("PerpMarketCreated", "id", id, "tokenKey", cfg.TokenKey)
	return id
}

func UpdateOpenInterestCap(cur realm, perpID string, maxOIQuote int64) {
	_ = cur
	requireInit()
	v, ok := perpByID.Get(perpID)
	if !ok {
		panic("onyx_astro: unknown perpID")
	}
	st := v.(*perpMarketState)
	st.Cfg.MaxOIQuote = maxOIQuote
}

func SetReduceOnly(cur realm, perpID string, reduceOnly bool, reason string) {
	_ = cur
	requireInit()
	v, ok := perpByID.Get(perpID)
	if !ok {
		panic("onyx_astro: unknown perpID")
	}
	st := v.(*perpMarketState)
	st.ReduceOnly = reduceOnly
	st.Reason = reason
}

func MarketExists(tokenKey string) (string, bool) {
	if !inited {
		return "", false
	}
	v, ok := perpByToken.Get(tokenKey)
	if !ok {
		return "", false
	}
	return v.(*perpMarketState).ID, true
}

func OpenPosition(cur realm, perpID, side string, marginAUSD, lev int64) string {
	requireInit()
	if !cur.Previous().IsUserCall() {
		panic("onyx_astro: EOA only")
	}
	v, ok := perpByID.Get(perpID)
	if !ok {
		panic("onyx_astro: unknown perpID")
	}
	st := v.(*perpMarketState)
	if st.ReduceOnly {
		panic("onyx_astro: market in Reduce-Only protection (" + st.Reason + ")")
	}
	if side != "long" && side != "short" {
		panic("onyx_astro: invalid perp side")
	}
	if lev <= 0 || lev > st.Cfg.MaxLeverageX || marginAUSD <= 0 {
		panic("onyx_astro: invalid margin or leverage")
	}
	sizeQuote := marginAUSD * lev
	if st.OpenInt+sizeQuote > st.Cfg.MaxOIQuote {
		panic("onyx_astro: exceeds Dynamic OI Cap")
	}
	caller := cur.Previous().Address()
	transferAUSDBetween(caller, cur.Address(), marginAUSD)
	st.OpenInt += sizeQuote

	perpPosSeq++
	pid := "ppos_" + strconv.FormatInt(perpPosSeq, 10)
	perpPositions.Set(pid, &perpPosState{
		ID:         pid,
		PerpID:     perpID,
		Owner:      caller,
		Side:       side,
		MarginAUSD: marginAUSD,
		Leverage:   lev,
		SizeQuote:  sizeQuote,
	})
	chain.Emit("PerpPositionOpened", "posID", pid, "perpID", perpID, "owner", caller.String(), "size", strconv.FormatInt(sizeQuote, 10))
	return pid
}

func ClosePosition(cur realm, posID string) int64 {
	requireInit()
	if !cur.Previous().IsUserCall() {
		panic("onyx_astro: EOA only")
	}
	pv, ok := perpPositions.Get(posID)
	if !ok {
		panic("onyx_astro: unknown position")
	}
	pos := pv.(*perpPosState)
	if pos.Closed || pos.Owner != cur.Previous().Address() {
		panic("onyx_astro: unauthorized or closed")
	}
	mv, _ := perpByID.Get(pos.PerpID)
	st := mv.(*perpMarketState)
	pos.Closed = true
	if st.OpenInt >= pos.SizeQuote {
		st.OpenInt -= pos.SizeQuote
	} else {
		st.OpenInt = 0
	}
	transferAUSDBetween(cur.Address(), pos.Owner, pos.MarginAUSD)
	chain.Emit("PerpPositionClosed", "posID", posID, "owner", pos.Owner.String())
	return pos.MarginAUSD
}

type astroPerpAdapter struct{}

func PerpAdapter() astroiface.AstroPerpetual { return &astroPerpAdapter{} }

func (p *astroPerpAdapter) CreateMicroMarket(cfg astroiface.MicroPerpConfig, rlm realm) (string, error) {
	return CreateMicroMarket(cross(rlm), cfg), nil
}
func (p *astroPerpAdapter) UpdateOpenInterestCap(perpID string, maxOIQuote int64, rlm realm) error {
	UpdateOpenInterestCap(cross(rlm), perpID, maxOIQuote)
	return nil
}
func (p *astroPerpAdapter) SetReduceOnly(perpID string, reduceOnly bool, reason string, rlm realm) error {
	SetReduceOnly(cross(rlm), perpID, reduceOnly, reason)
	return nil
}
func (p *astroPerpAdapter) MarketExists(tokenKey string) (string, bool) {
	return MarketExists(tokenKey)
}

// ── Astro Lending ──────────────────────────────────────────────────────────

func ProposeIsolatedMarket(cur realm, cfg astroiface.IsolatedLendingConfig) string {
	_ = cur
	requireInit()
	if err := astroiface.ValidateIsolatedLendingConfig(cfg); err != nil {
		panic(err.Error())
	}
	if lendingByTok.Has(cfg.CollateralTokenKey) {
		panic("onyx_astro: lending pool already exists")
	}
	lendingSeq++
	id := "LEND-" + strconv.FormatInt(lendingSeq, 10)
	lendingByTok.Set(cfg.CollateralTokenKey, &lendingMarketState{ID: id, Cfg: cfg})
	chain.Emit("IsolatedLendingCreated", "id", id, "collateral", cfg.CollateralTokenKey)
	return id
}

func GetDebtStats(tokenKey string) (active bool, totalDebtQuote, debtCeilingQuote int64) {
	if !inited {
		return false, 0, 0
	}
	v, ok := lendingByTok.Get(tokenKey)
	if !ok {
		return false, 0, 0
	}
	st := v.(*lendingMarketState)
	return true, st.TotalDebtQuote, st.Cfg.DebtCeilingQuote
}

type astroLendingAdapter struct{}

func LendingAdapter() astroiface.AstroLending { return &astroLendingAdapter{} }

func (l *astroLendingAdapter) ProposeIsolatedMarket(cfg astroiface.IsolatedLendingConfig, rlm realm) (string, error) {
	return ProposeIsolatedMarket(cross(rlm), cfg), nil
}
func (l *astroLendingAdapter) GetDebtStats(tokenKey string) (bool, int64, int64) {
	return GetDebtStats(tokenKey)
}

var _ = errors.New
var _ = strings.TrimSpace

func Render(path string) string {
	_ = path
	if !inited {
		return "# Astro Core Suite (onyx-1)\n\n> Not initialized.\n"
	}
	out := "# Astro Core Suite (`onyx-1` Testnet)\n\n"
	out += "- aUSD Supply: `" + strconv.FormatInt(ausdTotalSupply, 10) + "`\n"
	out += "- Astro Lock Entries: `" + strconv.Itoa(locks.Size()) + "`\n"
	out += "- Oracle Feeds: `" + strconv.Itoa(oracleFeeds.Size()) + "`\n"
	out += "- Micro-Perp Markets: `" + strconv.Itoa(perpByID.Size()) + "`\n"
	out += "- Isolated Lending Markets: `" + strconv.Itoa(lendingByTok.Size()) + "`\n"
	return out
}

func resetForTest() {
	inited = false
	ausdTotalSupply = 0
	ausdBalances = avl.Tree{}
	ausdAllowances = avl.Tree{}
	lockSeq = 0
	locks = avl.Tree{}
	lockedByToken = avl.Tree{}
	oracleFeeds = avl.Tree{}
	perpSeq = 0
	perpPosSeq = 0
	perpByToken = avl.Tree{}
	perpByID = avl.Tree{}
	perpPositions = avl.Tree{}
	lendingSeq = 0
	lendingByTok = avl.Tree{}
}

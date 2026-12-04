package continuum

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"errors"
	"strconv"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nym-continuum001/laws"
	"gno.land/p/nym-parallax001/guard"
)

const (
	DefaultFlashFeeBps int64 = 5 // 0.05% flash-closure fee credited to LP vault
	MaxVaultsPerMarket int   = 32
	MaxPendingIntents  int   = 64
	MaxHistoryEntries  int   = 20
	MinIntentQuote     int64 = 100 // Anti-dust floor (ugnot) on SubmitBuyIntent
	MinIntentBase      int64 = 10  // Anti-dust floor (base units) on SubmitSellIntent
	maxInt64                 = int64(^uint64(0) >> 1)
)

var (
	ErrMarketNotFound  = errors.New("continuum: market not found")
	ErrVaultNotFound   = errors.New("continuum: vault not found")
	ErrUnauthorized    = errors.New("continuum: caller is not owner")
	ErrInvalidAmount   = errors.New("continuum: invalid amount")
	ErrInvalidParams   = errors.New("continuum: invalid parameters")
	ErrInsufficientBal = errors.New("continuum: insufficient balance")
	ErrReentrancy      = errors.New("continuum: reentrant call blocked")
	ErrTooManyVaults   = errors.New("continuum: market vault cap reached")
	ErrTooManyIntents  = errors.New("continuum: pending intent queue cap reached")
	ErrVaultInactive   = errors.New("continuum: vault is inactive")
	ErrVaultNotEmpty   = errors.New("continuum: vault must have zero balance to close")
)

// BatchRecord stores an immutable historical snapshot of a Walrasian clearing batch.
type BatchRecord struct {
	BatchNum      uint64
	BlockHeight   int64
	ClearingPrice int64
	MatchedBase   int64
	GrossQuote    int64
	ProtocolFee   int64
	ActiveVaults  int
	ClearedOrders int
}

// Market pairs a GRC20 base asset against native ugnot quote under Walrasian batch clearing.
type Market struct {
	ID               uint64
	Symbol           string
	BaseToken        *grc20.Token
	FeeBps           int64
	PriceMin         int64
	PriceMax         int64
	LastPrice        int64
	TotalVolumeBase  int64
	TotalVolumeQuote int64
	TotalBatches     uint64
	ProtocolFees     int64
	VaultIDs         []uint64
	PendingIntents   []*Intent
	History          []BatchRecord
}

// Vault is a functional liquidity position with its own Gno v1.8 cur.Sub(...) bank & GRC20 address.
type Vault struct {
	ID         uint64
	MarketID   uint64
	Owner      address
	Subpath    string // e.g. "v/1" -> cur.Sub("v/1")
	SubAddr    address
	Law        laws.Law
	BaseBal    int64
	QuoteBal   int64
	Active     bool
	FillsCount int64
	VolumeBase int64
}

var (
	adminAddr    address
	nextMarketID seqid.ID
	nextVaultID  seqid.ID
	nextIntentID seqid.ID

	markets     = make(map[uint64]*Market)
	marketOrder []uint64
	vaults      = make(map[uint64]*Vault)

	// Global accounting of ugnot held at the main realm address (cur.Address()).
	// Vault funds are segregated at each vault's cur.Sub("v/<id>") address.
	totalIntentQuoteEscrow int64
	totalProtocolFees      int64
	flashLocked            bool
)

func init(cur realm) {
	adminAddr = cur.Previous().Address()
}

func mustCaller(_ int, rlm realm) address {
	caller, err := guard.VerifyLiveCaller(0, rlm)
	if err != nil {
		panic(err)
	}
	return caller
}

func satAddUnits(a, b int64) int64 {
	if a < 0 {
		a = 0
	}
	if b < 0 {
		b = 0
	}
	if a > maxInt64-b {
		return maxInt64
	}
	return a + b
}

// isValidSymbol restricts market symbols to [A-Z0-9_-] (1..12 chars) to prevent SVG/Markdown injection.
func isValidSymbol(s string) bool {
	if len(s) == 0 || len(s) > 12 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

// CreateMarket registers a new GRC20/ugnot Walrasian functional market.
func CreateMarket(cur realm, symbol string, baseToken *grc20.Token, feeBps, pMin, pMax, initPrice int64) uint64 {
	caller := mustCaller(0, cur)
	if !isValidSymbol(symbol) || baseToken == nil || feeBps < 0 || feeBps >= 1000 || pMin <= 0 || pMax <= pMin || initPrice < pMin || initPrice > pMax {
		panic(ErrInvalidParams)
	}
	id := uint64(nextMarketID.Next())
	if id == 1 && adminAddr == "" {
		adminAddr = caller
	}
	m := &Market{
		ID:        id,
		Symbol:    symbol,
		BaseToken: baseToken,
		FeeBps:    feeBps,
		PriceMin:  pMin,
		PriceMax:  pMax,
		LastPrice: initPrice,
	}
	markets[id] = m
	marketOrder = append(marketOrder, id)

	chain.Emit("MarketCreated",
		"market_id", strconv.FormatUint(id, 10),
		"symbol", symbol,
		"creator", caller.String(),
	)
	return id
}

// CreateVault creates an isolated sub-realm vault (#v/<id>) bound to a canonical pricing Law.
func CreateVault(cur realm, marketID uint64, law laws.Law) uint64 {
	if flashLocked {
		panic(ErrReentrancy)
	}
	owner := mustCaller(0, cur)
	m, ok := markets[marketID]
	if !ok {
		panic(ErrMarketNotFound)
	}
	if len(m.VaultIDs) >= MaxVaultsPerMarket {
		panic(ErrTooManyVaults)
	}
	// SECURITY (gno-security.md Class-3): concrete nominal type switch rejects foreign/embedded laws.
	if !laws.IsCanonical(law) {
		panic(laws.ErrNonCanonicalLaw)
	}

	id := uint64(nextVaultID.Next())
	subpath := "v/" + strconv.FormatUint(id, 10)
	sub := cur.Sub(subpath)
	cloned := law.Clone()

	v := &Vault{
		ID:       id,
		MarketID: marketID,
		Owner:    owner,
		Subpath:  subpath,
		SubAddr:  sub.Address(),
		Law:      cloned,
		Active:   true,
	}
	vaults[id] = v
	m.VaultIDs = append(m.VaultIDs, id)

	chain.Emit("VaultCreated",
		"vault_id", strconv.FormatUint(id, 10),
		"market_id", strconv.FormatUint(marketID, 10),
		"owner", owner.String(),
		"sub_addr", v.SubAddr.String(),
		"law", cloned.Kind(),
	)
	return id
}

// CLI-friendly constructors for gnokey maketx call (accepting primitive args).

func CreateAvellanedaVault(cur realm, marketID uint64, refPrice, halfSpreadBps, skewBps, targetBase, slope, maxClip int64) uint64 {
	law, err := laws.NewAvellanedaStoikov(refPrice, halfSpreadBps, skewBps, targetBase, slope, maxClip)
	if err != nil {
		panic(err)
	}
	return CreateVault(cur, marketID, law)
}

func CreateBandVault(cur realm, marketID uint64, pMin, pMax, totalBase int64) uint64 {
	law, err := laws.NewConcentratedBand(pMin, pMax, totalBase)
	if err != nil {
		panic(err)
	}
	return CreateVault(cur, marketID, law)
}

func CreateTWAMMVault(cur realm, marketID uint64, startH, endH, startP, endP, totalQty int64, isBuy bool) uint64 {
	law, err := laws.NewDutchTWAMM(startH, endH, startP, endP, totalQty, isBuy)
	if err != nil {
		panic(err)
	}
	return CreateVault(cur, marketID, law)
}

// UpdateVaultLaw replaces a vault's pricing manifold (owner-only, canonical-only, session-guarded).
func UpdateVaultLaw(cur realm, vaultID uint64, law laws.Law) {
	if flashLocked {
		panic(ErrReentrancy)
	}
	caller := mustCaller(0, cur)
	v, ok := vaults[vaultID]
	if !ok {
		panic(ErrVaultNotFound)
	}
	if caller != v.Owner {
		panic(ErrUnauthorized)
	}
	enforceSessionGuard(caller, 0, cur.Address())
	if !laws.IsCanonical(law) {
		panic(laws.ErrNonCanonicalLaw)
	}
	v.Law = law.Clone()
}

// SetVaultActive pauses or resumes a vault's participation in clearing batches.
func SetVaultActive(cur realm, vaultID uint64, active bool) {
	caller := mustCaller(0, cur)
	v, ok := vaults[vaultID]
	if !ok {
		panic(ErrVaultNotFound)
	}
	if caller != v.Owner {
		panic(ErrUnauthorized)
	}
	v.Active = active
}

// CloseEmptyVault allows a vault owner to remove a zero-balance vault from m.VaultIDs,
// freeing its market slot without stranding any assets.
func CloseEmptyVault(cur realm, vaultID uint64) {
	if flashLocked {
		panic(ErrReentrancy)
	}
	caller := mustCaller(0, cur)
	v, ok := vaults[vaultID]
	if !ok {
		panic(ErrVaultNotFound)
	}
	if caller != v.Owner {
		panic(ErrUnauthorized)
	}
	m := markets[v.MarketID]
	ro := banker.NewReadonlyBanker()
	if v.BaseBal != 0 || v.QuoteBal != 0 || ro.GetCoin(v.SubAddr, "ugnot") > 0 || m.BaseToken.BalanceOf(v.SubAddr) > 0 {
		panic(ErrVaultNotEmpty)
	}

	idx := -1
	for i, vid := range m.VaultIDs {
		if vid == vaultID {
			idx = i
			break
		}
	}
	if idx == -1 {
		panic(ErrVaultInactive)
	}
	m.VaultIDs = append(m.VaultIDs[:idx], m.VaultIDs[idx+1:]...)
	v.Active = false

	chain.Emit("VaultClosed",
		"vault_id", strconv.FormatUint(vaultID, 10),
		"market_id", strconv.FormatUint(v.MarketID, 10),
	)
}

// SyncVault reconciles any direct native ugnot or GRC20 transfers sent straight to v.SubAddr
// into v.QuoteBal and v.BaseBal so direct transfers are never stranded.
func SyncVault(cur realm, vaultID uint64) (addedBase, addedQuote int64) {
	if flashLocked {
		panic(ErrReentrancy)
	}
	_ = mustCaller(0, cur)
	v, ok := vaults[vaultID]
	if !ok {
		panic(ErrVaultNotFound)
	}
	m := markets[v.MarketID]
	ro := banker.NewReadonlyBanker()

	actualQuote := ro.GetCoin(v.SubAddr, "ugnot")
	if actualQuote > v.QuoteBal {
		addedQuote = actualQuote - v.QuoteBal
		v.QuoteBal = actualQuote
	}
	actualBase := m.BaseToken.BalanceOf(v.SubAddr)
	if actualBase > v.BaseBal {
		addedBase = actualBase - v.BaseBal
		v.BaseBal = actualBase
	}

	if addedBase > 0 || addedQuote > 0 {
		chain.Emit("VaultSynced",
			"vault_id", strconv.FormatUint(vaultID, 10),
			"added_base", strconv.FormatInt(addedBase, 10),
			"added_quote", strconv.FormatInt(addedQuote, 10),
		)
	}
	return addedBase, addedQuote
}

// WithdrawProtocolFees sweeps accumulated protocol fees to recipient (restricted to adminAddr).
func WithdrawProtocolFees(cur realm, to address) int64 {
	if flashLocked {
		panic(ErrReentrancy)
	}
	caller := mustCaller(0, cur)
	if caller != adminAddr {
		panic(ErrUnauthorized)
	}
	if to == "" {
		to = caller
	}
	if !to.IsValid() {
		panic(ErrInvalidParams)
	}
	enforceSessionGuard(caller, totalProtocolFees, to)

	amt := totalProtocolFees
	if amt <= 0 {
		return 0
	}
	totalProtocolFees = 0
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	rb.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amt}})

	chain.Emit("ProtocolFeesWithdrawn",
		"to", to.String(),
		"amount", strconv.FormatInt(amt, 10),
	)
	return amt
}

// incomingUnassignedQuote returns newly arrived ugnot at cur.Address() above accounted escrow + fees.
// Explicitly observes BankerTypeOriginSend on user MsgCalls to satisfy Gno v1.8 UnobservedSendError,
// while also supporting cross-realm and MsgRun SendCoins transfers.
func incomingUnassignedQuote(cur realm) int64 {
	if cur.Previous().IsUserCall() {
		// Mark send-envelope observed via BankerTypeOriginSend (Gno v1.8 UnobservedSendError).
		ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
		ob.SendCoins(cur.Address(), cur.Address(), chain.Coins{})
	}
	ro := banker.NewReadonlyBanker()
	bal := ro.GetCoin(cur.Address(), "ugnot")
	accounted := totalIntentQuoteEscrow + totalProtocolFees
	if bal <= accounted {
		return 0
	}
	return bal - accounted
}

// DepositVaultQuote sweeps attached ugnot directly into the vault's isolated cur.Sub("v/<id>") bank account.
func DepositVaultQuote(cur realm, vaultID uint64) int64 {
	if flashLocked {
		panic(ErrReentrancy)
	}
	_ = mustCaller(0, cur)
	v, ok := vaults[vaultID]
	if !ok {
		panic(ErrVaultNotFound)
	}
	amt := incomingUnassignedQuote(cur)
	if amt <= 0 {
		panic(ErrInvalidAmount)
	}
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	rb.SendCoins(cur.Address(), v.SubAddr, chain.Coins{{Denom: "ugnot", Amount: amt}})
	v.QuoteBal += amt

	chain.Emit("VaultDepositQuote",
		"vault_id", strconv.FormatUint(vaultID, 10),
		"amount", strconv.FormatInt(amt, 10),
	)
	return amt
}

// DepositVaultBase pulls approved GRC20 base tokens from caller into the vault's isolated sub-realm address.
func DepositVaultBase(cur realm, vaultID uint64, amount int64) {
	if flashLocked {
		panic(ErrReentrancy)
	}
	if amount <= 0 {
		panic(ErrInvalidAmount)
	}
	caller := mustCaller(0, cur)
	v, ok := vaults[vaultID]
	if !ok {
		panic(ErrVaultNotFound)
	}
	m := markets[v.MarketID]
	sub := cur.Sub(v.Subpath)

	// Pull GRC20 using the vault's own sub-realm teller (caller must have approved v.SubAddr).
	if err := m.BaseToken.RealmTeller(0, sub).TransferFrom(0, sub, caller, v.SubAddr, amount); err != nil {
		panic(err)
	}
	v.BaseBal += amount

	chain.Emit("VaultDepositBase",
		"vault_id", strconv.FormatUint(vaultID, 10),
		"amount", strconv.FormatInt(amount, 10),
	)
}

// WithdrawVault withdraws base and/or quote from the vault's isolated sub-realm address back to recipient.
func WithdrawVault(cur realm, vaultID uint64, baseAmt, quoteAmt int64, to address) {
	if flashLocked {
		panic(ErrReentrancy)
	}
	if baseAmt < 0 || quoteAmt < 0 || (baseAmt == 0 && quoteAmt == 0) {
		panic(ErrInvalidAmount)
	}
	caller := mustCaller(0, cur)
	v, ok := vaults[vaultID]
	if !ok {
		panic(ErrVaultNotFound)
	}
	if caller != v.Owner {
		panic(ErrUnauthorized)
	}
	if to == "" {
		to = caller
	}
	if !to.IsValid() {
		panic(ErrInvalidParams)
	}
	enforceSessionGuard(caller, satAddUnits(baseAmt, quoteAmt), to)

	if baseAmt > v.BaseBal || quoteAmt > v.QuoteBal {
		panic(ErrInsufficientBal)
	}

	sub := cur.Sub(v.Subpath)
	m := markets[v.MarketID]

	// Effects before interactions (CEI).
	v.BaseBal -= baseAmt
	v.QuoteBal -= quoteAmt

	if quoteAmt > 0 {
		sb := banker.NewBanker(banker.BankerTypeRealmSend, sub)
		sb.SendCoins(v.SubAddr, to, chain.Coins{{Denom: "ugnot", Amount: quoteAmt}})
	}
	if baseAmt > 0 {
		if err := m.BaseToken.RealmTeller(0, sub).Transfer(0, sub, to, baseAmt); err != nil {
			panic(err)
		}
	}

	chain.Emit("VaultWithdraw",
		"vault_id", strconv.FormatUint(vaultID, 10),
		"base", strconv.FormatInt(baseAmt, 10),
		"quote", strconv.FormatInt(quoteAmt, 10),
		"to", to.String(),
	)
}

// Read-only accessors (return value copies, never mutable internal pointers — prevents Class-2/pointer escape).

func AdminAddress() address {
	return adminAddr
}

func GetMarketSnapshot(marketID uint64) (symbol string, lastPrice, volBase, volQuote, fees int64, batches uint64, vaultCount, intentCount int) {
	m, ok := markets[marketID]
	if !ok {
		return "", 0, 0, 0, 0, 0, 0, 0
	}
	return m.Symbol, m.LastPrice, m.TotalVolumeBase, m.TotalVolumeQuote, m.ProtocolFees, m.TotalBatches, len(m.VaultIDs), len(m.PendingIntents)
}

func GetVaultSnapshot(vaultID uint64) (owner, subAddr address, lawKind string, baseBal, quoteBal int64, active bool) {
	v, ok := vaults[vaultID]
	if !ok {
		return "", "", "", 0, 0, false
	}
	return v.Owner, v.SubAddr, v.Law.Kind(), v.BaseBal, v.QuoteBal, v.Active
}

func MarketCount() int {
	return len(marketOrder)
}

func CurrentHeight() int64 {
	return runtime.ChainHeight()
}

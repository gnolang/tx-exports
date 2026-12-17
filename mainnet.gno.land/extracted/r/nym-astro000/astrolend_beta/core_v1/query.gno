package core_v1

import (
	"chain/banker"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-astro000/astrolend_beta/fp"
	"gno.land/p/nym-astro000/astrolend_beta/interfaces"
	"gno.land/p/nym-astro000/astrolend_beta/math"
	"gno.land/p/nym-astro000/astrolend_beta/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// CoreAdapter returns an interfaces.LendingCore handle for Curated Vaults (vault_v1).
type coreAdapterImpl struct{}

func CoreAdapter() interfaces.LendingCore { return &coreAdapterImpl{} }

func (a *coreAdapterImpl) Address() address { return selfAddr }

func (a *coreAdapterImpl) GetMarket(id types.MarketID) (types.MarketParams, types.MarketState, bool) {
	v := markets.Get(string(id))
	if v == nil {
		return types.MarketParams{}, types.MarketState{}, false
	}
	rec := v.(*marketRecord)
	return rec.Params, rec.State, true
}

func (a *coreAdapterImpl) GetPosition(id types.MarketID, user address) types.Position {
	return getPosition(string(id), user)
}

func (a *coreAdapterImpl) ExpectedSupplyAssets(id types.MarketID, user address, nowUnix int64) uint64 {
	return ExpectedSupplyAssets(string(id), user, nowUnix)
}

func (a *coreAdapterImpl) AccrueInterest(cur realm, marketID string) {
	AccrueInterest(cur, marketID)
}

func (a *coreAdapterImpl) Supply(cur realm, marketID string, assets uint64, minShares uint64, onBehalf address) (uint64, uint64) {
	return Supply(cur, marketID, assets, minShares, onBehalf)
}

func (a *coreAdapterImpl) Withdraw(cur realm, marketID string, assets uint64, shares uint64, onBehalf address, receiver address) (uint64, uint64) {
	return Withdraw(cur, marketID, assets, shares, onBehalf, receiver)
}

func (a *coreAdapterImpl) IsOracleSafeMode(oracleID, feedID string) bool {
	if oracleID == "" || feedID == "" {
		return false
	}
	v := oracles.Get(oracleID)
	if v == nil {
		return true
	}
	return v.(interfaces.PriceOracle).IsSafeMode(feedID)
}

func IsOracleSafeMode(oracleID, feedID string) bool {
	return (&coreAdapterImpl{}).IsOracleSafeMode(oracleID, feedID)
}

// GetMarket exports market metadata & state for qeval/tests.
func GetMarket(marketID string) (types.MarketParams, types.MarketState, bool) {
	v := markets.Get(marketID)
	if v == nil {
		return types.MarketParams{}, types.MarketState{}, false
	}
	rec := v.(*marketRecord)
	return rec.Params, rec.State, true
}

func GetPosition(marketID string, user address) types.Position {
	return getPosition(marketID, user)
}

func IsLLTVEnabled(lltvBps uint64) bool {
	v := enabledLLTVs.Get(strconv.FormatUint(lltvBps, 10))
	return v != nil && v.(bool)
}

func IsModuleAuthorized(moduleAddr address) bool {
	v := authorizedModules.Get(moduleAddr.String())
	return v != nil && v.(bool)
}

func IsUgnotForwarder(forwarderAddr address) bool {
	v := ugnotForwarders.Get(forwarderAddr.String())
	return v != nil && v.(bool)
}

func HasIRM(irmID string) bool {
	return irms.Has(irmID)
}

func HasOracle(oracleID string) bool {
	return oracles.Has(oracleID)
}

func HasAssetAdapter(adapterID string) bool {
	return assetAdapters.Has(adapterID)
}

// ExpectedSupplyAssets previews user's claimable loan assets including unaccrued interest up to nowUnix.
func ExpectedSupplyAssets(marketID string, user address, nowUnix int64) uint64 {
	v := markets.Get(marketID)
	if v == nil {
		return 0
	}
	rec := v.(*marketRecord)
	pos := getPosition(marketID, user)
	if pos.SupplyShares == 0 {
		return 0
	}
	totSupply := rec.State.TotalSupplyAssets
	totShares := rec.State.TotalSupplyShares
	if nowUnix > rec.State.LastUpdate && rec.State.TotalBorrowAssets > 0 {
		dt := uint64(nowUnix - rec.State.LastUpdate)
		if irmRaw := irms.Get(rec.Params.IRMID); irmRaw != nil {
			rate := irmRaw.(interfaces.IRM).BorrowRateView(rec.Params, rec.State, nowUnix)
			interest, feeAssets, _, okAcc := math.ComputeAccruedInterestWithRemainder(
				rec.State.TotalBorrowAssets, rate, dt, rec.State.FeeBps, rec.State.InterestRemainderWad,
			)
			if okAcc && interest > 0 {
				reserveSlice, _ := fp.MulDivDown(feeAssets, 5_000, fp.BpsScale)
				treasurySlice := feeAssets - reserveSlice
				totSupply, _ = fp.AddU64(totSupply, fp.SatSubU64(interest, reserveSlice))
				if treasurySlice > 0 && totSupply > treasurySlice {
					feeSh, okFS := math.ToSharesDown(treasurySlice, totSupply-treasurySlice, totShares)
					if okFS {
						totShares, _ = fp.AddU64(totShares, feeSh)
					}
				}
			}
		}
	}
	if pos.SupplyShares == totShares {
		return totSupply
	}
	assets, okA := math.ToAssetsDown(pos.SupplyShares, totSupply, totShares)
	if !okA {
		return 0
	}
	if totShares > 0 {
		if prAssets, okP := fp.MulDivDown(pos.SupplyShares, totSupply, totShares); okP && prAssets < assets {
			assets = prAssets
		}
	}
	return assets
}

// CheckInvariants verifies all core accounting, reentrancy, and physical escrow invariants.
func CheckInvariants() error {
	if reentrancyDepth != 0 {
		return errors.New("core_v1 invariant: non-zero reentrancyDepth")
	}
	if flashLoanActive {
		return errors.New("core_v1 invariant: flashLoanActive still true")
	}

	// Accumulate required escrow by asset key across all markets + flash fees
	var reqByAsset avl.Tree // key -> uint64
	var addReq = func(k string, v uint64) error {
		curReq := getTreeU64(&reqByAsset, k)
		next, ok := fp.AddU64(curReq, v)
		if !ok {
			return errors.New("core_v1 invariant: req overflow")
		}
		reqByAsset.Set(k, next)
		return nil
	}

	for _, id := range marketIDs {
		rec := markets.Get(id).(*marketRecord)
		st := rec.State
		totBacking, okB := fp.AddU64(st.TotalSupplyAssets, st.InsuranceReserve)
		if !okB || totBacking < st.TotalBorrowAssets {
			return errors.New("core_v1 invariant: TotalSupplyAssets + InsuranceReserve < TotalBorrowAssets on " + id)
		}
		if (st.TotalBorrowShares == 0) != (st.TotalBorrowAssets == 0) {
			return errors.New("core_v1 invariant: borrow assets/shares mismatch on " + id)
		}
		if st.TotalSupplyShares == 0 && st.TotalSupplyAssets != 0 {
			return errors.New("core_v1 invariant: non-zero supply assets with zero shares on " + id)
		}
		if st.TotalSupplyAssets == 0 && st.TotalSupplyShares != 0 && !st.SupplyPaused {
			return errors.New("core_v1 invariant: unpaused supply with zombie shares on " + id)
		}

		// Required loan escrow = (TotalSupplyAssets + InsuranceReserve) - TotalBorrowAssets
		netLoan := totBacking - st.TotalBorrowAssets
		if err := addReq(escrowKey(rec.Params.LoanKind, rec.Params.LoanTokenKey), netLoan); err != nil {
			return err
		}
	}

	// Sum collateral held across open positions
	var iterErr error
	positions.Iterate("", "", func(key string, val any) bool {
		pos := val.(*types.Position)
		if pos.IsZero() {
			iterErr = errors.New("core_v1 invariant: zero position not active-deleted: " + key)
			return true
		}
		if pos.Collateral > 0 {
			sep := strings.Index(key, ":")
			if sep <= 0 {
				return false
			}
			mid := key[:sep]
			rec := mustGetMarket(mid)
			if err := addReq(escrowKey(rec.Params.CollKind, rec.Params.CollTokenKey), pos.Collateral); err != nil {
				iterErr = err
				return true
			}
		}
		return false
	})
	if iterErr != nil {
		return iterErr
	}

	// Add unclaimed flash loan fees
	flashFeeBuckets.Iterate("", "", func(key string, val any) bool {
		if err := addReq(key, val.(uint64)); err != nil {
			iterErr = err
			return true
		}
		return false
	})
	if iterErr != nil {
		return iterErr
	}

	// Compare required vs tracked expectedEscrow AND actual on-chain balances
	reqByAsset.Iterate("", "", func(key string, val any) bool {
		need := val.(uint64)
		tracked := getTreeU64(&expectedEscrow, key)
		if tracked < need {
			iterErr = errors.New("core_v1 invariant: tracked escrow underfunded for " + key)
			return true
		}
		if key == "ugnot" {
			ro := banker.NewReadonlyBanker()
			ugnotBal := ro.GetCoins(selfAddr).AmountOf("ugnot")
			if ugnotBal < 0 || uint64(ugnotBal) < need {
				iterErr = errors.New("core_v1 invariant: physical ugnot balance < required")
				return true
			}
			return false
		}
		if strings.HasPrefix(key, "grc20:") {
			tKey := strings.TrimPrefix(key, "grc20:")
			tok := grc20reg.MustGet(tKey)
			if uint64(tok.BalanceOf(selfAddr)) < need {
				iterErr = errors.New("core_v1 invariant: physical GRC20 balance < required for " + tKey)
				return true
			}
			return false
		}
		if strings.HasPrefix(key, "adp:") {
			aKey := strings.TrimPrefix(key, "adp:")
			adp := mustGetAssetAdapter(aKey)
			if adp.BalanceOf(selfAddr) < need {
				iterErr = errors.New("core_v1 invariant: physical adapter balance < required for " + aKey)
				return true
			}
		}
		return false
	})
	return iterErr
}

// CheckPhysicalUgnotBalance verifies native ugnot balance matches expectedEscrow.
func CheckPhysicalUgnotBalance() error {
	ro := banker.NewReadonlyBanker()
	actual := ro.GetCoins(selfAddr).AmountOf("ugnot")
	need := getTreeU64(&expectedEscrow, "ugnot")
	if actual < 0 || uint64(actual) < need {
		return errors.New("core_v1 invariant: physical ugnot balance < expectedEscrow")
	}
	return nil
}

// ---------------------------------------------------------------- JSON Exports & GnoWeb Render

func ExportMarketJSON(marketID string) string {
	rec := mustGetMarket(marketID)
	return marketToJSON(rec)
}

func ExportMarketsJSON() string {
	var b strings.Builder
	b.WriteString(`{"markets":[`)
	for i, id := range marketIDs {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(marketToJSON(markets.Get(id).(*marketRecord)))
	}
	b.WriteString(`]}`)
	return b.String()
}

func marketToJSON(rec *marketRecord) string {
	p := rec.Params
	s := rec.State
	var rateView uint64
	if irmRaw := irms.Get(p.IRMID); irmRaw != nil {
		rateView = irmRaw.(interfaces.IRM).BorrowRateView(p, s, time.Now().Unix())
	}
	return `{"market_id":` + strconv.Quote(string(p.ID)) +
		`,"loan_kind":` + strconv.Itoa(int(p.LoanKind)) +
		`,"loan_asset":` + strconv.Quote(p.LoanAssetID) +
		`,"loan_token_key":` + strconv.Quote(p.LoanTokenKey) +
		`,"loan_decimals":` + strconv.Itoa(int(p.LoanDecimals)) +
		`,"coll_kind":` + strconv.Itoa(int(p.CollKind)) +
		`,"coll_asset":` + strconv.Quote(p.CollAssetID) +
		`,"coll_token_key":` + strconv.Quote(p.CollTokenKey) +
		`,"coll_decimals":` + strconv.Itoa(int(p.CollDecimals)) +
		`,"oracle_id":` + strconv.Quote(p.OracleID) +
		`,"irm_id":` + strconv.Quote(p.IRMID) +
		`,"coll_feed_id":` + strconv.Quote(p.CollFeedID) +
		`,"loan_feed_id":` + strconv.Quote(p.LoanFeedID) +
		`,"coll_por_reserve_id":` + strconv.Quote(p.CollPoRReserveID) +
		`,"loan_por_reserve_id":` + strconv.Quote(p.LoanPoRReserveID) +
		`,"lltv_bps":` + strconv.FormatUint(p.LLTVBps, 10) +
		`,"total_supply_assets":` + strconv.FormatUint(s.TotalSupplyAssets, 10) +
		`,"total_supply_shares":` + strconv.FormatUint(s.TotalSupplyShares, 10) +
		`,"total_borrow_assets":` + strconv.FormatUint(s.TotalBorrowAssets, 10) +
		`,"total_borrow_shares":` + strconv.FormatUint(s.TotalBorrowShares, 10) +
		`,"insurance_reserve":` + strconv.FormatUint(s.InsuranceReserve, 10) +
		`,"protocol_fee_assets":` + strconv.FormatUint(s.ProtocolFeeAssets, 10) +
		`,"supply_cap":` + strconv.FormatUint(s.SupplyCapAssets, 10) +
		`,"borrow_cap":` + strconv.FormatUint(s.BorrowCapAssets, 10) +
		`,"fee_bps":` + strconv.FormatUint(s.FeeBps, 10) +
		`,"borrow_rate_per_sec_wad":` + strconv.FormatUint(rateView, 10) +
		`,"borrow_paused":` + strconv.FormatBool(s.BorrowPaused) +
		`,"supply_paused":` + strconv.FormatBool(s.SupplyPaused) +
		`,"liquidation_paused":` + strconv.FormatBool(s.LiquidationPaused) +
		`,"last_update":` + strconv.FormatInt(s.LastUpdate, 10) + `}`
}

func ExportPositionJSON(marketID string, user address) string {
	pos := getPosition(marketID, user)
	return `{"market_id":` + strconv.Quote(marketID) +
		`,"user":` + strconv.Quote(user.String()) +
		`,"supply_shares":` + strconv.FormatUint(pos.SupplyShares, 10) +
		`,"borrow_shares":` + strconv.FormatUint(pos.BorrowShares, 10) +
		`,"collateral":` + strconv.FormatUint(pos.Collateral, 10) + `}`
}

// ExportBorrowPositionsJSON paginates active borrower positions (BorrowShares > 0) in a market.
func ExportBorrowPositionsJSON(marketID string, offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 {
		limit = 100
	} else if limit > 100 {
		limit = 100
	}

	prefix := marketID + ":"
	var b strings.Builder
	b.WriteString(`{"market_id":` + strconv.Quote(marketID) + `,"positions":[`)
	total := 0
	written := 0
	positions.Iterate(prefix, prefix+"\xff", func(key string, val any) bool {
		pos := val.(*types.Position)
		if pos.BorrowShares == 0 {
			return false
		}
		if total >= offset && written < limit {
			if written > 0 {
				b.WriteByte(',')
			}
			userAddr := strings.TrimPrefix(key, prefix)
			b.WriteString(`{"user":` + strconv.Quote(userAddr) +
				`,"supply_shares":` + strconv.FormatUint(pos.SupplyShares, 10) +
				`,"borrow_shares":` + strconv.FormatUint(pos.BorrowShares, 10) +
				`,"collateral":` + strconv.FormatUint(pos.Collateral, 10) + `}`)
			written++
		}
		total++
		return false
	})
	b.WriteString(`],"total":` + strconv.Itoa(total) + `}`)
	return b.String()
}

// CheckInvariantsJSON exposes CheckInvariants as JSON for off-chain solvency monitors.
func CheckInvariantsJSON() string {
	if err := CheckInvariants(); err != nil {
		return `{"ok":false,"error":` + strconv.Quote(err.Error()) + `}`
	}
	return `{"ok":true,"error":""}`
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# AstroLend Core v1\n\n")
	b.WriteString("Immutable isolated money market core (`" + strconv.Itoa(len(marketIDs)) + "` markets).\n\n")
	if path != "" {
		if v := markets.Get(path); v != nil {
			rec := v.(*marketRecord)
			b.WriteString("## Market `" + path + "`\n\n")
			b.WriteString("- Pair: `" + rec.Params.CollAssetID + " / " + rec.Params.LoanAssetID + "`\n")
			b.WriteString("- LLTV: `" + strconv.FormatUint(rec.Params.LLTVBps, 10) + " bps`\n")
			b.WriteString("- Total Supply: `" + strconv.FormatUint(rec.State.TotalSupplyAssets, 10) + "`\n")
			b.WriteString("- Total Borrow: `" + strconv.FormatUint(rec.State.TotalBorrowAssets, 10) + "`\n")
			b.WriteString("- Insurance Reserve: `" + strconv.FormatUint(rec.State.InsuranceReserve, 10) + "`\n")
			return b.String()
		}
	}
	b.WriteString("| MarketID | Pair | LLTV | Supply | Borrow | Reserve |\n|---|---|---:|---:|---:|---:|\n")
	for _, id := range marketIDs {
		rec := markets.Get(id).(*marketRecord)
		b.WriteString("| `" + id + "` | `" + rec.Params.CollAssetID + "/" + rec.Params.LoanAssetID +
			"` | " + strconv.FormatUint(rec.Params.LLTVBps, 10) +
			" | " + strconv.FormatUint(rec.State.TotalSupplyAssets, 10) +
			" | " + strconv.FormatUint(rec.State.TotalBorrowAssets, 10) +
			" | " + strconv.FormatUint(rec.State.InsuranceReserve, 10) + " |\n")
	}
	return b.String()
}

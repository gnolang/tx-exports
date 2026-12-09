package launchpad

import (
	"chain/runtime"

	"gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/curve/v0"
	"gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/fees/v0"
	"gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/score/v0"
	"gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/taxpolicy/v0"
)

// Info is a read-only snapshot of a launch (no crossing).
type Info struct {
	Symbol, Name, ImageURI string
	Links                  Links
	Creator                address
	CurveVersion           string
	IsDemo                 bool
	Sold, SoldOnCurve      int64
	Reserve                int64 // real WUGNOT on the curve (bonding fund R)
	FeePot                 int64
	SnipeLocked            int64
	CreatorTaxBps          int
	TaxLocked              bool
	Status                 string
	FDV                    int64 // ugnot
	ProgressBps            int64
	Trades                 int64
	Holders                int
	AntiSnipeActive        bool
	TokenKey               string // grc20reg key
}

// Count returns how many tokens were launched.
func Count() int { return len(order) }

// Symbols returns launch symbols, newest first.
func Symbols() []string {
	out := make([]string, 0, len(order))
	for i := len(order) - 1; i >= 0; i-- {
		out = append(out, order[i])
	}
	return out
}

// Exists reports whether a symbol was launched here.
func Exists(symbol string) bool { return launches.Has(symbol) }

// GetInfo returns a snapshot of a launch.
func GetInfo(symbol string) Info {
	t := mustGet(symbol)
	return Info{
		Symbol: t.Symbol, Name: t.Name, ImageURI: t.ImageURI, Links: t.Links,
		Creator:         t.Creator,
		CurveVersion:    t.Params.Version,
		IsDemo:          t.Params.IsDemo,
		Sold:            t.Sold,
		SoldOnCurve:     t.Params.SoldOnCurve,
		Reserve:         curve.RealReserve(t.Params, t.Sold),
		FeePot:          t.FeePot,
		SnipeLocked:     t.SnipeLocked,
		CreatorTaxBps:   t.Tax.Current(now()),
		TaxLocked:       t.Tax.Locked(),
		Status:          t.Status,
		FDV:             curve.FDV(t.Params, t.Sold),
		ProgressBps:     t.Sold * 10_000 / t.Params.SoldOnCurve,
		Trades:          t.Trades,
		Holders:         t.holders.Size(),
		AntiSnipeActive: t.Window.Active(runtime.ChainHeight()),
		TokenKey:        realmPath + "." + t.Symbol,
	}
}

// BalanceOf returns a holder's token balance.
func BalanceOf(symbol string, owner address) int64 {
	return mustGet(symbol).Token.BalanceOf(owner)
}

// QuoteBuy previews a buy for buyer (tokens out, gross charged).
func QuoteBuy(symbol string, buyer address, wugnotIn int64) (tokensOut, grossCharged int64) {
	t := mustGet(symbol)
	bps := t.Tax.Current(now())
	snipe := t.Window.Applies(buyer, runtime.ChainHeight())
	split := fees.Take(wugnotIn, bps, snipe)
	out, used, err := curve.BuyQuote(t.Params, t.Sold, split.Net)
	if err != nil {
		return 0, 0
	}
	if curve.IsFull(t.Params, t.Sold+out) && used < split.Net {
		g := grossFor(used, bps, snipe)
		if g < wugnotIn {
			return out, g
		}
	}
	return out, wugnotIn
}

// QuoteSell previews a sell (net WUGNOT to the seller).
func QuoteSell(symbol string, tokenAmount int64) int64 {
	t := mustGet(symbol)
	gross, err := curve.SellQuote(t.Params, t.Sold, tokenAmount)
	if err != nil {
		return 0
	}
	return fees.Take(gross, t.Tax.Current(now()), false).Net
}

// TaxHistory is the public tax-change log (D10).
func TaxHistory(symbol string) []taxpolicy.Change {
	return mustGet(symbol).Tax.History()
}

// PreviewGraduationFunding shows the D27 split with the estimated cost
// (100 GNS + 5% buffer, measured 2026-12-09). The real graduation must read
// router.DrySwapRoute at execution time.
func PreviewGraduationFunding(symbol string) curve.GraduationFunding {
	t := mustGet(symbol)
	R := curve.RealReserve(t.Params, t.Params.SoldOnCurve)
	pot := t.FeePot
	if t.Status != StatusFull {
		// Project the pot as if the remaining curve were bought in one go.
		pot += (R - curve.RealReserve(t.Params, t.Sold)) / 99
	}
	return curve.PlanGraduation(t.Params, R, pot, EstGraduationCostUgnot)
}

// ScoreInput builds the scanner input for a Tapster token entirely from
// on-chain state (spec 24.9.4 point 2).
func ScoreInput(symbol string) score.Input {
	t := mustGet(symbol)
	bps := t.Tax.Current(now())
	top10, creatorBal := holderStats(t)
	return score.Input{
		BuyTaxBps:          bps,
		SellTaxBps:         bps,
		CanSell:            true, // Sell has no blocking state (see Sell)
		MintRenounced:      true, // only the curve mints
		NoDangerousAdmin:   true, // no admin functions exist
		CreatorPublic:      true,
		LPLocked:           true, // bonding fund has no withdraw path
		HasLiquidity:       curve.RealReserve(t.Params, t.Sold) > 0,
		GraduatedOrCurve:   true,
		TaxLockedOrRuled:   true, // taxpolicy rules or locked
		NoTransferTax:      true,
		Top10Bps:           int(top10 * 10_000 / t.Params.Supply),
		CreatorBps:         int(creatorBal * 10_000 / t.Params.Supply),
		SourceMatchesBlock: true,
		MetadataOnChain:    t.Links.X != "" || t.Links.Telegram != "" || t.Links.Website != "",
		NoScamPattern:      true,
	}
}

// Score evaluates a Tapster token on-chain.
func Score(symbol string) score.Result {
	return score.Evaluate(ScoreInput(symbol))
}

// holderStats returns the sum of the 10 largest bonding-buyer balances and the
// creator's balance. Scans at most maxHoldersScan holders.
func holderStats(t *Launch) (top10, creator int64) {
	var top []int64
	n := 0
	t.holders.Iterate("", "", func(key string, _ any) bool {
		bal := t.Token.BalanceOf(address(key))
		top = insertTop(top, bal, 10)
		n++
		return n >= maxHoldersScan
	})
	for _, b := range top {
		top10 += b
	}
	return top10, t.Token.BalanceOf(t.Creator)
}

func insertTop(top []int64, v int64, n int) []int64 {
	i := len(top)
	for i > 0 && top[i-1] < v {
		i--
	}
	if i >= n {
		return top
	}
	top = append(top, 0)
	copy(top[i+1:], top[i:])
	top[i] = v
	if len(top) > n {
		top = top[:n]
	}
	return top
}

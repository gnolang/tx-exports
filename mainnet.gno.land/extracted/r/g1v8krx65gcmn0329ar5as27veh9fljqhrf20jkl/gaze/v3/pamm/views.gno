package pamm

import (
	"strconv"
	"strings"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/shares"
)

// MarketView is a copy of the market state for callers outside the realm.
type MarketView struct {
	Id               string
	NoId             string
	Creator          address
	Description      string
	Resolver         address
	Collateral       string
	Close            int64
	CanClose         bool
	Resolved         bool
	Outcome          bool
	CollateralLocked *uint256.Uint
	YesSupply        *uint256.Uint
	NoSupply         *uint256.Uint
}

// MarketInfo returns a view of one market.
func MarketInfo(marketId string) MarketView {
	m := getMarket(marketId)
	return MarketView{
		Id:               m.Id,
		NoId:             m.NoId,
		Creator:          m.Creator,
		Description:      m.Description,
		Resolver:         m.Resolver,
		Collateral:       m.Collateral,
		Close:            m.Close,
		CanClose:         m.CanClose,
		Resolved:         m.Resolved,
		Outcome:          m.Outcome,
		CollateralLocked: m.CollateralLocked.Clone(),
		YesSupply:        shares.TotalSupply(m.Id),
		NoSupply:         shares.TotalSupply(m.NoId),
	}
}

// DescriptionOf returns the market description.
func DescriptionOf(marketId string) string {
	return getMarket(marketId).Description
}

// CloseOf returns the market close time.
func CloseOf(marketId string) int64 {
	return getMarket(marketId).Close
}

// ResolvedOf reports resolution state and outcome.
func ResolvedOf(marketId string) (bool, bool) {
	m := getMarket(marketId)
	return m.Resolved, m.Outcome
}

// CollateralOf returns the collateral denom.
func CollateralOf(marketId string) string {
	return getMarket(marketId).Collateral
}

// ResolverOf returns the resolver address.
func ResolverOf(marketId string) address {
	return getMarket(marketId).Resolver
}

// CreatorOf returns the account that opened the market.
func CreatorOf(marketId string) address {
	return getMarket(marketId).Creator
}

// Markets returns up to limit market ids starting at offset.
func Markets(offset, limit int) []string {
	out := []string{}
	for i := offset; i < marketCount && len(out) < limit; i++ {
		id, ok := MarketAt(i)
		if ok {
			out = append(out, id)
		}
	}
	return out
}

// Render shows the market list or one market.
func Render(path string) string {
	var b strings.Builder
	if path == "" {
		b.WriteString("# Gaze collateralized markets\n\n")
		b.WriteString("markets: " + strconv.Itoa(marketCount) + "\n\n")
		for i := 0; i < marketCount; i++ {
			id, _ := MarketAt(i)
			m := getMarket(id)
			status := "open"
			if m.Resolved {
				status = "resolved " + boolString(m.Outcome)
			}
			b.WriteString("- " + m.Description + "\n")
			b.WriteString("  id: " + id + "\n")
			b.WriteString("  status: " + status + "\n")
			b.WriteString("  locked: " + m.CollateralLocked.String() + " " + m.Collateral + "\n")
			b.WriteString("  yes supply: " + shares.TotalSupply(m.Id).String() + "\n")
			b.WriteString("  no supply: " + shares.TotalSupply(m.NoId).String() + "\n")
		}
		return b.String()
	}
	m := getMarket(path)
	b.WriteString("# " + m.Description + "\n\n")
	b.WriteString("- yes id: " + m.Id + "\n")
	b.WriteString("- no id: " + m.NoId + "\n")
	b.WriteString("- creator: " + m.Creator.String() + "\n")
	b.WriteString("- resolver: " + m.Resolver.String() + "\n")
	b.WriteString("- collateral: " + m.Collateral + "\n")
	b.WriteString("- close: " + strconv.FormatInt(m.Close, 10) + "\n")
	b.WriteString("- resolved: " + boolString(m.Resolved) + "\n")
	b.WriteString("- locked: " + m.CollateralLocked.String() + "\n")
	b.WriteString("- yes supply: " + shares.TotalSupply(m.Id).String() + "\n")
	b.WriteString("- no supply: " + shares.TotalSupply(m.NoId).String() + "\n")
	b.WriteString("- implied yes odds bps: " + math.FormatI64(ImpliedYesOdds(m.Id)) + "\n")
	return b.String()
}

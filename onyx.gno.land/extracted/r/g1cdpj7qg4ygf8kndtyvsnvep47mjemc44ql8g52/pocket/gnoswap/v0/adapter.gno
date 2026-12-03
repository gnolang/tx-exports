// Package gnoswap reports what an address can collect on GnoSwap: governance
// staking rewards, LP fees, and staking rewards on positions.
//
// It registers itself with the Pocket hub at deploy time. GnoSwap has no
// on-chain "positions of owner" index, so position IDs arrive as hints from
// the Pocket app, which finds them with the indexer. Every hinted position is
// checked against its real owner before anything is shown.
package gnoswap

import (
	"strconv"
	"strings"

	claimable "gno.land/p/g1cdpj7qg4ygf8kndtyvsnvep47mjemc44ql8g52/pocket/claimable/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/g1cdpj7qg4ygf8kndtyvsnvep47mjemc44ql8g52/pocket/hub/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	// MaxPositions bounds the GnoSwap reads one page can trigger.
	MaxPositions = 20

	gnsKey    = "gno.land/r/gnoswap/gns.GNS"
	wugnotKey = "gno.land/r/gnoland/wugnot.wugnot"

	govPath      = "/r/gnoswap/gov/staker"
	positionPath = "/r/gnoswap/position"
	stakerPath   = "/r/gnoswap/staker"
)

// rd is the GnoSwap reader. Tests replace it with a fake.
var rd reader = liveReader{}

type source struct{}

func init(cur realm) {
	hub.Register(cross(cur), &source{})
}

func (*source) Name() string { return "GnoSwap" }

// Pending lists governance rewards for owner, plus fees and staking rewards
// for every hinted position that owner really owns.
func (*source) Pending(owner address, hints []string) []claimable.Item {
	items := governanceItems(owner)
	for _, id := range positionIDs(hints) {
		items = append(items, positionItems(owner, id)...)
	}
	return items
}

func governanceItems(owner address) []claimable.Item {
	emission, fees, err := rd.GovClaimable(owner)
	if err != nil {
		return nil
	}
	items := []claimable.Item{}
	if emission > 0 {
		items = append(items, item("Governance staking reward", gnsKey, emission,
			govPath+"$help&func=CollectEmissionReward"))
	}
	for _, key := range sortedKeys(fees) {
		if amt := fees[key]; amt > 0 {
			items = append(items, item("Governance protocol fees", key, amt,
				govPath+"$help&func=CollectProtocolFeeReward&tokenPath="+key))
		}
	}
	return items
}

// positionItems reads one position. A failing GnoSwap read drops only that
// position instead of the whole source.
func positionItems(owner address, id uint64) (items []claimable.Item) {
	defer func() {
		if r := recover(); r != nil {
			items = nil
		}
	}()
	staked := rd.IsStaked(id)
	var holder address
	var err error
	if staked {
		holder, err = rd.DepositOwner(id)
	} else {
		holder, err = rd.PositionOwner(id)
	}
	if err != nil || holder != owner {
		return nil
	}
	idStr := strconv.FormatUint(id, 10)
	label := "position #" + idStr

	poolKey, err := rd.PoolKey(id)
	if err == nil {
		if token0, token1, ok := splitPoolKey(poolKey); ok {
			fee0, fee1, err := rd.UnclaimedFee(id)
			if err == nil {
				action := positionPath + "$help&func=CollectFee&positionId=" + idStr
				if amt, ok := parseAmount(fee0); ok && amt > 0 {
					items = append(items, item("LP fees, "+label, token0, amt, action))
				}
				if amt, ok := parseAmount(fee1); ok && amt > 0 {
					items = append(items, item("LP fees, "+label, token1, amt, action))
				}
			}
		}
	}
	if !staked {
		return items
	}

	if amt, err := rd.EmissionReward(id); err == nil && amt > 0 {
		items = append(items, item("Staking reward, "+label, gnsKey, amt,
			stakerPath+"$help&func=CollectEmissionReward&positionId="+idStr))
	}
	incentives, err := rd.IncentiveIDs(id)
	if err != nil {
		return items
	}
	for _, inc := range incentives {
		amt, err := rd.IncentiveReward(id, inc)
		if err != nil || amt <= 0 {
			continue
		}
		token, err := rd.IncentiveToken(poolKey, inc)
		if err != nil {
			continue
		}
		items = append(items, item("Incentive reward, "+label, token, amt,
			stakerPath+"$help&func=CollectExternalIncentiveReward&positionId="+idStr+"&incentiveId="+inc))
	}
	return items
}

// item builds a claimable item, resolving the symbol and decimals from the
// token registry. Wrapped GNOT is registered with 0 decimals because its
// unit is the ugnot, so it is shown as GNOT with 6 decimals.
func item(label, tokenKey string, amount int64, action string) claimable.Item {
	symbol, decimals := tokenMeta(tokenKey)
	return claimable.Item{
		Label:      label,
		Asset:      tokenKey,
		Symbol:     symbol,
		Amount:     amount,
		Decimals:   decimals,
		ActionPath: action,
	}
}

func tokenMeta(tokenKey string) (string, int) {
	if tokenKey == wugnotKey {
		return "wGNOT", 6
	}
	if tok := lookupToken(tokenKey); tok != nil {
		return tok.GetSymbol(), tok.GetDecimals()
	}
	return fallbackSymbol(tokenKey), 0
}

// fallbackSymbol derives a display symbol from an unregistered token key.
// It only looks at the last path segment, so the dot in "gno.land" is never
// mistaken for a symbol separator: ".../wbubble.BUBBLE" gives "BUBBLE" and
// ".../wbubble" gives "wbubble".
func fallbackSymbol(tokenKey string) string {
	seg := tokenKey[strings.LastIndex(tokenKey, "/")+1:]
	if i := strings.LastIndex(seg, "."); i >= 0 && i < len(seg)-1 {
		return seg[i+1:]
	}
	if seg == "" {
		return tokenKey
	}
	return seg
}

// lookupToken is a variable so tests can run without a populated registry.
var lookupToken = func(key string) *grc20.Token { return grc20reg.Get(key) }

// splitPoolKey parses "token0:token1:fee".
func splitPoolKey(key string) (string, string, bool) {
	parts := strings.Split(key, ":")
	if len(parts) != 3 || parts[0] == "" || parts[1] == "" {
		return "", "", false
	}
	return parts[0], parts[1], true
}

// parseAmount converts GnoSwap's uint256 decimal strings, rejecting values
// that do not fit in int64.
func parseAmount(s string) (int64, bool) {
	v, err := strconv.ParseInt(s, 10, 64)
	if err != nil || v < 0 {
		return 0, false
	}
	return v, true
}

// positionIDs parses hints as position IDs, skipping junk and duplicates,
// and caps the count.
func positionIDs(hints []string) []uint64 {
	seen := map[uint64]bool{}
	out := []uint64{}
	for _, h := range hints {
		id, err := strconv.ParseUint(h, 10, 64)
		if err != nil || id == 0 || seen[id] {
			continue
		}
		seen[id] = true
		out = append(out, id)
		if len(out) == MaxPositions {
			break
		}
	}
	return out
}

func sortedKeys(m map[string]int64) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	// Insertion sort: maps are small, and output order must be stable.
	for i := 1; i < len(keys); i++ {
		for j := i; j > 0 && keys[j] < keys[j-1]; j-- {
			keys[j], keys[j-1] = keys[j-1], keys[j]
		}
	}
	return keys
}

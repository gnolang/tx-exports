package markets

import (
	"chain"
	"strconv"

	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/resolver"
)

func settlement(m pamm.MarketView) string {
	if m.Resolver == chain.PackageAddress(realmRoot+"resolver") {
		if c, ok := resolver.StorageConditionOf(m.Id); ok {
			return "YES if verified EVM storage value " + comparison(c.Op, c.Threshold.String(), c.Upper.String()) + ". Chain " + number(c.ChainId) + ", block " + number(c.BlockNumber) + ", contract `" + c.Contract + "`, slot `" + c.Slot + "`."
		}
		if c, ok := resolver.TwapConditionOf(m.Id); ok {
			return "YES if the verified time-weighted price (scaled by 10^18) " + comparison(c.Op, c.Threshold.String(), c.Upper.String()) + ". EVM chain " + number(c.ChainId) + ", blocks " + number(c.BlockA) + " and " + number(c.BlockB) + ", contract `" + c.Contract + "`, cumulative slot `" + c.CumulativeSlot + "`, timestamp slot `" + c.TimestampSlot + "`, decimal adjustment " + strconv.FormatInt(c.Decimals, 10) + "."
		}
		if c, ok := resolver.PayoutConditionOf(m.Id); ok {
			return "YES if the verified YES payout fraction (scaled by 10^18) is at least " + c.Threshold.String() + ". EVM chain " + number(c.ChainId) + ", block " + number(c.BlockNumberMin) + " or later, contract `" + c.Contract + "`, condition `" + c.ConditionId + "`."
		}
	}
	return "The listed resolver determines the outcome. No machine-verifiable settlement rule is shown for this market."
}

func number(value uint64) string {
	return strconv.FormatUint(value, 10)
}

func comparison(op resolver.Op, threshold, upper string) string {
	operators := []string{"equals", "is greater than", "is less than", "is at least", "is at most", "does not equal"}
	text := operators[int(op)] + " " + threshold
	if upper != "0" {
		text += " and is at most " + upper
	}
	return text
}

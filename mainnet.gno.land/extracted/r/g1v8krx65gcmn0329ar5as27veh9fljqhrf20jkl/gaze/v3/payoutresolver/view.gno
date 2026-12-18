package payoutresolver

import (
	"strconv"

	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
)

// Render shows the proof rule independently of the already published markets
// directory. Only values from an authenticated binding are interpolated.
func Render(path string) string {
	if path == "" {
		return "# Gaze routed payouts\n\nAppend `:<market ID>` to inspect a Polygon ConditionalTokens binding.\n"
	}
	c, ok := ConditionOf(path)
	if !ok {
		return "No routed payout binding for this market."
	}
	m := pamm.MarketInfo(c.MarketId)
	out := "# Gaze routed payout\n\n" +
		"- Market: `" + c.MarketId + "`\n" +
		"- Requested by: `" + c.Requester + "`\n" +
		"- Legacy Polygon ConditionalTokens (chain 137): `" + Contract + "`\n" +
		"- Condition: `" + c.ConditionId + "`\n" +
		"- Earliest Polygon block: " + strconv.FormatUint(c.BlockNumberMin, 10) + "\n" +
		"- YES if the reported YES payout fraction is at least " + c.Threshold + " / 1000000000000000000.\n"
	if !c.Settled {
		if m.CanClose {
			out += "- A valid payout proof can close trading early.\n"
		}
		return out + "\nNot settled. An unreported payout does not mean NO.\n"
	}
	result := "NO"
	if c.Outcome {
		result = "YES"
	}
	return out + "\nSettled **" + result + "** at Polygon block " + strconv.FormatUint(c.BlockNumber, 10) +
		" with a verified YES payout of " + c.Numerator + "/" + c.Denominator + ".\n"
}

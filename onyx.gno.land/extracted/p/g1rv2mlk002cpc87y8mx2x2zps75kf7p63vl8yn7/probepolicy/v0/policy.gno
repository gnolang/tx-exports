// Package probepolicy is the pure rule check for the Mandate approval probe.
// It holds no state, so any realm can import it.
package probepolicy

// Reason codes returned by Check. An empty string means the spend is allowed.
const (
	OK           = ""
	BadAmount    = "bad_amount"
	OverSpendCap = "over_spend_cap"
	NoRecipient  = "no_recipient"
)

// Check returns OK if a spend of amount (ugnot) to recipient `to` fits under
// perSpendCap, otherwise the first rule that fails.
func Check(perSpendCap int64, to string, amount int64) string {
	if to == "" {
		return NoRecipient
	}
	if amount <= 0 {
		return BadAmount
	}
	if amount > perSpendCap {
		return OverSpendCap
	}
	return OK
}

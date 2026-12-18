package resolver_counter

import (
	"strings"
	"testing"

	"chain"

	target "gno.land/r/g1pymrz428hx9fwat04ahwxe9y9hlvetjw7y0p2t/verdict_counter"
	vinalize "gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/vinalize"
)

const (
	resolverPath = "gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/resolver_counter"
	bettorString = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	question     = "Will the counter reach the threshold when the resolver triggers?"
	testHeight   = int64(100)
)

// The market must carry this package path as its external_report target so
// that only this realm can report into it.
func createExternalMarket(cur realm) uint64 {
	return vinalize.CreateMarket(cross(cur), question, testHeight+10, "external_report", resolverPath, 0)
}

func TestTriggerReportsNoBelowThresholdAndSettles(cur realm, t *testing.T) {
	testing.SetHeight(testHeight)
	testing.SetRealm(testing.NewUserRealm(address(bettorString)))
	testing.IssueCoins(address(bettorString), chain.NewCoins(chain.NewCoin("ugnot", 100)))

	id := createExternalMarket(cur)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5)))
	vinalize.Bet(cross(cur), id, true)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 3)))
	vinalize.Bet(cross(cur), id, false)

	// Trigger before close height: rejected, market stays open.
	testing.SetHeight(testHeight + 1)
	if got := revive(func() { Trigger(cross(cur), id, 3) }); got != "settlement not ready" {
		t.Fatalf("early trigger panic %v, want settlement not ready", got)
	}
	if detail := vinalize.GetMarketJSON(id); !strings.Contains(detail, `"reported":"pending"`) {
		t.Fatalf("early trigger stored a report: %s", detail)
	}

	// At settlement the counter is below the threshold, so the resolver
	// reports no through the real cross-realm call.
	testing.SetHeight(testHeight + 10)
	Trigger(cross(cur), id, target.Count()+1)

	detail := vinalize.GetMarketJSON(id)
	if !strings.Contains(detail, `"reported":"no"`) {
		t.Fatalf("market detail did not record the no report: %s", detail)
	}

	// A second trigger cannot overwrite the first report.
	if got := revive(func() { Trigger(cross(cur), id, target.Count()+1) }); got != "outcome already reported" {
		t.Fatalf("second trigger panic %v, want outcome already reported", got)
	}

	vinalize.Settle(cross(cur), id)
	detail = vinalize.GetMarketJSON(id)
	if !strings.Contains(detail, `"outcome":"no"`) || !strings.Contains(detail, `"status":"resolved"`) {
		t.Fatalf("market did not settle on the reported no: %s", detail)
	}
}

func TestTriggerReportsYesAboveThresholdAndSettles(cur realm, t *testing.T) {
	testing.SetHeight(testHeight)
	testing.SetRealm(testing.NewUserRealm(address(bettorString)))
	testing.IssueCoins(address(bettorString), chain.NewCoins(chain.NewCoin("ugnot", 100)))

	threshold := target.Count() + 2
	for i := 0; i < 3; i++ {
		target.Increment(cross(cur))
	}

	id := createExternalMarket(cur)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5)))
	vinalize.Bet(cross(cur), id, true)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 3)))
	vinalize.Bet(cross(cur), id, false)

	testing.SetHeight(testHeight + 10)
	Trigger(cross(cur), id, threshold)

	detail := vinalize.GetMarketJSON(id)
	if !strings.Contains(detail, `"reported":"yes"`) {
		t.Fatalf("market detail did not record the yes report: %s", detail)
	}

	vinalize.Settle(cross(cur), id)
	detail = vinalize.GetMarketJSON(id)
	if !strings.Contains(detail, `"outcome":"yes"`) || !strings.Contains(detail, `"status":"resolved"`) {
		t.Fatalf("market did not settle on the reported yes: %s", detail)
	}
}

func TestRenderStatesTheRule(t *testing.T) {
	view := Render("")
	for _, want := range []string{"YES", "verdict_counter", "Trigger"} {
		if !strings.Contains(view, want) {
			t.Fatalf("render %q missing %q", view, want)
		}
	}
}

package policy

import (
	"math"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

func samplePolicy(recipient address) Policy {
	return Policy{
		AutoApproveMax:       500_000,
		HardCapMax:           2_000_000,
		WindowBlocks:         100,
		WindowBudget:         2_500_000,
		AllowedRecipients:    []address{recipient},
		EscalateNewRecipient: true,
		AllowedActions:       []string{"ops_spend", "bounty_payout"},
		ExpiryHeight:         1000,
		Frozen:               false,
	}
}

func TestValidate_ValidAndInvalid(t *testing.T) {
	okAddr := testutils.TestAddress("alice")
	p := samplePolicy(okAddr)
	uassert.NoError(t, p.Validate())

	bad1 := p
	bad1.AutoApproveMax = -1
	uassert.Error(t, bad1.Validate())

	bad2 := p
	bad2.HardCapMax = 0
	uassert.Error(t, bad2.Validate())

	bad3 := p
	bad3.AutoApproveMax = p.HardCapMax + 1
	uassert.Error(t, bad3.Validate())

	bad4 := p
	bad4.WindowBlocks = 10
	bad4.WindowBudget = 0
	uassert.Error(t, bad4.Validate())

	bad5 := p
	bad5.HardCapMax = 3_000_000
	bad5.WindowBudget = 2_000_000
	uassert.Error(t, bad5.Validate())

	bad6 := p
	bad6.AllowedRecipients = []address{address("not-an-addr")}
	uassert.Error(t, bad6.Validate())

	bad7 := p
	bad7.AllowedActions = []string{"ops_spend", "   "}
	uassert.Error(t, bad7.Validate())
}

func TestEvaluate_AllowInstantAndExactAutoCap(t *testing.T) {
	alice := testutils.TestAddress("alice")
	p := samplePolicy(alice)
	wt := NewWindowTracker()

	d := Evaluate(p, wt, Request{
		Recipient:     alice,
		Amount:        500_000, // exact AutoApproveMax
		ActionTag:     "ops_spend",
		CurrentHeight: 100,
	})
	uassert.Equal(t, string(OutcomeAllowInstant), string(d.Outcome))
	uassert.Equal(t, ReasonOK, d.ReasonCode)
	uassert.Equal(t, int64(0), d.WindowUsed)
	uassert.Equal(t, int64(2_500_000), d.WindowRemaining)
}

func TestEvaluate_EscalateOverAutoApprove(t *testing.T) {
	alice := testutils.TestAddress("alice")
	p := samplePolicy(alice)
	wt := NewWindowTracker()

	d := Evaluate(p, wt, Request{
		Recipient:     alice,
		Amount:        500_001,
		ActionTag:     "ops_spend",
		CurrentHeight: 100,
	})
	uassert.Equal(t, string(OutcomeEscalatePending), string(d.Outcome))
	uassert.Equal(t, ReasonExceedsAutoApprove, d.ReasonCode)
}

func TestEvaluate_DenyOverHardCap(t *testing.T) {
	alice := testutils.TestAddress("alice")
	p := samplePolicy(alice)
	wt := NewWindowTracker()

	d := Evaluate(p, wt, Request{
		Recipient:     alice,
		Amount:        2_000_001,
		ActionTag:     "ops_spend",
		CurrentHeight: 100,
	})
	uassert.Equal(t, string(OutcomeDeny), string(d.Outcome))
	uassert.Equal(t, ReasonExceedsHardCap, d.ReasonCode)
}

func TestEvaluate_ExactHardCapEscalates(t *testing.T) {
	alice := testutils.TestAddress("alice")
	p := samplePolicy(alice)
	wt := NewWindowTracker()

	d := Evaluate(p, wt, Request{
		Recipient:     alice,
		Amount:        2_000_000,
		ActionTag:     "ops_spend",
		CurrentHeight: 100,
	})
	uassert.Equal(t, string(OutcomeEscalatePending), string(d.Outcome))
	uassert.Equal(t, ReasonExceedsAutoApprove, d.ReasonCode)
}

func TestEvaluate_FrozenOverridesEverything(t *testing.T) {
	alice := testutils.TestAddress("alice")
	p := samplePolicy(alice)
	p.Frozen = true

	d := Evaluate(p, NewWindowTracker(), Request{
		Recipient:     alice,
		Amount:        100,
		ActionTag:     "ops_spend",
		CurrentHeight: 100,
	})
	uassert.Equal(t, string(OutcomeDeny), string(d.Outcome))
	uassert.Equal(t, ReasonPolicyFrozen, d.ReasonCode)
}

func TestEvaluate_ExpiryBoundaryHeights(t *testing.T) {
	alice := testutils.TestAddress("alice")
	p := samplePolicy(alice) // ExpiryHeight = 1000
	wt := NewWindowTracker()

	atExpiry := Evaluate(p, wt, Request{
		Recipient:     alice,
		Amount:        100_000,
		ActionTag:     "ops_spend",
		CurrentHeight: 1000,
	})
	uassert.Equal(t, string(OutcomeAllowInstant), string(atExpiry.Outcome))

	pastExpiry := Evaluate(p, wt, Request{
		Recipient:     alice,
		Amount:        100_000,
		ActionTag:     "ops_spend",
		CurrentHeight: 1001,
	})
	uassert.Equal(t, string(OutcomeDeny), string(pastExpiry.Outcome))
	uassert.Equal(t, ReasonExpired, pastExpiry.ReasonCode)
}

func TestEvaluate_ZeroNegativeAmountAndInvalidRecipient(t *testing.T) {
	alice := testutils.TestAddress("alice")
	p := samplePolicy(alice)
	wt := NewWindowTracker()

	dZero := Evaluate(p, wt, Request{Recipient: alice, Amount: 0, ActionTag: "ops_spend", CurrentHeight: 100})
	uassert.Equal(t, string(OutcomeDeny), string(dZero.Outcome))
	uassert.Equal(t, ReasonInvalidAmount, dZero.ReasonCode)

	dNeg := Evaluate(p, wt, Request{Recipient: alice, Amount: -50, ActionTag: "ops_spend", CurrentHeight: 100})
	uassert.Equal(t, string(OutcomeDeny), string(dNeg.Outcome))
	uassert.Equal(t, ReasonInvalidAmount, dNeg.ReasonCode)

	dBadAddr := Evaluate(p, wt, Request{Recipient: address("bad"), Amount: 100, ActionTag: "ops_spend", CurrentHeight: 100})
	uassert.Equal(t, string(OutcomeDeny), string(dBadAddr.Outcome))
	uassert.Equal(t, ReasonInvalidRecipient, dBadAddr.ReasonCode)
}

func TestEvaluate_ActionAllowlist(t *testing.T) {
	alice := testutils.TestAddress("alice")
	p := samplePolicy(alice)

	d := Evaluate(p, NewWindowTracker(), Request{
		Recipient:     alice,
		Amount:        100_000,
		ActionTag:     "rogue_transfer",
		CurrentHeight: 100,
	})
	uassert.Equal(t, string(OutcomeDeny), string(d.Outcome))
	uassert.Equal(t, ReasonActionNotAllowed, d.ReasonCode)
}

func TestEvaluate_RecipientAllowlistEscalateVsDeny(t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	p := samplePolicy(alice)

	// EscalateNewRecipient = true -> ESCALATE_PENDING
	dEsc := Evaluate(p, NewWindowTracker(), Request{
		Recipient:     bob,
		Amount:        100_000,
		ActionTag:     "ops_spend",
		CurrentHeight: 100,
	})
	uassert.Equal(t, string(OutcomeEscalatePending), string(dEsc.Outcome))
	uassert.Equal(t, ReasonNewRecipientEscalate, dEsc.ReasonCode)

	// EscalateNewRecipient = false -> DENY
	p.EscalateNewRecipient = false
	dDeny := Evaluate(p, NewWindowTracker(), Request{
		Recipient:     bob,
		Amount:        100_000,
		ActionTag:     "ops_spend",
		CurrentHeight: 100,
	})
	uassert.Equal(t, string(OutcomeDeny), string(dDeny.Outcome))
	uassert.Equal(t, ReasonRecipientNotAllowed, dDeny.ReasonCode)
}

func TestEvaluate_SlidingWindowBudgetAndRollover(t *testing.T) {
	alice := testutils.TestAddress("alice")
	p := samplePolicy(alice) // WindowBlocks = 100, WindowBudget = 2_500_000
	wt := NewWindowTracker()

	// Record 2_000_000 at block 100 and 300_000 at block 150 -> used = 2_300_000
	wt.Record(100, 2_000_000, p.WindowBlocks)
	wt.Record(150, 300_000, p.WindowBlocks)

	// At block 199 (100 > 199-100=99), block-100 spend is STILL active.
	// Requesting 250_000 makes projected = 2_550_000 > 2_500_000 -> DENY
	dBlocked := Evaluate(p, wt, Request{
		Recipient:     alice,
		Amount:        250_000,
		ActionTag:     "ops_spend",
		CurrentHeight: 199,
	})
	uassert.Equal(t, string(OutcomeDeny), string(dBlocked.Outcome))
	uassert.Equal(t, ReasonWindowExceeded, dBlocked.ReasonCode)
	uassert.Equal(t, int64(2_300_000), dBlocked.WindowUsed)
	uassert.Equal(t, int64(200_000), dBlocked.WindowRemaining)

	// At block 200 (100 > 200-100=100 is false), block-100 spend rolls off!
	// Active spend is now only 300_000 -> 250_000 passes!
	dAllowed := Evaluate(p, wt, Request{
		Recipient:     alice,
		Amount:        250_000,
		ActionTag:     "ops_spend",
		CurrentHeight: 200,
	})
	uassert.Equal(t, string(OutcomeAllowInstant), string(dAllowed.Outcome))
	uassert.Equal(t, int64(300_000), dAllowed.WindowUsed)
	uassert.Equal(t, int64(2_200_000), dAllowed.WindowRemaining)
}

func TestEvaluate_OverflowProtection(t *testing.T) {
	alice := testutils.TestAddress("alice")
	p := Policy{
		AutoApproveMax: math.MaxInt64,
		HardCapMax:     math.MaxInt64,
		WindowBlocks:   100,
		WindowBudget:   math.MaxInt64,
	}
	wt := NewWindowTracker()
	wt.Record(50, math.MaxInt64-10, 100)

	d := Evaluate(p, wt, Request{
		Recipient:     alice,
		Amount:        20,
		ActionTag:     "ops_spend",
		CurrentHeight: 60,
	})
	uassert.Equal(t, string(OutcomeDeny), string(d.Outcome))
	uassert.Equal(t, ReasonOverflow, d.ReasonCode)
}

func TestHelpers_CSVAndFormat(t *testing.T) {
	a1 := testutils.TestAddress("a1")
	a2 := testutils.TestAddress("a2")
	parsed, err := ParseAddressCSV(" " + a1.String() + " , " + a2.String() + " ")
	urequire.NoError(t, err)
	uassert.Equal(t, 2, len(parsed))
	uassert.Equal(t, a1, parsed[0])
	uassert.Equal(t, a2, parsed[1])

	_, errBad := ParseAddressCSV(a1.String() + ",badaddr")
	uassert.Error(t, errBad)

	tags := ParseTagsCSV(" ops_spend , , bounty_payout ")
	uassert.Equal(t, 2, len(tags))
	uassert.Equal(t, "ops_spend", tags[0])
	uassert.Equal(t, "bounty_payout", tags[1])

	uassert.Equal(t, "1 GNOT", FormatUGNOT(1_000_000))
	uassert.Equal(t, "0.25 GNOT", FormatUGNOT(250_000))
	uassert.Equal(t, "0.000001 GNOT", FormatUGNOT(1))
	uassert.Equal(t, "0 GNOT", FormatUGNOT(0))
}

func TestWindowTracker_CloneIsolation(t *testing.T) {
	wt := NewWindowTracker()
	wt.Record(10, 1000, 50)
	cp := wt.Clone()
	cp.Record(20, 2000, 50)

	uassert.Equal(t, 1, wt.EntriesCount())
	uassert.Equal(t, 2, cp.EntriesCount())
}

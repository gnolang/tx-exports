package splitmath

import "testing"

const (
	addrAlice = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	addrBob   = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	addrCarol = address("g1manfred47kzduec920z88wfr64ylksmdcedlf5")
)

func TestComputePayoutsExactAndDustFree(t *testing.T) {
	recipients := []Recipient{
		{Address: addrAlice, Bps: 3334, Label: "Dev"},
		{Address: addrBob, Bps: 3333, Label: "Design"},
		{Address: addrCarol, Bps: 3333, Label: "QA"},
	}

	payouts, err := ComputePayouts(1000, recipients)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}

	var sum int64
	for _, p := range payouts {
		sum += p
	}
	if sum != 1000 {
		t.Fatalf("expected sum 1000, got %d", sum)
	}
	// Remainder must go to highest bps (Alice: 3334).
	if payouts[0] != 334 || payouts[1] != 333 || payouts[2] != 333 {
		t.Fatalf("unexpected distribution: %v", payouts)
	}
}

func TestParseSplitsValid(t *testing.T) {
	spec := addrAlice.String() + ":6000:Core Dev," + addrBob.String() + ":4000:Product Design"
	recs, err := ParseSplits(spec)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if len(recs) != 2 {
		t.Fatalf("expected 2 recipients, got %d", len(recs))
	}
	if recs[0].Label != "Core Dev" || recs[1].Bps != 4000 {
		t.Fatalf("unexpected parsed values: %+v", recs)
	}
}

func TestValidateSplitsRejectsInvalid(t *testing.T) {
	// Sum != 10000
	if err := ValidateSplits([]Recipient{{Address: addrAlice, Bps: 5000}}); err != ErrBpsSumMismatch {
		t.Fatalf("expected ErrBpsSumMismatch, got %v", err)
	}
	// Duplicate address
	if err := ValidateSplits([]Recipient{
		{Address: addrAlice, Bps: 5000},
		{Address: addrAlice, Bps: 5000},
	}); err != ErrDuplicateAddress {
		t.Fatalf("expected ErrDuplicateAddress, got %v", err)
	}
	// Invalid address
	if err := ValidateSplits([]Recipient{{Address: address("not-an-address"), Bps: 10000}}); err != ErrInvalidAddress {
		t.Fatalf("expected ErrInvalidAddress, got %v", err)
	}
}

func TestFormatBps(t *testing.T) {
	if got := FormatBps(6000); got != "60%" {
		t.Fatalf("expected 60%%, got %s", got)
	}
	if got := FormatBps(3334); got != "33.34%" {
		t.Fatalf("expected 33.34%%, got %s", got)
	}
	if got := FormatBps(505); got != "5.05%" {
		t.Fatalf("expected 5.05%%, got %s", got)
	}
}

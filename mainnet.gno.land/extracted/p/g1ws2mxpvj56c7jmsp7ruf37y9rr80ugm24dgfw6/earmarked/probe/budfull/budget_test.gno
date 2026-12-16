package budfull

import (
	"encoding/base64"
	"strings"
	"testing"
)

func TestLedgerConservesFunds(t *testing.T) {
	ledger := Ledger{}.Fund(1000000).Reserve(600000).Reserve(300000)
	checkLedger(t, ledger, Ledger{Funded: 1000000, Available: 100000, Reserved: 900000})
	ledger = ledger.Approve(300000).Pay(300000).Approve(600000).Reserve(100000)
	checkLedger(t, ledger, Ledger{Funded: 1000000, Reserved: 100000, Claimable: 600000, Paid: 300000})
	ledger = ledger.Release(100000).RefundAvailable()
	checkLedger(t, ledger, Ledger{Funded: 1000000, Claimable: 700000, Paid: 300000})
	ledger = ledger.Pay(100000).Pay(600000)
	checkLedger(t, ledger, Ledger{Funded: 1000000, Paid: 1000000})

	// Refund, Lapse, and Absorb conserve individually and across buckets.
	earmark := Ledger{}.Fund(300).Refund(100).Reserve(150)
	checkLedger(t, earmark, Ledger{Funded: 300, Available: 50, Reserved: 150, Paid: 100})
	general := Ledger{}.Fund(500)
	earmark = earmark.Lapse(150)
	general = general.Absorb(150)
	checkLedger(t, earmark, Ledger{Funded: 150, Available: 50, Paid: 100})
	checkLedger(t, general, Ledger{Funded: 650, Available: 650})
}

func TestPeriodAndDeadlineBoundaries(t *testing.T) {
	if PeriodAt(119, 100, 20) != 0 || PeriodAt(120, 100, 20) != 1 || PeriodAt(140, 100, 20) != 2 {
		t.Fatal("period must change at its first height")
	}
	CheckDeadline(100, 120, 20)
	expectPanic(t, func() { CheckDeadline(100, 100, 20) })
	expectPanic(t, func() { CheckDeadline(100, 121, 20) })
}

func TestInvalidLedgerTransitions(t *testing.T) {
	expectPanic(t, func() { Ledger{}.Fund(0) })
	expectPanic(t, func() { Ledger{}.Reserve(1) })
	expectPanic(t, func() { Ledger{}.Approve(1) })
	expectPanic(t, func() { Ledger{}.Release(1) })
	expectPanic(t, func() { Ledger{}.Pay(1) })
	expectPanic(t, func() { Ledger{}.Refund(1) })
	expectPanic(t, func() { Ledger{}.Refund(0) })
	expectPanic(t, func() { Ledger{}.Lapse(1) })
	expectPanic(t, func() { Ledger{}.Lapse(0) })
	expectPanic(t, func() { Ledger{}.Absorb(0) })
	expectPanic(t, func() { Add(maxInt64, 1) })
	expectPanic(t, func() { Subtract(1, 2) })
	expectPanic(t, func() { Ledger{Funded: 1}.AssertConserved() })
	expectPanic(t, func() { Ledger{Available: -1}.AssertConserved() })
	expectPanic(t, func() { Ledger{Available: maxInt64, Paid: 1}.AssertConserved() })
}

func TestAddressAndEvidenceValidation(t *testing.T) {
	RequireAddress(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"))
	RequireDigest("29b3d9914b5af7272b4a89af0a9427ff6dc8ee75cf28739414fc2a46372fd38f")
	expectPanic(t, func() { RequireAddress(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf6")) })
	expectPanic(t, func() { RequireDigest("invalid") })
}

func TestEvidenceCommitmentBindsContext(t *testing.T) {
	proof := "29b3d9914b5af7272b4a89af0a9427ff6dc8ee75cf28739414fc2a46372fd38f"
	a := EvidenceCommitment(1, "maintenance", 1, proof)
	RequireDigest(a)
	if a != "af6e7ac623f3374bf6d6574cd145ed9aa4296aed085d165725c76e7dc96be0e6" {
		t.Fatalf("client-compatible commitment changed: %s", a)
	}
	if a == EvidenceCommitment(2, "maintenance", 1, proof) ||
		a == EvidenceCommitment(1, "micro-grants", 1, proof) ||
		a == EvidenceCommitment(1, "maintenance", 2, proof) {
		t.Fatal("evidence commitment did not bind the context")
	}
}

func TestMulDivEdges(t *testing.T) {
	if MulDiv(maxInt64, maxInt64, maxInt64) != maxInt64 {
		t.Fatal("MulDiv(maxInt64, maxInt64, maxInt64) must equal maxInt64")
	}
	if MulDiv(0, maxInt64, 1) != 0 || MulDiv(maxInt64, 0, 1) != 0 || MulDiv(0, 0, 1) != 0 {
		t.Fatal("MulDiv with zero numerator must return 0")
	}
	if MulDiv(3, 5, 100) != 0 {
		t.Fatal("MulDiv with denominator larger than product must floor to 0")
	}
	if MulDiv(10, 7, 3) != 23 {
		t.Fatal("MulDiv must floor")
	}
	if MulDiv(maxInt64-1, maxInt64, maxInt64) != maxInt64-1 {
		t.Fatal("MulDiv near maxInt64 lost precision")
	}
	expectPanic(t, func() { MulDiv(-1, 1, 1) })
	expectPanic(t, func() { MulDiv(1, -1, 1) })
	expectPanic(t, func() { MulDiv(1, 1, -1) })
	expectPanic(t, func() { MulDiv(1, 1, 0) })
	expectPanic(t, func() { MulDiv(0, 0, 0) })
	expectPanic(t, func() { MulDiv(maxInt64, 2, 1) })
	expectPanic(t, func() { MulDiv(maxInt64, maxInt64, 1) })
	expectPanic(t, func() { MulDiv(maxInt64, 3, 2) })
}

func TestSpendCheckGuardrails(t *testing.T) {
	tests := []struct {
		name      string
		earmark   int64
		general   int64
		elsewhere int64
		amount    int64
		itemCap   int64
		cap       int64
		used      int64
		floor     int64
		breach    bool
		want      SpendCheck
	}{
		{"pass at limit", 0, 100, 0, 90, 100, 100, 0, 10, false, SpendCheck{true, 90, 100, 90, 0, "", 100, 100, 90, 0, 90, 0}},
		{"floor", 0, 100, 0, 91, 100, 100, 0, 10, false, SpendCheck{false, 91, 100, 90, 1, "reserve_floor", 100, 100, 90, 0, 90, 0}},
		{"cash", 0, 100, 0, 101, 200, 200, 0, 10, false, SpendCheck{false, 101, 100, 90, 11, "shared_balance", 200, 200, 90, 0, 90, 0}},
		{"item", 0, 100, 0, 75, 50, 200, 0, 10, false, SpendCheck{false, 75, 100, 50, 25, "item_cap", 50, 200, 90, 0, 90, 0}},
		{"period", 0, 100, 0, 75, 99, 100, 40, 10, false, SpendCheck{false, 75, 100, 60, 15, "period_cap", 99, 60, 90, 0, 90, 0}},
		{"breach", 0, 100, 0, 99, 200, 200, 0, 10, true, SpendCheck{true, 99, 100, 100, 0, "", 200, 200, 100, 0, 100, 0}},
		{"tie", 0, 100, 0, 76, 75, 80, 5, 25, false, SpendCheck{false, 76, 100, 75, 1, "item_cap", 75, 75, 75, 0, 75, 0}},
		{"floor above cash", 0, 100, 0, 1, 75, 80, 5, 110, false, SpendCheck{false, 1, 100, 0, 1, "reserve_floor", 75, 75, 0, 0, 0, 0}},
		{"period already over cap", 0, 100, 0, 1, 75, 2, 5, 0, false, SpendCheck{false, 1, 100, 0, 1, "period_cap", 75, 0, 100, 0, 100, 0}},
		{"earmark bypasses floor", 40, 50, 0, 40, 200, 200, 0, 80, false, SpendCheck{true, 40, 90, 40, 0, "", 200, 200, 40, 40, 0, 0}},
		{"earmark plus general above floor", 40, 100, 30, 60, 200, 200, 0, 80, false, SpendCheck{true, 60, 140, 60, 0, "", 200, 200, 60, 40, 20, 30}},
		{"earmark blocked by floor", 40, 100, 30, 61, 200, 200, 0, 80, false, SpendCheck{false, 61, 140, 60, 1, "reserve_floor", 200, 200, 60, 40, 20, 30}},
		{"earmarked elsewhere", 40, 100, 30, 160, 200, 200, 0, 80, false, SpendCheck{false, 160, 140, 60, 100, "earmarked_elsewhere", 200, 200, 60, 40, 20, 30}},
		{"earmarked elsewhere at boundary", 0, 100, 50, 150, 200, 200, 0, 0, false, SpendCheck{false, 150, 100, 100, 50, "earmarked_elsewhere", 200, 200, 100, 0, 100, 50}},
		{"shared balance beyond elsewhere", 0, 100, 50, 151, 200, 200, 0, 0, false, SpendCheck{false, 151, 100, 100, 51, "shared_balance", 200, 200, 100, 0, 100, 50}},
	}
	for _, test := range tests {
		got := EvaluateSpend(test.earmark, test.general, test.elsewhere, test.floor, test.breach, test.itemCap, test.cap, test.used, test.amount)
		if got != test.want {
			t.Errorf("%s: got %+v, want %+v", test.name, got, test.want)
		}
	}
	expectPanic(t, func() { EvaluateSpend(0, 100, 0, 10, false, 100, 100, 0, 0) })
	expectPanic(t, func() { EvaluateSpend(-1, 100, 0, 10, false, 100, 100, 0, 1) })
	expectPanic(t, func() { EvaluateSpend(0, 100, -1, 10, false, 100, 100, 0, 1) })
	expectPanic(t, func() { EvaluateSpend(0, 100, 0, -1, false, 100, 100, 0, 1) })
}

func TestLaneNameMemoAndPaths(t *testing.T) {
	for _, lane := range []string{"a", "micro-grants_2", "a" + strings.Repeat("z", 31)} {
		RequireLaneName(lane)
	}
	for _, lane := range []string{"", "refund", "period", "check", "donor", "earmark", "general", "page", "Élan", "Upper", "1lane", "some/lane", "a" + strings.Repeat("z", 32)} {
		expectPanic(t, func() { RequireLaneName(lane) })
	}
	RequireMemo("")
	RequireMemo("Café & tools")
	RequireMemo(strings.Repeat("é", 40))
	for _, memo := range []string{"new\nline", "new\rline", "with\tcontrol", "bidi\u202e", "separated\u2028", "bad\xff", "a|b", "a[b]", "<b>", strings.Repeat("é", 41)} {
		expectPanic(t, func() { RequireMemo(memo) })
	}
	if program, item := ParsePolicyViewPath(":12/34"); program != 12 || item != 34 {
		t.Fatal("policy item route was not parsed")
	}
	if program, item := ParsePolicyViewPath("12"); program != 12 || item != 0 {
		t.Fatal("policy program route was not parsed")
	}
	for _, path := range []string{"", "-1/2", "1/0", "1/2/3", "1/abc"} {
		if program, _ := ParsePolicyViewPath(path); program != 0 {
			t.Errorf("invalid path accepted: %s", path)
		}
	}
}

func TestFormattingAndSVG(t *testing.T) {
	if FormatInt(-1<<63) != "-9,223,372,036,854,775,808" || FormatInt(1000) != "1,000" || FormatInt(0) != "0" {
		t.Fatal("unexpected comma grouping")
	}
	if FormatUGNOT(600000) != "600,000 ugnot (0.60 GNOT)" ||
		FormatUGNOT(1234567) != "1,234,567 ugnot (1.234567 GNOT)" ||
		FormatUGNOT(-1) != "-1 ugnot (-0.000001 GNOT)" {
		t.Fatal("formatting must account for every ugnot")
	}
	ledger := Ledger{}.Fund(100).Reserve(50).Approve(40).Pay(10)
	bar := decodeSVG(t, AllocationBarSVG(ledger, 10, Denom))
	for _, text := range []string{"<svg", "Protected reserve floor", "Claimable", "Paid", "#b45309", "width=\"55\""} {
		if !strings.Contains(bar, text) {
			t.Errorf("allocation SVG missing %s", text)
		}
	}
	decodeSVG(t, AllocationBarSVG(Ledger{}, 200, Denom))
	decodeSVG(t, AllocationBarSVG(Ledger{}.Fund(maxInt64), maxInt64/2, Denom))
	earmarkBar := decodeSVG(t, EarmarkBarSVG(Ledger{}.Fund(100), []NamedLedger{
		{Name: "maintenance", Ledger: Ledger{}.Fund(50)},
		{Name: "reimbursements", Ledger: Ledger{}.Fund(50)},
	}, 20, Denom))
	for _, text := range []string{"<svg", "General", "Reserve floor", "maintenance", "reimbursements"} {
		if !strings.Contains(earmarkBar, text) {
			t.Errorf("earmark SVG missing %s", text)
		}
	}
	decodeSVG(t, EarmarkBarSVG(Ledger{}, nil, 0, Denom))
	meter := decodeSVG(t, CapMeterSVG("Ops & repairs", 5, 10, "#00aa99", Denom, 0))
	if !strings.Contains(meter, "Ops &amp; repairs") || !strings.Contains(meter, "width=\"206\"") ||
		!strings.Contains(meter, "#00aa99") {
		t.Fatal("meter SVG must escape the label and show proportional fill")
	}
}

func TestAssetsAndLaneRoutes(t *testing.T) {
	native := "/" + strings.Repeat("a", 256) + ":" + strings.Repeat("b", 16)
	for _, asset := range []string{Denom, "uother", "ibc/example.hash-0", native, "grc20:work_credit-2"} {
		RequireAsset(asset)
	}
	for _, asset := range []string{"", "ab", "UGNOT", "with space", native + "x", "grc20:", "grc20:UP", "grc20:foo/bar"} {
		expectPanic(t, func() { RequireAsset(asset) })
	}
	if FormatAsset(12345678, "CRED", 3) != "12,345.678 CRED" ||
		FormatAsset(-1200, "CRED", 4) != "-0.12 CRED" ||
		FormatAsset(-1<<63, "CRED", 18) != "-9.223372036854775808 CRED" ||
		FormatAsset(9000, "uother", 0) != "9,000 uother" {
		t.Fatal("asset formatting lost scale, precision, or sign")
	}
	expectPanic(t, func() { FormatAsset(1, "CRED", 19) })
	meter := decodeSVG(t, CapMeterSVG("Budget", 1234, 6000, "059669", "CRED", 2))
	if !strings.Contains(meter, "12.34 / 60 CRED") {
		t.Fatal("cap meter did not use the token precision and symbol")
	}
	if id, lane, item := ParsePolicyLanePath(":12/road-repairs/34"); id != 12 || lane != "road-repairs" || item != 34 {
		t.Fatal("lane item route was not parsed")
	}
	if id, lane, item := ParsePolicyLanePath(":12/road-repairs"); id != 12 || lane != "road-repairs" || item != 0 {
		t.Fatal("lane route was not parsed")
	}
	for _, path := range []string{"12/repairs/0", "12/repairs/2/3", "12/Upper/34", "12//1"} {
		if id, _, _ := ParsePolicyLanePath(path); id != 0 {
			t.Errorf("invalid lane route accepted: %s", path)
		}
	}
}

func decodeSVG(t *testing.T, rendered string) string {
	const prefix = "data:image/svg+xml;base64,"
	start := strings.Index(rendered, prefix)
	if start < 0 || !strings.HasSuffix(rendered, ")") {
		t.Fatalf("expected an inline SVG image, got %s", rendered)
	}
	data, err := base64.StdEncoding.DecodeString(rendered[start+len(prefix) : len(rendered)-1])
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func checkLedger(t *testing.T, actual, expected Ledger) {
	if actual != expected {
		t.Fatalf("ledger got %+v, want %+v", actual, expected)
	}
	actual.AssertConserved()
}

func expectPanic(t *testing.T, run func()) {
	defer func() {
		if recover() == nil {
			t.Error("expected panic")
		}
	}()
	run()
}

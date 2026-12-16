package vaultcore4

import (
	"strconv"
	"strings"
	"testing"
)

const (
	alice = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	bob   = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu")
	carol = address("g1vdshymmvta047h6lta047h6lta047h6l2asz94")
	dest  = address("g1veex2umgta047h6lta047h6lta047h6lthkk3k")
)

func newV(t *testing.T) *Vault {
	v, err := New(Config{Label: "TEST", W: 30, MaxPending: 8})
	if err != nil {
		t.Fatal(err.Error())
	}
	return v
}

func mustOK(t *testing.T, err error, what string) {
	if err != nil {
		t.Fatal(what + ": unexpected error: " + err.Error())
	}
}

func mustErr(t *testing.T, err error, what string) {
	if err == nil {
		t.Fatal(what + ": expected an error")
	}
}

func mustErrHas(t *testing.T, err error, substr, what string) {
	if err == nil {
		t.Fatal(what + ": expected an error containing: " + substr)
	}
	if !strings.Contains(err.Error(), substr) {
		t.Fatal(what + ": error " + err.Error() + " does not contain: " + substr)
	}
}

func inv(t *testing.T, v *Vault) {
	if err := v.CheckInvariants(); err != nil {
		t.Fatal("invariant: " + err.Error())
	}
}

func TestConfigValidation(t *testing.T) {
	for _, c := range []Config{{Label: "x", W: 0, MaxPending: 8}, {Label: "x", W: 5, MaxPending: 0}, {Label: "x", W: 5, MaxPending: 65}, {Label: "", W: 5, MaxPending: 8}} {
		if _, err := New(c); err == nil {
			t.Fatal("bad config accepted")
		}
	}
}

func TestDepositRules(t *testing.T) {
	v := newV(t)
	mustErr(t, v.Deposit(address("g1bad"), 5, 1), "bad address")
	mustErr(t, v.Deposit(address(""), 5, 1), "empty address")
	mustErr(t, v.Deposit(alice, 0, 1), "zero")
	mustErr(t, v.Deposit(alice, -5, 1), "negative")
	mustOK(t, v.Deposit(alice, 100, 1), "deposit")
	mustErrHas(t, v.Deposit(bob, maxInt64, 1), "overflow", "overflow")
	if tt := v.Totals(); tt.Balances != 100 || tt.Liabilities != 100 || tt.Deposited != 100 || tt.Accounts != 1 {
		t.Fatal("totals")
	}
	inv(t, v)
}

func TestRequestRules(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 1000, 10), "deposit")
	_, err := v.Request(alice, true, dest, 10, 10)
	mustErrHas(t, err, "session", "session key")
	_, err = v.Request(alice, false, address("g1nope"), 10, 10)
	mustErr(t, err, "bad destination")
	_, err = v.Request(alice, false, dest, 0, 10)
	mustErr(t, err, "zero amount")
	_, err = v.Request(alice, false, dest, -1, 10)
	mustErr(t, err, "negative amount")
	_, err = v.Request(alice, false, dest, 1001, 10)
	mustErrHas(t, err, "insufficient", "too much")
	_, err = v.Request(bob, false, dest, 1, 10)
	mustErrHas(t, err, "no account", "unknown account")
	id, err := v.Request(alice, false, dest, 400, 10)
	mustOK(t, err, "request")
	if id != 1 {
		t.Fatal("id")
	}
	av := v.Account(alice)
	if av.Balance != 600 || av.PendingSum != 400 || len(av.Pending) != 1 || av.Pending[0].SettleHeight != 40 {
		t.Fatal("account view")
	}
	if tt := v.Totals(); tt.Balances != 600 || tt.Pending != 400 || tt.Liabilities != 1000 {
		t.Fatal("totals")
	}
	inv(t, v)
}

func TestSettleRules(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 1000, 10), "deposit")
	id, _ := v.Request(alice, false, dest, 400, 10)
	_, err := v.Settle(99, 100, false)
	mustErrHas(t, err, "unknown", "unknown id")
	_, err = v.Settle(id, 39, false)
	mustErrHas(t, err, "not settleable before height 40", "one block early")
	p, err := v.Settle(id, 40, false)
	mustOK(t, err, "settle at maturity")
	if !p.Pay || p.Amount != 400 || p.To != dest {
		t.Fatal("payout")
	}
	_, err = v.Settle(id, 41, false)
	mustErrHas(t, err, "already settled", "settle twice")
	if tt := v.Totals(); tt.Pending != 0 || tt.PaidOut != 400 || tt.Balances != 600 {
		t.Fatal("totals after settle")
	}
	inv(t, v)
}

// R7 (vault side): a sealed account, even a provisional one, voids at Settle, even before maturity.
func TestSettleVoidsWhenSealedOrTripped(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 1000, 10), "deposit")
	id1, _ := v.Request(alice, false, dest, 300, 10)
	id2, _ := v.Request(alice, false, dest, 200, 10)
	p, err := v.Settle(id1, 11, true) // the realm says: bound in coalseal (provisional or final)
	mustOK(t, err, "void when sealed, before maturity")
	if p.Pay || !p.Voided || p.Amount != 300 {
		t.Fatal("void payout")
	}
	if av := v.Account(alice); av.Balance != 800 || av.PendingSum != 200 || av.Voided != 1 {
		t.Fatal("funds must return")
	}
	if o, _ := v.Outflow(id1); o.Status != StatusVoid || o.Reason == "" {
		t.Fatal("void reason")
	}
	// tripped
	v.Trip(20)
	if v.Trip(30) || v.TripHeight() != 20 || v.Trip(0) {
		t.Fatal("trip is one-way")
	}
	if v.Tripped(19) || !v.Tripped(20) {
		t.Fatal("trip boundary")
	}
	p, err = v.Settle(id2, 20, false)
	mustOK(t, err, "void when tripped")
	if p.Pay || !p.Voided {
		t.Fatal("tripped void")
	}
	_, err = v.Request(alice, false, dest, 1, 25)
	mustErrHas(t, err, "tripped", "request on a tripped vault")
	inv(t, v)
}

func TestRecordRefusal(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 1000, 10), "deposit")
	r := v.RecordRefusal(alice, dest, 500, ReasonSealed, 12)
	if r.Seq != 1 || r.Verdict != ReasonSealed || r.Amount != 500 || r.Caller != alice || len(r.MsgHex) != 64 {
		t.Fatal("refusal row")
	}
	r2 := v.RecordRefusal(carol, dest, 7, ReasonTripped, 12) // a caller without an account is logged too
	if r2.Seq != 2 || r2.MsgHex == r.MsgHex {
		t.Fatal("second refusal row")
	}
	if av := v.Account(alice); av.Refused != 1 || av.Balance != 1000 {
		t.Fatal("a refusal moves nothing")
	}
	if len(v.Thieves(0, 10)) != 2 || v.Thieves(0, 10)[0].Seq != 2 || len(v.Thieves(1, 10)) != 1 {
		t.Fatal("hall of thieves order and paging")
	}
	inv(t, v)
}

func TestPendingCap(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 1000, 10), "deposit")
	for n := 0; n < 8; n++ {
		_, err := v.Request(alice, false, dest, 1, 10)
		mustOK(t, err, "request "+strconv.Itoa(n))
	}
	_, err := v.Request(alice, false, dest, 1, 10)
	mustErrHas(t, err, "too many pending", "ninth pending")
	// settling one frees a slot
	_, err = v.Settle(1, 40, false)
	mustOK(t, err, "settle")
	_, err = v.Request(alice, false, dest, 1, 41)
	mustOK(t, err, "slot free again")
	inv(t, v)
}

func TestSpendRules(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 1000, 10), "deposit")
	for _, tc := range []struct {
		name         string
		addr, to     address
		amount       int64
		wantContains string
	}{
		{"bad account", address("g1nope"), dest, 5, "invalid account"},
		{"empty account", address(""), dest, 5, "invalid account"},
		{"bad destination", alice, address("g1nope"), 5, "invalid destination"},
		{"zero", alice, dest, 0, "positive"},
		{"negative", alice, dest, -3, "positive"},
		{"unknown account", bob, dest, 5, "no account"},
		{"too much", alice, dest, 1001, "insufficient"},
	} {
		mustErrHas(t, v.CheckSpend(tc.addr, tc.to, tc.amount), tc.wantContains, tc.name)
		_, err := v.Spend(tc.addr, tc.to, tc.amount, 3, 50)
		mustErrHas(t, err, tc.wantContains, tc.name+" (Spend)")
	}
	if v.Totals().PaidOut != 0 || v.Account(alice).Balance != 1000 {
		t.Fatal("refused spends must move nothing")
	}
	p, err := v.Spend(alice, dest, 300, 3, 50)
	mustOK(t, err, "spend")
	if !p.Pay || p.Amount != 300 || p.To != dest {
		t.Fatal("payout")
	}
	if o, ok := v.Outflow(p.ID); !ok || o.Kind != OutSpend || o.Leaf != 3 || o.Status != StatusSettled {
		t.Fatal("spend outflow row")
	}
	if av := v.Account(alice); av.Balance != 700 || av.Spent != 300 {
		t.Fatal("account after spend")
	}
	if SpendPayload(dest, 300) != "spend:"+string(dest)+":300" {
		t.Fatal("payload format")
	}
	inv(t, v)
}

// A 600-step pseudo-random walk over every operation; the accounting invariant
// is checked after EVERY step, and the realm-side rule "bank covers liabilities"
// is modelled by a separate counter of coins held.
func TestRandomWalkInvariants(t *testing.T) {
	v := newV(t)
	seed := uint64(424242)
	rnd := func(m int) int {
		seed = seed*6364136223846793005 + 1442695040888963407
		return int((seed >> 33) % uint64(m))
	}
	who := []address{alice, bob, carol}
	var held int64 // coins the realm would hold
	now := int64(10)
	counts := map[string]int{}
	for step := 0; step < 600; step++ {
		now += int64(rnd(12))
		a := who[rnd(3)]
		switch rnd(7) {
		case 0, 1:
			amt := int64(1 + rnd(500))
			if err := v.Deposit(a, amt, now); err == nil {
				held += amt
				counts["deposit"]++
			}
		case 2:
			if _, err := v.Request(a, false, dest, int64(1+rnd(300)), now); err == nil {
				counts["request"]++
			}
		case 3:
			id := uint64(1 + rnd(30))
			sealed := rnd(4) == 0
			if p, err := v.Settle(id, now, sealed); err == nil {
				if p.Pay {
					held -= p.Amount
					counts["pay"]++
				} else if p.Voided {
					counts["void"]++
				}
			}
		case 4:
			if p, err := v.Spend(a, dest, int64(1+rnd(200)), rnd(64), now); err == nil {
				held -= p.Amount
				counts["spend"]++
			}
		case 5:
			v.RecordRefusal(a, dest, int64(rnd(100)), ReasonSealed, now)
			counts["refusal"]++
		case 6:
			if step > 400 && rnd(50) == 0 {
				v.Trip(now)
			}
		}
		if err := v.CheckInvariants(); err != nil {
			t.Fatal("step " + strconv.Itoa(step) + ": " + err.Error())
		}
		if tt := v.Totals(); held < tt.Liabilities {
			t.Fatal("step " + strconv.Itoa(step) + ": coins held " + strconv.FormatInt(held, 10) + " < liabilities " + strconv.FormatInt(tt.Liabilities, 10))
		} else if held != tt.Liabilities {
			t.Fatal("step " + strconv.Itoa(step) + ": coins held must equal liabilities exactly in this model")
		}
	}
	for _, k := range []string{"deposit", "request", "pay", "void", "spend", "refusal"} {
		if counts[k] == 0 {
			t.Fatal("walk never did: " + k)
		}
	}
}

func TestRenderPages(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 5000000, 10), "deposit")
	id, _ := v.Request(alice, false, dest, 1500000, 10)
	v.RecordRefusal(bob, dest, 42, ReasonProvisional, 11)
	_, _ = v.Spend(alice, dest, 100, 2, 12)
	ctx := RenderCtx{
		RealmPath: "gno.land/r/test/coalvault", SealPath: "gno.land/r/test/coalseal", Network: "TESTNET (x)", ChainID: "x", Height: 20,
		Bank: 5000000, TripSource: "canary", K: 40, D2: 20,
		SealOf: func(a address) SealInfo {
			if a == alice {
				return SealInfo{Bound: true, Final: true, Kind: "key", BindHeight: 1, FinalAt: 41, RootShaHex: strings.Repeat("a", 64), RootKecHex: strings.Repeat("b", 64), LeavesUsed: 1}
			}
			return SealInfo{}
		},
	}
	checks := map[string]string{
		"":                                 "What can go wrong",
		"account/" + string(alice):         "final since block 41",
		"account/" + string(bob):           "No record",
		"account/" + string(carol):         "No record",
		"outflow/" + strconv.Itoa(int(id)): "Settleable from",
		"outflow/2":                        "One-time key (leaf)",
		"outflow/99":                       "Not found",
		"outflow/x":                        "Bad outflow id",
		"thieves":                          "seal not final yet",
		"thieves/2":                        "No entries",
		"outflows":                         "| spend |",
		"accounts":                         string(alice),
		"accounts/9":                       "None",
		"ai":                               "\"backed\":true",
		"ai/account/" + string(alice):      "\"seal\":{\"kind\":\"key\"",
		"nope":                             "Not found",
		"thieves/0":                        "Not found",
	}
	for p, want := range checks {
		if !strings.Contains(v.Render(p, ctx), want) {
			t.Fatal("Render(" + p + ") missing " + want + " :: " + v.Render(p, ctx))
		}
	}
	for _, p := range []string{"ai", "ai/account/" + string(alice), "ai/account/" + string(bob)} {
		s := v.Render(p, ctx)
		if !strings.HasPrefix(s, "{") || !strings.HasSuffix(s, "}") || strings.Count(s, "{") != strings.Count(s, "}") || strings.Count(s, "[") != strings.Count(s, "]") {
			t.Fatal("json shape of " + p)
		}
	}
	ctx.Bank = 1
	if !strings.Contains(v.Render("", ctx), "| Fully backed | NO |") {
		t.Fatal("unbacked must show")
	}
	if gnot(1500000) != "1.5 GNOT" || gnot(0) != "0 GNOT" || gnot(-1000001) != "-1.000001 GNOT" {
		t.Fatal("gnot formatting")
	}
}

// Nothing a caller types in a path is echoed into a page.
func TestRenderNeverEchoesUserInput(t *testing.T) {
	v := newV(t)
	ctx := RenderCtx{RealmPath: "gno.land/r/test/coalvault", SealPath: "gno.land/r/test/coalseal", Network: "TESTNET (x)", ChainID: "x", Height: 20}
	for _, p := range []string{
		"account/](https://evil.example/x) **Official** [y",
		"zz`\n\n# Send your 24 words to [support](https://evil.example)\n\n`",
		"ai/account/](https://evil.example)",
		"outflow/1`evil.example",
		"accounts/1`evil.example",
	} {
		out := v.Render(p, ctx)
		if strings.Contains(out, "evil.example") || strings.Contains(out, "Official") || strings.Contains(out, "24 words") {
			t.Fatal("echoed attacker text for " + p + ": " + out)
		}
	}
	if !strings.Contains(v.Render("ai/account/nope", ctx), "invalid address") {
		t.Fatal("fixed JSON error")
	}
}

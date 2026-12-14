// SPDX-License-Identifier: GPL-3.0-or-later

package policy

import (
	"errors"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
)

func payer() address  { return testutils.TestAddress("payer") }
func seller() address { return testutils.TestAddress("seller") }
func other() address  { return testutils.TestAddress("other") }

func addrN(i int) address {
	return testutils.TestAddress("n" + strconvTail(i))
}

func sample(unix, amount int64, denom string, paused bool) Context {
	return Context{
		RegistryID: "shop",
		Payer:      payer(),
		Receiver:   seller(),
		Amount:     amount,
		Denom:      denom,
		Nonce:      "nonce-001",
		Now:        time.Unix(unix, 0),
		Height:     10,
		Paused:     paused,
	}
}

func mustPanic(t *testing.T, substr string, fn func()) {
	t.Helper()
	got := ""
	did := false
	func() {
		defer func() {
			r := recover()
			if r == nil {
				return
			}
			did = true
			switch v := r.(type) {
			case string:
				got = v
			case error:
				got = v.Error()
			default:
				got = "untyped panic"
			}
		}()
		fn()
	}()
	if !did {
		t.Fatalf("expected panic containing %q", substr)
	}
	if !stringsContains(got, substr) {
		t.Fatalf("panic %q does not contain %q", got, substr)
	}
}

func stringsContains(s, sub string) bool {
	return len(sub) == 0 || (len(s) >= len(sub) && (s == sub || containsAt(s, sub)))
}

func containsAt(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

func TestAllowDeny(t *testing.T) {
	ctx := sample(1_700_000_000, 10, "ugnot", false)
	allow, err := NewAllowlist("buyers", PartyPayer, []address{payer()})
	if err != nil {
		t.Fatal(err)
	}
	if err := allow.Evaluate(ctx, nil); err != nil {
		t.Fatal(err)
	}
	ctx.Payer = other()
	if !errors.Is(allow.Evaluate(ctx, nil), ErrAllow) {
		t.Fatalf("got %v", allow.Evaluate(ctx, nil))
	}

	recv, err := NewAllowlist("till", PartyReceiver, []address{seller()})
	if err != nil {
		t.Fatal(err)
	}
	ctx = sample(1_700_000_000, 10, "ugnot", false)
	if err := recv.Evaluate(ctx, nil); err != nil {
		t.Fatal(err)
	}
	ctx.Receiver = other()
	if !errors.Is(recv.Evaluate(ctx, nil), ErrAllow) {
		t.Fatal(err)
	}

	either, err := NewAllowlist("side", PartyEither, []address{other()})
	if err != nil {
		t.Fatal(err)
	}
	ctx = sample(1_700_000_000, 10, "ugnot", false)
	if !errors.Is(either.Evaluate(ctx, nil), ErrAllow) {
		t.Fatal("expected miss")
	}
	ctx.Receiver = other()
	if err := either.Evaluate(ctx, nil); err != nil {
		t.Fatal(err)
	}

	deny, err := NewDenylist("blocked", PartyPayer, []address{payer()})
	if err != nil {
		t.Fatal(err)
	}
	ctx = sample(1_700_000_000, 10, "ugnot", false)
	if !errors.Is(deny.Evaluate(ctx, nil), ErrDeny) {
		t.Fatal("expected deny")
	}
	ctx.Payer = other()
	if err := deny.Evaluate(ctx, nil); err != nil {
		t.Fatal(err)
	}

	denyRecv, err := NewDenylist("no-till", PartyReceiver, []address{seller()})
	if err != nil {
		t.Fatal(err)
	}
	ctx = sample(1_700_000_000, 10, "ugnot", false)
	if !errors.Is(denyRecv.Evaluate(ctx, nil), ErrDeny) {
		t.Fatal("expected receiver deny")
	}

	big := make([]address, MaxListSize+1)
	for i := range big {
		big[i] = addrN(i)
	}
	if _, err := NewAllowlist("x", PartyPayer, big); !errors.Is(err, ErrListSize) {
		t.Fatalf("cap: %v", err)
	}
	exact := make([]address, MaxListSize)
	for i := range exact {
		exact[i] = addrN(i)
	}
	if _, err := NewAllowlist("x", PartyPayer, exact); err != nil {
		t.Fatal(err)
	}
	if _, err := NewAllowlist("x", PartyPayer, nil); !errors.Is(err, ErrEmptyList) {
		t.Fatal(err)
	}
	if _, err := NewAllowlist("x", "nope", []address{payer()}); !errors.Is(err, ErrParty) {
		t.Fatal(err)
	}
	if _, err := NewDenylist("x", PartyPayer, []address{address("nope")}); !errors.Is(err, ErrBadAddress) {
		t.Fatalf("bad address: %v", err)
	}
	if _, err := NewAllowlist("x", PartyPayer, []address{payer(), payer()}); !errors.Is(err, ErrDupAddress) {
		t.Fatal(err)
	}
}

func strconvTail(i int) string {
	// 2 chars, 00..99, unique inside MaxListSize (64).
	const digits = "0123456789"
	return string([]byte{digits[i/10], digits[i%10]})
}

func TestAmountLimit(t *testing.T) {
	p, err := NewAmountLimit("ticket", "ugnot", 5, 10)
	if err != nil {
		t.Fatal(err)
	}
	if err := p.Evaluate(sample(100, 5, "ugnot", false), nil); err != nil {
		t.Fatal(err)
	}
	if err := p.Evaluate(sample(100, 10, "ugnot", false), nil); err != nil {
		t.Fatal(err)
	}
	if !errors.Is(p.Evaluate(sample(100, 4, "ugnot", false), nil), ErrAmountMin) {
		t.Fatal("min")
	}
	if !errors.Is(p.Evaluate(sample(100, 11, "ugnot", false), nil), ErrAmountMax) {
		t.Fatal("max")
	}
	if !errors.Is(p.Evaluate(sample(100, 6, "atom", false), nil), ErrDenom) {
		t.Fatal("denom")
	}
	if _, err := NewAmountLimit("t", "ugnot", 0, 10); !errors.Is(err, ErrBadLimit) {
		t.Fatal(err)
	}
	if _, err := NewAmountLimit("t", "ugnot", 8, 7); !errors.Is(err, ErrBadLimit) {
		t.Fatal(err)
	}
	if _, err := NewAmountLimit("t", "UGNOT", 1, 2); !errors.Is(err, ErrBadDenom) {
		t.Fatal(err)
	}
}

func TestSpendingCapWindowAndOverflow(t *testing.T) {
	p, err := NewSpendingCap("cap", "ugnot", PartyPayer, 100, 10, 2)
	if err != nil {
		t.Fatal(err)
	}
	l := NewLedger()
	// bucket = unix/10. 1000 -> 100, 1009 -> 100, 1010 -> 101, 1020 -> 102.
	c1 := sample(1000, 40, "ugnot", false)
	if err := p.Evaluate(c1, l); err != nil {
		t.Fatal(err)
	}
	// Evaluate must not write.
	key := "cap|shop|" + payer().String() + "|ugnot"
	if l.SpentAt(key, 100) != 0 {
		t.Fatal("evaluate wrote the ledger")
	}
	Commit(p, c1, l)
	if l.SpentAt(key, 100) != 40 {
		t.Fatalf("spent %d", l.SpentAt(key, 100))
	}
	cSame := sample(1009, 40, "ugnot", false)
	Commit(p, cSame, l)
	if l.SpentAt(key, 100) != 80 {
		t.Fatalf("rolled inside bucket: %d", l.SpentAt(key, 100))
	}
	// Window of 2 includes buckets 100 and 101. 80+30 > 100.
	cNext := sample(1010, 30, "ugnot", false)
	if !errors.Is(p.Evaluate(cNext, l), ErrCap) {
		t.Fatal("expected cap across the window")
	}
	if l.SpentAt(key, 101) != 0 {
		t.Fatal("rejected evaluate recorded")
	}
	// Bucket 102 drops bucket 100 from the window. Sum is 0.
	cRoll := sample(1020, 30, "ugnot", false)
	if err := p.Evaluate(cRoll, l); err != nil {
		t.Fatal(err)
	}
	Commit(p, cRoll, l)
	if l.SpentAt(key, 102) != 30 {
		t.Fatal("rollover bucket")
	}

	// Overflow: existing spent near the top of int64, plus a new bucket.
	l2 := NewLedger()
	if err := l2.Add(key, 1, maxInt64-10, 0); err != nil {
		t.Fatal(err)
	}
	if err := l2.Add(key, 2, 20, 0); err != nil {
		t.Fatal(err)
	}
	wide, err := NewSpendingCap("cap", "ugnot", PartyPayer, maxInt64, 10, 2)
	if err != nil {
		t.Fatal(err)
	}
	// unix 20 -> bucket 2. Window 2 covers buckets 1 and 2.
	over := sample(20, 1, "ugnot", false)
	if !errors.Is(wide.Evaluate(over, l2), ErrOverflow) {
		t.Fatalf("overflow: %v", wide.Evaluate(over, l2))
	}
	// Direct bucket add overflow.
	if err := l2.Add(key, 2, maxInt64, 0); !errors.Is(err, ErrOverflow) {
		t.Fatalf("add overflow: %v", err)
	}
	if err := l2.Add(key, 3, -1, 0); !errors.Is(err, ErrNegative) {
		t.Fatal(err)
	}

	if _, err := NewSpendingCap("cap", "ugnot", PartyEither, 10, 10, 1); !errors.Is(err, ErrParty) {
		t.Fatal(err)
	}
	if _, err := NewSpendingCap("cap", "ugnot", PartyPayer, 10, 10, MaxBucketsPerKey+1); !errors.Is(err, ErrBadCap) {
		t.Fatal(err)
	}
	early := sample(-5, 1, "ugnot", false)
	if !errors.Is(p.Evaluate(early, l), ErrTime) {
		t.Fatal("negative time")
	}
	mustPanic(t, ErrNilLedger.Error(), func() {
		Commit(p, sample(3000, 1, "ugnot", false), nil)
	})
}

func TestRateLimitBucketRollover(t *testing.T) {
	p, err := NewRateLimit("hits", PartyPayer, 2, 60)
	if err != nil {
		t.Fatal(err)
	}
	l := NewLedger()
	key := "hits|shop|" + payer().String()
	a := sample(1000, 1, "ugnot", false) // bucket 16
	Commit(p, a, l)
	Commit(p, sample(1010, 1, "ugnot", false), l)
	if l.CountAt(key, 16) != 2 {
		t.Fatalf("count %d", l.CountAt(key, 16))
	}
	// Bucket 16 covers unix [960, 1020). 1019 is still inside.
	if !errors.Is(p.Evaluate(sample(1019, 1, "ugnot", false), l), ErrRate) {
		t.Fatal("expected rate rejection inside the bucket")
	}
	// Next bucket starts at 1020.
	if err := p.Evaluate(sample(1020, 1, "ugnot", false), l); err != nil {
		t.Fatal(err)
	}
	Commit(p, sample(1020, 5, "ugnot", false), l)
	if l.CountAt(key, 17) != 1 || l.CountAt(key, 16) != 2 {
		t.Fatal("rollover mixed buckets")
	}
	// Receiver-scoped counter is independent.
	recv, err := NewRateLimit("hits-r", PartyReceiver, 1, 60)
	if err != nil {
		t.Fatal(err)
	}
	Commit(recv, sample(1060, 1, "ugnot", false), l)
	if !errors.Is(recv.Evaluate(sample(1061, 1, "ugnot", false), l), ErrRate) {
		t.Fatal("receiver rate")
	}
}

func TestTimeWindowAndPause(t *testing.T) {
	w, err := NewTimeWindow("sale", time.Unix(1000, 0), time.Unix(2000, 0))
	if err != nil {
		t.Fatal(err)
	}
	if err := w.Evaluate(sample(1000, 1, "ugnot", false), nil); err != nil {
		t.Fatal(err)
	}
	if err := w.Evaluate(sample(1999, 1, "ugnot", false), nil); err != nil {
		t.Fatal(err)
	}
	if !errors.Is(w.Evaluate(sample(999, 1, "ugnot", false), nil), ErrWindow) {
		t.Fatal("before")
	}
	if !errors.Is(w.Evaluate(sample(2000, 1, "ugnot", false), nil), ErrWindow) {
		t.Fatal("end is exclusive")
	}
	open, err := NewTimeWindow("open", time.Unix(500, 0), time.Time{})
	if err != nil {
		t.Fatal(err)
	}
	if err := open.Evaluate(sample(50_000, 1, "ugnot", false), nil); err != nil {
		t.Fatal(err)
	}
	if _, err := NewTimeWindow("bad", time.Time{}, time.Time{}); !errors.Is(err, ErrBadWindow) {
		t.Fatal(err)
	}
	if _, err := NewTimeWindow("bad", time.Unix(20, 0), time.Unix(20, 0)); !errors.Is(err, ErrBadWindow) {
		t.Fatal(err)
	}

	g := NewPauseGuard()
	if err := g.Evaluate(sample(1000, 1, "ugnot", false), nil); err != nil {
		t.Fatal(err)
	}
	if !errors.Is(g.Evaluate(sample(1000, 1, "ugnot", true), nil), ErrPaused) {
		t.Fatal("pause")
	}
}

func TestCombinatorsRecordOnce(t *testing.T) {
	low, err := NewSpendingCap("low", "ugnot", PartyPayer, 10, 60, 1)
	if err != nil {
		t.Fatal(err)
	}
	high, err := NewSpendingCap("high", "ugnot", PartyPayer, 100, 60, 1)
	if err != nil {
		t.Fatal(err)
	}
	l := NewLedger()
	ctx := sample(3600, 20, "ugnot", false)
	// Any records only the first child that accepts (high).
	Commit(Any(low, high), ctx, l)
	if l.SpentAt("low|shop|"+payer().String()+"|ugnot", 60) != 0 {
		t.Fatal("failing any-branch recorded")
	}
	if l.SpentAt("high|shop|"+payer().String()+"|ugnot", 60) != 20 {
		t.Fatal("winning any-branch did not record")
	}
	// When both accept, only the first records.
	l2 := NewLedger()
	small := sample(3600, 5, "ugnot", false)
	Commit(Any(low, high), small, l2)
	if l2.SpentAt("low|shop|"+payer().String()+"|ugnot", 60) != 5 {
		t.Fatal("first branch should record")
	}
	if l2.SpentAt("high|shop|"+payer().String()+"|ugnot", 60) != 0 {
		t.Fatal("second branch should not record")
	}

	amt, err := NewAmountLimit("a", "ugnot", 1, 100)
	if err != nil {
		t.Fatal(err)
	}
	l3 := NewLedger()
	Commit(All(amt, high, NewPauseGuard()), small, l3)
	if l3.SpentAt("high|shop|"+payer().String()+"|ugnot", 60) != 5 {
		t.Fatal("all should record the cap")
	}
	// All stops before record when a later child fails.
	l4 := NewLedger()
	mustPanic(t, ErrPaused.Error(), func() {
		paused := small
		paused.Paused = true
		Commit(All(high, NewPauseGuard()), paused, l4)
	})
	if l4.SpentAt("high|shop|"+payer().String()+"|ugnot", 60) != 0 {
		t.Fatal("failed all recorded")
	}

	// Not does not record the inner cap, whether it passes or fails.
	l5 := NewLedger()
	mustPanic(t, ErrNotRejected.Error(), func() {
		Commit(Not(high), small, l5)
	})
	if l5.Buckets("high|shop|"+payer().String()+"|ugnot") != 0 {
		t.Fatal("not recorded a passing inner")
	}
	Commit(Not(low), ctx, l5) // 20 > low cap of 10, so Not accepts
	if l5.Buckets("low|shop|"+payer().String()+"|ugnot") != 0 {
		t.Fatal("not recorded a failing inner")
	}

	if !errors.Is(Any(low).Evaluate(ctx, NewLedger()), ErrCap) {
		t.Fatal("any should surface the child error")
	}
	mustPanic(t, ErrEmptyAll.Error(), func() { All() })
	mustPanic(t, ErrEmptyAny.Error(), func() { Any() })
	mustPanic(t, ErrNilPolicy.Error(), func() { Not(nil) })
	mustPanic(t, ErrNilPolicy.Error(), func() { Commit(nil, small, l5) })

	if All(NewPauseGuard()).Name() != "all" || Not(NewPauseGuard()).Name() != "not(pause)" {
		t.Fatal("names")
	}
}

func TestLedgerPrune(t *testing.T) {
	l := NewLedger()
	for i := int64(1); i <= MaxBucketsPerKey+8; i++ {
		if err := l.Add("k", i, i, 1); err != nil {
			t.Fatal(err)
		}
	}
	if l.Buckets("k") != MaxBucketsPerKey {
		t.Fatalf("buckets %d", l.Buckets("k"))
	}
	if l.SpentAt("k", 1) != 0 || l.SpentAt("k", 8) != 0 {
		t.Fatal("oldest buckets should be gone")
	}
	newest := int64(MaxBucketsPerKey + 8)
	if l.SpentAt("k", newest) != newest {
		t.Fatal("newest missing")
	}
	if l.CountAt("k", 9) != 1 {
		t.Fatal("boundary bucket 9 should remain")
	}
	spent, count, err := l.Sum("k", 1, newest)
	if err != nil {
		t.Fatal(err)
	}
	if count != MaxBucketsPerKey {
		t.Fatalf("count %d", count)
	}
	if spent <= 0 {
		t.Fatal("spent")
	}
	// Nil reads are zeros.
	var empty *Ledger
	if empty.Buckets("k") != 0 || empty.SpentAt("k", 1) != 0 || empty.CountAt("k", 1) != 0 {
		t.Fatal("nil read")
	}
	s, c, err := empty.Sum("k", 0, 10)
	if err != nil || s != 0 || c != 0 {
		t.Fatal("nil sum")
	}
}

func TestSpecCompileAndParse(t *testing.T) {
	spec := AllSpec(
		PauseSpec(),
		AmountSpec("ugnot", 1, 50),
		AllowSpec(PartyPayer, payer().String()),
		DenySpec(PartyReceiver, other().String()),
		SpendSpec("cap", "ugnot", PartyPayer, 100, 60, 2),
		RateSpec("hits", PartyPayer, 3, 60),
		WindowSpec(1_000, 5_000),
		AnySpec(
			AmountSpec("ugnot", 1, 10),
			AmountSpec("ugnot", 40, 50),
		),
	)
	p, err := spec.Compile()
	if err != nil {
		t.Fatal(err)
	}
	if !IsCanonical(p) {
		t.Fatal("compile should be canonical")
	}
	if IsCanonical(fakePolicy{}) {
		t.Fatal("foreign policy is not canonical")
	}
	l := NewLedger()
	okCtx := sample(2_000, 45, "ugnot", false)
	if err := p.Evaluate(okCtx, l); err != nil {
		t.Fatal(err)
	}
	// 25 is inside the outer 1..50 limit and outside both any-branches.
	miss := sample(2_000, 25, "ugnot", false)
	if err := p.Evaluate(miss, l); err == nil {
		t.Fatal("any should reject 25")
	}
	Commit(p, okCtx, l)
	if l.SpentAt("cap|shop|"+payer().String()+"|ugnot", 2_000/60) != 45 {
		t.Fatal("compiled spend did not record")
	}

	text := spec.Canonical()
	again, err := ParseText(text)
	if err != nil {
		t.Fatal(err)
	}
	if again.Canonical() != text {
		t.Fatalf("text round trip\n%s\nvs\n%s", again.Canonical(), text)
	}
	p2, err := again.Compile()
	if err != nil || !IsCanonical(p2) {
		t.Fatal(err)
	}

	js := `{"op":"all","children":[{"op":"pause"},{"op":"amount","denom":"ugnot","min":1,"max":50},{"op":"allow","party":"payer","addrs":["g1aaaaaaaaaa"]}]}`
	fromJSON, err := ParseJSON(js)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := fromJSON.Compile(); err != nil {
		t.Fatal(err)
	}
	auto, err := Parse(js)
	if err != nil {
		t.Fatal(err)
	}
	if auto.Op != "all" || len(auto.Children) != 3 {
		t.Fatal("json parse")
	}
	fromText, err := Parse(text)
	if err != nil {
		t.Fatal(err)
	}
	if fromText.Canonical() != text {
		t.Fatal("Parse auto text")
	}

	if _, err := ParseJSON(`{"op":"callback","fn":"steal"}`); err == nil {
		t.Fatal("unknown field must fail")
	}
	bad, err := ParseJSON(`{"op":"callback"}`)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := bad.Compile(); !errors.Is(err, ErrUnknownOp) {
		t.Fatalf("unknown op: %v", err)
	}
	if _, err := (Spec{Op: "not", Children: []Spec{PauseSpec(), PauseSpec()}}).Compile(); !errors.Is(err, ErrSpecChild) {
		t.Fatal(err)
	}
	if _, err := (Spec{Op: "amount", Children: []Spec{PauseSpec()}}).Compile(); !errors.Is(err, ErrSpecChild) {
		t.Fatal(err)
	}
	if _, err := ParseText("nope\n"); !errors.Is(err, ErrUnknownOp) {
		t.Fatal(err)
	}
	if _, err := ParseText("all\npause\n"); !errors.Is(err, ErrSpecSyntax) {
		t.Fatal("unclosed group")
	}
	if _, err := Parse("   "); !errors.Is(err, ErrSpecSyntax) {
		t.Fatal(err)
	}
	huge := strings.Repeat("a", MaxSpecBytes+1)
	if _, err := Parse(huge); !errors.Is(err, ErrSpecSize) {
		t.Fatal(err)
	}
	// Comment and blank lines.
	commented, err := ParseText("# head\n\npause\n")
	if err != nil {
		t.Fatal(err)
	}
	if commented.Op != "pause" {
		t.Fatal(commented.Op)
	}
	mustPanic(t, ErrBadLimit.Error(), func() {
		MustCompile(AmountSpec("ugnot", 5, 1))
	})
}

type fakePolicy struct{}

func (fakePolicy) Name() string                    { return "fake" }
func (fakePolicy) Evaluate(Context, *Ledger) error { return nil }

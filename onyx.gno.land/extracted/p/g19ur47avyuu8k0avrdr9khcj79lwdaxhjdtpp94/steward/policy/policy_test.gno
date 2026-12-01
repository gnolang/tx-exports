package policy

import (
	"chain"
	"math"
	"strings"
	"testing"
)

const (
	addrAlice   = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	addrBob     = address("g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh")
	addrCharlie = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")
	addrSess1   = address("g1mtmrdmqfu0aryqfl4aw65n35haw2wdjkh5p4cp")
)

type sendRecord struct {
	to  address
	amt int64
}

type fakeBanker struct {
	failNext bool
	sends    []sendRecord
}

func (f *fakeBanker) GetCoins(addr address) chain.Coins        { return nil }
func (f *fakeBanker) GetCoin(addr address, denom string) int64 { return 0 }
func (f *fakeBanker) SendCoins(from, to address, amt chain.Coins) {
	if f.failNext {
		f.failNext = false
		panic("banker insufficient funds")
	}
	f.sends = append(f.sends, sendRecord{to: to, amt: amt.AmountOf("ugnot")})
}
func (f *fakeBanker) TotalCoin(denom string) int64                        { return 0 }
func (f *fakeBanker) IssueCoin(addr address, denom string, amount int64)  {}
func (f *fakeBanker) RemoveCoin(addr address, denom string, amount int64) {}

func assertPanics(t *testing.T, substr string, fn func()) {
	t.Helper()
	var recovered any
	func() {
		defer func() { recovered = recover() }()
		fn()
	}()
	if recovered == nil {
		t.Fatalf("expected panic containing %q, but did not panic", substr)
	}
	var msg string
	switch v := recovered.(type) {
	case string:
		msg = v
	case error:
		msg = v.Error()
	default:
		msg = "non-string panic"
	}
	if substr != "" && !strings.Contains(msg, substr) {
		t.Fatalf("expected panic containing %q, got %q", substr, msg)
	}
}

func TestRuleValidationAndCloning(t *testing.T) {
	valid := Rule{
		MaxPerTx:     100,
		WindowCap:    500,
		WindowBlocks: 10,
		DestMode:     DestAllowlist,
		Allowlist:    []address{addrBob},
		SessionMode:  SessionBounded,
	}
	if err := valid.Validate(); err != nil {
		t.Fatalf("unexpected validation error: %v", err)
	}

	cp := valid.Clone()
	cp.Allowlist[0] = addrCharlie
	if valid.Allowlist[0] != addrBob {
		t.Fatalf("Clone did not isolate Allowlist slice")
	}

	badNeg := valid
	badNeg.MaxPerTx = -1
	if err := badNeg.Validate(); err == nil {
		t.Fatalf("expected negative MaxPerTx to fail validation")
	}

	badEmptyAllow := valid
	badEmptyAllow.Allowlist = nil
	if err := badEmptyAllow.Validate(); err == nil {
		t.Fatalf("expected empty allowlist under DestAllowlist to fail")
	}

	badDup := valid
	badDup.Allowlist = []address{addrBob, addrBob}
	if err := badDup.Validate(); err == nil {
		t.Fatalf("expected duplicate allowlist entry to fail")
	}

	badPerTx := valid
	badPerTx.MaxPerTx = 600
	if err := badPerTx.Validate(); err == nil {
		t.Fatalf("expected MaxPerTx > WindowCap to fail")
	}
}

func TestParseAddressCSV(t *testing.T) {
	addrs, err := ParseAddressCSV(" " + addrBob.String() + " , " + addrCharlie.String() + " , " + addrBob.String() + " ")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if len(addrs) != 2 || addrs[0] != addrBob || addrs[1] != addrCharlie {
		t.Fatalf("unexpected parsed addrs: %v", addrs)
	}
	if FormatAddressCSV(addrs) != addrBob.String()+","+addrCharlie.String() {
		t.Fatalf("unexpected FormatAddressCSV output: %s", FormatAddressCSV(addrs))
	}

	if _, err := ParseAddressCSV("not-an-address"); err == nil {
		t.Fatalf("expected malformed address to return error")
	}
}

func TestRollingWindowAndTxRateLimits(t *testing.T) {
	rule := Rule{
		MaxPerTx:        150,
		WindowCap:       250,
		WindowBlocks:    10,
		MaxTxsPerWindow: 2,
		DestMode:        DestOpen,
	}
	tr := NewWindowTracker(100)
	noSess := SessionContext{IsSession: false}

	// First tx: 100 at height 100 -> EXECUTE, remaining 150.
	d1 := tr.Evaluate(rule, addrBob, 100, 100, 1000, noSess)
	if !d1.Allowed || d1.Action != ActionExecute || d1.WindowRemaining != 150 {
		t.Fatalf("unexpected d1: %+v", d1)
	}
	tr.Record(rule, 100, 100, noSess)

	// Second tx: 100 at height 105 -> EXECUTE, remaining 50, tx count = 2.
	d2 := tr.Evaluate(rule, addrBob, 100, 105, 1025, noSess)
	if !d2.Allowed || d2.Action != ActionExecute || d2.WindowRemaining != 50 || d2.ResetsInBlocks != 5 {
		t.Fatalf("unexpected d2: %+v", d2)
	}
	tr.Record(rule, 100, 105, noSess)

	// Third tx inside same window -> blocked by MaxTxsPerWindow (even for 10).
	d3 := tr.Evaluate(rule, addrBob, 10, 109, 1045, noSess)
	if d3.Allowed || d3.Action != ActionDeny || !strings.Contains(d3.Reason, "tx count") {
		t.Fatalf("expected tx count limit denial, got %+v", d3)
	}

	// Advance to height 110 -> window resets!
	d4 := tr.Evaluate(rule, addrBob, 150, 110, 1050, noSess)
	if !d4.Allowed || d4.Action != ActionExecute || d4.WindowRemaining != 100 {
		t.Fatalf("expected window reset at height 110, got %+v", d4)
	}
	tr.Record(rule, 150, 110, noSess)

	// Remaining in window is 100; trying 120 must fail window spend cap.
	d5 := tr.Evaluate(rule, addrBob, 120, 111, 1055, noSess)
	if d5.Allowed || d5.Action != ActionDeny || !strings.Contains(d5.Reason, "window spend cap") {
		t.Fatalf("expected window spend cap denial, got %+v", d5)
	}
}

func TestAllowlistDenylistAndExpiry(t *testing.T) {
	rule := Rule{
		MaxPerTx:     1000,
		WindowCap:    5000,
		ExpiryHeight: 200,
		DestMode:     DestAllowlist,
		Allowlist:    []address{addrBob, addrCharlie},
		Denylist:     []address{addrCharlie}, // Denylist takes precedence over allowlist.
	}
	tr := NewWindowTracker(100)
	noSess := SessionContext{}

	if d := tr.Evaluate(rule, addrBob, 50, 150, 1000, noSess); !d.Allowed {
		t.Fatalf("expected Bob to be allowed: %+v", d)
	}
	if d := tr.Evaluate(rule, addrAlice, 50, 150, 1000, noSess); d.Allowed || !strings.Contains(d.Reason, "allowlist") {
		t.Fatalf("expected non-allowlisted Alice to be denied: %+v", d)
	}
	if d := tr.Evaluate(rule, addrCharlie, 50, 150, 1000, noSess); d.Allowed || !strings.Contains(d.Reason, "denylisted") {
		t.Fatalf("expected denylisted Charlie to be denied: %+v", d)
	}
	if d := tr.Evaluate(rule, addrBob, 50, 201, 1000, noSess); d.Allowed || !strings.Contains(d.Reason, "expired") {
		t.Fatalf("expected expired mandate to deny: %+v", d)
	}
}

func TestSessionKeyModesAndCaps(t *testing.T) {
	// 1. SessionForbidden rejects any session key.
	forbidRule := Rule{MaxPerTx: 500, WindowCap: 1000, SessionMode: SessionForbidden}
	tr := NewWindowTracker(100)
	sess := SessionContext{PubKeyAddr: addrSess1, ExpiresAt: 2000, IsSession: true}

	if d := tr.Evaluate(forbidRule, addrBob, 100, 100, 1000, sess); d.Allowed || !strings.Contains(d.Reason, "forbidden") {
		t.Fatalf("expected SessionForbidden to deny session tx, got %+v", d)
	}

	// 2. SessionBounded requires non-zero expiry, enforces expiry, per-tx cap, and cumulative cap.
	boundRule := Rule{
		MaxPerTx:        500,
		WindowCap:       1000,
		SessionMode:     SessionBounded,
		SessionPerTxCap: 200,
		SessionTotalCap: 350,
	}

	noExpirySess := SessionContext{PubKeyAddr: addrSess1, ExpiresAt: 0, IsSession: true}
	if d := tr.Evaluate(boundRule, addrBob, 100, 100, 1000, noExpirySess); d.Allowed || !strings.Contains(d.Reason, "non-zero session expiry") {
		t.Fatalf("expected missing expiry to deny, got %+v", d)
	}

	expiredSess := SessionContext{PubKeyAddr: addrSess1, ExpiresAt: 999, IsSession: true}
	if d := tr.Evaluate(boundRule, addrBob, 100, 100, 1000, expiredSess); d.Allowed || !strings.Contains(d.Reason, "expired") {
		t.Fatalf("expected expired session to deny, got %+v", d)
	}

	if d := tr.Evaluate(boundRule, addrBob, 250, 100, 1000, sess); d.Allowed || !strings.Contains(d.Reason, "session per-tx") {
		t.Fatalf("expected session per-tx cap to deny, got %+v", d)
	}

	// Valid bounded spends: 200 + 150 = 350 (ok), then +1 denied.
	d1 := tr.Evaluate(boundRule, addrBob, 200, 100, 1000, sess)
	if !d1.Allowed || d1.SessionRemaining != 150 {
		t.Fatalf("expected first bounded spend allowed with 150 remaining, got %+v", d1)
	}
	tr.Record(boundRule, 200, 100, sess)

	d2 := tr.Evaluate(boundRule, addrBob, 150, 101, 1010, sess)
	if !d2.Allowed || d2.SessionRemaining != 0 {
		t.Fatalf("expected second bounded spend allowed with 0 remaining, got %+v", d2)
	}
	tr.Record(boundRule, 150, 101, sess)

	d3 := tr.Evaluate(boundRule, addrBob, 1, 102, 1020, sess)
	if d3.Allowed || !strings.Contains(d3.Reason, "cumulative cap") {
		t.Fatalf("expected cumulative session cap denial, got %+v", d3)
	}

	// Verify live runtime.GetSessionInfo wrapper returns non-session in unit tests.
	live := CurrentSessionContext()
	if live.IsSession {
		t.Fatalf("expected IsSession=false in non-session unit test")
	}
}

func TestTimelockEscalationAndOverflowSafety(t *testing.T) {
	rule := Rule{
		MaxPerTx:          1000,
		WindowCap:         math.MaxInt64,
		TimelockThreshold: 300,
	}
	tr := NewWindowTracker(100)
	noSess := SessionContext{}

	dExec := tr.Evaluate(rule, addrBob, 300, 100, 1000, noSess)
	if !dExec.Allowed || dExec.Action != ActionExecute {
		t.Fatalf("expected exact threshold to execute immediately: %+v", dExec)
	}
	dLock := tr.Evaluate(rule, addrBob, 301, 100, 1000, noSess)
	if !dLock.Allowed || dLock.Action != ActionTimelock {
		t.Fatalf("expected > threshold to escalate to TIMELOCK: %+v", dLock)
	}

	// Overflow test: WindowSpent near MaxInt64 must deny cleanly without wraparound.
	tr.WindowSpent = math.MaxInt64 - 10
	tr.TotalSpent = math.MaxInt64 - 10
	dOv := tr.Evaluate(rule, addrBob, 100, 100, 1000, noSess)
	if dOv.Allowed || dOv.Action != ActionDeny || !strings.Contains(dOv.Reason, "overflow") {
		t.Fatalf("expected overflow denial, got %+v", dOv)
	}
}

func TestCanonicalBankerAndScopedCapability(t *testing.T) {
	// Fake banker must be rejected by AssertCanonicalBanker and NewScopedCapability.
	assertPanics(t, "canonical", func() {
		AssertCanonicalBanker(&fakeBanker{})
	})

	rule := Rule{
		MaxPerTx:          200,
		WindowCap:         300,
		WindowBlocks:      10,
		TimelockThreshold: 150,
		DestMode:          DestAllowlist,
		Allowlist:         []address{addrBob},
	}

	assertPanics(t, "canonical", func() {
		NewScopedCapability(&fakeBanker{}, addrAlice, "ugnot", rule)
	})

	// Use package-local fakeBanker for deterministic unit testing of ScopedCapability
	// (canonical Banker integration is tested end-to-end in r/.../steward/steward_test.gno).
	fb := &fakeBanker{}
	callerAddr := addrAlice
	h := int64(123)
	sc := &ScopedCapability{
		inner:   fb,
		payer:   callerAddr,
		denom:   "ugnot",
		rule:    rule.Clone(),
		tracker: NewWindowTracker(h),
	}

	// Compliant send succeeds and records spend.
	sc.SendWithContext(addrBob, 120, h, 1000, SessionContext{})
	if sc.RemainingInWindowAt(h) != 180 {
		t.Fatalf("expected 180 remaining, got %d", sc.RemainingInWindowAt(h))
	}
	if len(fb.sends) != 1 || fb.sends[0].to != addrBob || fb.sends[0].amt != 120 {
		t.Fatalf("expected recorded send of 120 to Bob, got %+v", fb.sends)
	}

	// Non-allowlisted target panics and leaves remaining untouched.
	assertPanics(t, "allowlist", func() {
		sc.SendWithContext(addrCharlie, 50, h, 1000, SessionContext{})
	})
	if sc.RemainingInWindowAt(h) != 180 {
		t.Fatalf("expected remaining unchanged at 180, got %d", sc.RemainingInWindowAt(h))
	}

	// Above timelock threshold panics on immediate capability.
	assertPanics(t, "timelock", func() {
		sc.SendWithContext(addrBob, 160, h, 1000, SessionContext{})
	})

	// Rollback test: if inner banker panics on SendCoins, window tracker must roll back.
	fb.failNext = true
	assertPanics(t, "insufficient funds", func() {
		sc.SendWithContext(addrBob, 50, h, 1000, SessionContext{})
	})
	if sc.RemainingInWindowAt(h) != 180 {
		t.Fatalf("expected rollback to preserve 180 remaining, got %d", sc.RemainingInWindowAt(h))
	}

	// Close() is idempotent and blocks subsequent sends.
	sc.Close()
	sc.Close()
	if !sc.Closed() {
		t.Fatalf("expected sc.Closed() == true")
	}
	assertPanics(t, "closed", func() {
		sc.SendWithContext(addrBob, 10, h, 1000, SessionContext{})
	})
}

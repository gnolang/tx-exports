package coalcore3

import (
	"encoding/hex"
	"strings"
	"testing"
)

const (
	alice = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	bob   = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu")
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

func mustInv(t *testing.T, v *Vault) {
	if err := v.CheckInvariants(); err != nil {
		t.Fatal("invariant: " + err.Error())
	}
}

func fill32(c byte) string {
	b := make([]byte, 32)
	for i := range b {
		b[i] = c
	}
	return hex.EncodeToString(b)
}

func TestConfigValidation(t *testing.T) {
	bad := []Config{
		{Label: "x", W: 0, MaxPending: 8}, {Label: "x", W: 30, MaxPending: 0},
		{Label: "x", W: 30, MaxPending: 65}, {Label: "", W: 30, MaxPending: 8},
	}
	for _, c := range bad {
		if _, err := New(c); err == nil {
			t.Fatal("bad config accepted")
		}
	}
	v := newV(t)
	if v.Config().W != 30 || v.TripHeight() != 0 || v.Tripped(1000) {
		t.Fatal("fresh vault state")
	}
}

func TestDepositRequestSettle(t *testing.T) {
	v := newV(t)
	mustErr(t, v.Deposit(alice, 0, 100), "zero deposit")
	mustErr(t, v.Deposit(alice, -5, 100), "negative deposit")
	mustErr(t, v.Deposit(address("nope"), 5, 100), "invalid address")
	mustOK(t, v.Deposit(alice, 1000, 100), "deposit")
	id, err := v.Request(alice, false, bob, 400, 101)
	mustOK(t, err, "request")
	av := v.Account(alice)
	if av.Balance != 600 || av.PendingSum != 400 || len(av.Pending) != 1 {
		t.Fatal("reservation wrong")
	}
	if tot := v.Totals(); tot.Liabilities != 1000 || tot.Pending != 400 {
		t.Fatal("totals wrong")
	}
	_, err = v.Settle(id, 101+29, false)
	mustErr(t, err, "settle before W")
	p, err := v.Settle(id, 101+30, false)
	mustOK(t, err, "settle at W")
	if !p.Pay || p.To != bob || p.Amount != 400 || p.Voided {
		t.Fatal("payout wrong")
	}
	_, err = v.Settle(id, 200, false)
	mustErr(t, err, "double settle")
	_, err = v.Settle(999, 200, false)
	mustErr(t, err, "unknown id")
	if v.Totals().Liabilities != 600 || v.Totals().PaidOut != 400 {
		t.Fatal("after settle totals")
	}
	mustInv(t, v)
}

func TestRequestRules(t *testing.T) {
	v := newV(t)
	_, err := v.Request(alice, false, bob, 1, 100)
	mustErr(t, err, "no account")
	mustOK(t, v.Deposit(alice, 100, 100), "deposit")
	_, err = v.Request(alice, true, bob, 1, 100)
	mustErr(t, err, "session key")
	_, err = v.Request(alice, false, address("bad"), 1, 100)
	mustErr(t, err, "bad destination")
	_, err = v.Request(alice, false, bob, 0, 100)
	mustErr(t, err, "zero amount")
	_, err = v.Request(alice, false, bob, 101, 100)
	mustErr(t, err, "over balance")
	for i := 0; i < 8; i++ {
		_, err = v.Request(alice, false, bob, 1, 100)
		mustOK(t, err, "request within cap")
	}
	_, err = v.Request(alice, false, bob, 1, 100)
	mustErr(t, err, "9th pending")
	if !strings.Contains(err.Error(), "too many pending") {
		t.Fatal("cap message: " + err.Error())
	}
	_, err = v.Settle(1, 130, false)
	mustOK(t, err, "settle 1")
	_, err = v.Request(alice, false, bob, 1, 130)
	mustOK(t, err, "request after a slot freed")
	mustInv(t, v)
}

func TestSealedSettleVoidsImmediately(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 1000, 100), "deposit")
	id, _ := v.Request(alice, false, bob, 900, 101)
	p, err := v.Settle(id, 102, true) // sealed in coalqrc, not even mature
	mustOK(t, err, "settle sealed")
	if p.Pay || !p.Voided || !strings.Contains(p.Reason, "sealed") {
		t.Fatal("must void")
	}
	if v.Account(alice).Balance != 1000 || v.Totals().PaidOut != 0 {
		t.Fatal("funds must return")
	}
	_, err = v.Settle(id, 200, false)
	mustErr(t, err, "settle a voided outflow")
	mustInv(t, v)
}

func TestTripVoidsAllUnsettled(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 1000, 100), "deposit")
	early, _ := v.Request(alice, false, bob, 100, 100)
	late, _ := v.Request(alice, false, bob, 200, 125)
	if v.Trip(0) || v.Trip(-1) || !v.Trip(140) || v.Trip(120) || v.TripHeight() != 140 {
		t.Fatal("trip must be one-way, first positive height sticks")
	}
	if v.Tripped(139) || !v.Tripped(140) {
		t.Fatal("Tripped boundary")
	}
	for _, id := range []uint64{early, late} {
		p, err := v.Settle(id, 141, false)
		mustOK(t, err, "settle after trip")
		if p.Pay || !p.Voided {
			t.Fatal("must be voided after trip")
		}
	}
	if v.Account(alice).Balance != 1000 {
		t.Fatal("voided funds must return")
	}
	_, err := v.Request(alice, false, bob, 1, 141)
	mustErr(t, err, "request after trip")
	mustInv(t, v)
}

func TestRecordRefusal(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(tvAddr00, 5000, 100), "deposit")
	before := v.Totals()
	r := v.RecordRefusal(tvAddr00, tvAtkAddr, 4000, ReasonSealed, 120)
	if r.Kind != KindRequest || r.Caller != tvAddr00 || r.To != tvAtkAddr || r.Amount != 4000 || r.Height != 120 || r.Verdict != ReasonSealed {
		t.Fatal("refusal record")
	}
	// even a caller with no account at all is logged, without creating one
	r2 := v.RecordRefusal(bob, tvAtkAddr, -1, ReasonTripped, 121)
	if r2.Seq != 2 || v.Account(bob).Exists {
		t.Fatal("unknown caller")
	}
	after := v.Totals()
	if after.Liabilities != before.Liabilities || after.PaidOut != 0 || after.Outflows != 0 || after.Thieves != 2 {
		t.Fatal("a refusal must not move or reserve anything")
	}
	if av := v.Account(tvAddr00); av.Balance != 5000 || av.Attempts != 1 || av.Refused != 1 {
		t.Fatal("account counters")
	}
	mustInv(t, v)
}

func TestSpend(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 1000, 100), "deposit")
	mustErr(t, v.CheckSpend(alice, bob, 1001), "over balance")
	mustErr(t, v.CheckSpend(alice, bob, 0), "zero")
	mustErr(t, v.CheckSpend(alice, address("x"), 5), "bad dest")
	mustErr(t, v.CheckSpend(bob, alice, 5), "no account")
	p, err := v.Spend(alice, bob, 300, 3, 110)
	mustOK(t, err, "spend")
	if !p.Pay || p.To != bob || p.Amount != 300 {
		t.Fatal("payout")
	}
	o, _ := v.Outflow(p.ID)
	if o.Kind != OutLamport || o.Leaf != 3 || o.Status != StatusSettled {
		t.Fatal("outflow record")
	}
	if av := v.Account(alice); av.Balance != 700 || av.Spent != 300 {
		t.Fatal("account")
	}
	if SpendPayload(bob, 300) != "spend:"+string(bob)+":300" {
		t.Fatal("payload format")
	}
	mustInv(t, v)
}

func TestPublish(t *testing.T) {
	v := newV(t)
	mustErr(t, v.Publish(tvAddr01, tvPub00, tvPriv00), "pub does not derive addr")
	mustErr(t, v.Publish(tvAddr00, tvPub00, "abc"), "short priv")
	mustErr(t, v.Publish(tvAddr00, "02"+fill32(0), tvPriv00), "not a curve point")
	mustOK(t, v.Publish(tvAddr00, tvPub00, tvPriv00), "publish")
	mustErr(t, v.Publish(tvAddr00, tvPub00, tvPriv00), "republish")
	av := v.Account(tvAddr00)
	if !av.Published || av.PrivHex != tvPriv00 || av.PubHex != tvPub00 {
		t.Fatal("published view")
	}
	if len(v.PublishedAccounts(0, 10)) != 1 || len(v.PublishedAccounts(1, 10)) != 0 || v.Totals().Published != 1 {
		t.Fatal("published list")
	}
}

func TestAttemptNeverPanicsNeverPaysAndDedupes(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(tvAddr00, 5000000, 100), "deposit")
	before := v.Totals()
	r := v.Attempt(alice, tvAddr00, tvAtkAddr, 1000000, 1, tvSigValid1, tvChainID, 101)
	if r.Verdict != VerdictNotPublished {
		t.Fatal("unpublished: " + r.Verdict)
	}
	mustOK(t, v.Publish(tvAddr00, tvPub00, tvPriv00), "publish")
	cases := []struct {
		sig, want string
		amount    int64
	}{
		{"zz", VerdictMalformed, 1000000},
		{"", VerdictMalformed, 1000000},
		{tvSigValid1[:126], VerdictMalformed, 1000000},
		{tvSigValid1 + "00", VerdictMalformed, 1000000},
		{fill32(0) + fill32(0), VerdictBadSig, 1000000},
		{tvSigWrongKey, VerdictBadSig, 1000000},
		{tvSigValid1, VerdictBadSig, 999999},
		{tvSigValid1, VerdictValidRefused, 1000000},
	}
	for _, c := range cases {
		r = v.Attempt(tvAtkAddr, tvAddr00, tvAtkAddr, c.amount, 1, c.sig, tvChainID, 102)
		if r.Verdict != c.want || r.Duplicate {
			t.Fatal("attempt verdict: got " + r.Verdict + " want " + c.want)
		}
	}
	// the same valid message again (replay of the same signature, or another
	// signature over it): same verdict, but stored and counted ONCE
	thieves := v.Totals().Thieves
	for i := 0; i < 5; i++ {
		r = v.Attempt(bob, tvAddr00, tvAtkAddr, 1000000, 1, tvSigValid1, tvChainID, 103+int64(i))
		if r.Verdict != VerdictDuplicate || !r.Duplicate {
			t.Fatal("replay must be flagged duplicate")
		}
	}
	r = v.Attempt(bob, tvAddr00, tvAtkAddr, 1000000, 1, fill32(1)+fill32(2), tvChainID, 110) // junk sig on the seen message
	if !r.Duplicate || v.Totals().Thieves != thieves {
		t.Fatal("duplicate must not add rows")
	}
	// a different nonce is a different message: counted
	r = v.Attempt(bob, tvAddr00, tvAtkAddr, 5, 2, tvSigValid2, tvChainID, 111)
	if r.Verdict != VerdictValidRefused || r.Duplicate || v.Totals().Thieves != thieves+1 {
		t.Fatal("new message must count")
	}
	// garbage target: recorded, no panic
	r = v.Attempt(bob, address("not-an-address"), tvAtkAddr, -5, -1, "", tvChainID, 112)
	if r.Verdict != VerdictNotPublished {
		t.Fatal("garbage target")
	}
	after := v.Totals()
	if after.Liabilities != before.Liabilities || after.PaidOut != 0 || after.Outflows != 0 {
		t.Fatal("Attempt must never move or reserve funds")
	}
	av := v.Account(tvAddr00)
	if av.Attempts != 9 || av.Refused != 2 || av.Balance != 5000000 {
		t.Fatal("account attempt counters")
	}
	rec := v.Thieves(0, 3)
	if len(rec) != 3 || rec[0].Verdict != VerdictNotPublished || rec[1].Verdict != VerdictValidRefused {
		t.Fatal("hall of thieves order")
	}
	if len(v.Thieves(2, 2)) != 2 {
		t.Fatal("paging")
	}
	mustInv(t, v)
}

func TestViewsAreCopies(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 10, 100), "deposit")
	v.Request(alice, false, bob, 3, 100)
	av := v.Account(alice)
	av.Pending[0].Amount = 999999
	av.Pending[0].Status = StatusSettled
	av.Balance = 0
	again := v.Account(alice)
	if again.Pending[0].Amount != 3 || again.Pending[0].Status != StatusPending || again.Balance != 7 {
		t.Fatal("view mutation leaked into state")
	}
	c := v.Config()
	c.W = 1
	if v.Config().W != 30 || v.Account(bob).Exists {
		t.Fatal("config/unknown account")
	}
	mustInv(t, v)
}

// Deterministic pseudo-random walk; conservation and the pending cap after every step.
func TestInvariantRandomWalk(t *testing.T) {
	v := newV(t)
	users := []address{alice, bob, tvAddr01, tvAddr10}
	seed := uint64(0x9e3779b97f4a7c15)
	rnd := func(n int) int {
		seed ^= seed << 13
		seed ^= seed >> 7
		seed ^= seed << 17
		return int(seed % uint64(n))
	}
	now := int64(100)
	var paid int64
	for step := 0; step < 400; step++ {
		u := users[rnd(len(users))]
		switch rnd(6) {
		case 0, 1:
			v.Deposit(u, int64(1+rnd(1000)), now)
		case 2:
			v.Request(u, rnd(10) == 0, users[rnd(len(users))], int64(1+rnd(600)), now)
		case 3:
			p, err := v.Settle(uint64(1+rnd(int(v.nextOut)+1)), now, rnd(7) == 0)
			if err == nil && p.Pay {
				paid += p.Amount
			}
		case 4:
			now += int64(rnd(15))
		case 5:
			if p, err := v.Spend(u, users[rnd(len(users))], int64(1+rnd(100)), rnd(64), now); err == nil {
				paid += p.Amount
			}
		}
		if step == 300 {
			v.Trip(now)
		}
		mustInv(t, v)
	}
	if v.Totals().PaidOut != paid {
		t.Fatal("paid mismatch")
	}
}

func TestRenderSmokeAndPaging(t *testing.T) {
	v := newV(t)
	mustOK(t, v.Deposit(alice, 1500000, 100), "deposit")
	v.Request(alice, false, bob, 500000, 100)
	for i := 0; i < 30; i++ {
		v.RecordRefusal(alice, bob, int64(i), ReasonSealed, 101)
	}
	ctx := RenderCtx{RealmPath: "gno.land/r/x/vault", QrcPath: "gno.land/r/x/coalqrc", Network: "LOCAL/TEST (dev)", ChainID: "dev", Height: 101, Bank: 1500000, TripSource: "test",
		SealOf: func(a address) SealInfo { return SealInfo{Bound: a == alice, Final: true, Kind: "xpub", FinalAt: 99} }}
	home := v.Render("", ctx)
	for _, want := range []string{"1.5 GNOT", "Fully backed | yes", "(/r/x/vault:outflow/1)", "not tripped", "/r/x/coalqrc"} {
		if !strings.Contains(home, want) {
			t.Fatal("home missing " + want)
		}
	}
	if !strings.Contains(v.Render("account/"+string(alice), ctx), "xpub proof, final since block 99") {
		t.Fatal("account page must show the coalqrc seal")
	}
	p1, p2, p3 := v.Render("thieves", ctx), v.Render("thieves/2", ctx), v.Render("thieves/3", ctx)
	if !strings.Contains(p1, "[older](/r/x/vault:thieves/2)") || strings.Contains(p1, "[newer]") ||
		!strings.Contains(p2, "[newer](/r/x/vault:thieves/1)") || strings.Contains(p2, "[older]") || !strings.Contains(p3, "No entries") {
		t.Fatal("thieves paging")
	}
	if !strings.Contains(v.Render("accounts", ctx), "account/") || !strings.Contains(v.Render("outflows", ctx), ":outflow/1)") {
		t.Fatal("accounts/outflows pages")
	}
	ctx.Bank = 1
	if !strings.Contains(v.Render("", ctx), "Fully backed | NO") || !strings.Contains(v.Render("ai", ctx), "\"backed\":false") {
		t.Fatal("must show under-backing honestly")
	}
	if !strings.Contains(v.Render("ai/account/"+string(alice), ctx), "\"pending_sum\":500000") {
		t.Fatal("account json")
	}
	if js("a\"b\\c\n\x01") != "\"a\\\"b\\\\c\\n\\u0001\"" {
		t.Fatal("json escaping")
	}
	if !strings.Contains(v.Render("thieves/x", ctx), "Not found") {
		t.Fatal("bad page")
	}
}

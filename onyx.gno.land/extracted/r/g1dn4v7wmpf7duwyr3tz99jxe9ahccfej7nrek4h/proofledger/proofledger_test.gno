package proofledger

import (
	"crypto/bech32"
	"strings"
	"testing"
)

// testAddr derives a deterministic valid g1 address from a name,
// mirroring gno.land/p/nt/testutils without taking the dependency.
func testAddr(name string) address {
	b := []byte("____________________")
	copy(b[:], name)
	converted, err := bech32.ConvertBits(b, 8, 5, true)
	if err != nil {
		panic(err)
	}
	enc, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

var (
	worker   = testAddr("worker-raish")
	client   = testAddr("client-acme")
	client2  = testAddr("client-globex")
	stranger = testAddr("stranger")
)

func reset() {
	receipts = nil
	profiles = map[string]*Profile{}
	byWorker = map[string][]int{}
}

func as(cur realm, addr address) {
	testing.SetRealm(testing.NewUserRealm(addr))
	_ = cur
}

// mustPanic runs fn and fails the test if it does not panic/abort.
// revive() is Gno's builtin for capturing a panic value, including
// aborts from crossed realm calls — the same mechanism
// gno.land/p/nt/uassert's AbortsWithMessage is built on. Plain
// defer/recover does not catch cross-realm aborts.
func mustPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("%s: expected panic, got none", label)
	}
}

func TestApproveHappyPathAndScore(cur realm, t *testing.T) {
	reset()
	as(cur, worker)
	RegisterProfile(cross(cur), "Raish", "SQL, Python, data cleaning")
	id := CreateReceipt(cross(cur), client,
		"Invoice extraction, March batch", "invoice-extraction",
		"sha256:abc123", "200 invoices to CSV, totals checked",
		200, 9, true)
	if id != 0 {
		t.Fatalf("first receipt id = %d, want 0", id)
	}
	if ScoreOf(worker) != 0 {
		t.Fatalf("pending receipt must score 0, got %d", ScoreOf(worker))
	}

	as(cur, client)
	ApproveReceipt(cross(cur), id, 5)

	// 100 approved + 15 unique client + 100 rating(5x20) + 0 rows(200/1000)
	// + 10 reconciled = 225
	if got := ScoreOf(worker); got != 225 {
		t.Fatalf("score = %d, want 225", got)
	}
	if !strings.Contains(GetReceipt(id), "approved") {
		t.Fatalf("receipt should render approved: %s", GetReceipt(id))
	}
	if !strings.Contains(Render(""), "Raish") {
		t.Fatalf("leaderboard should show worker name:\n%s", Render(""))
	}
	if !strings.Contains(Render("receipt/0"), "Invoice extraction") {
		t.Fatalf("receipt page missing title")
	}
	if !strings.Contains(Render("worker/"+worker.String()), "score: 225") {
		t.Fatalf("worker page missing score:\n%s", Render("worker/"+worker.String()))
	}
}

func TestSelfApprovalImpossible(cur realm, t *testing.T) {
	reset()
	as(cur, worker)
	mustPanic(t, "client == worker", func() {
		CreateReceipt(cross(cur), worker, "x", "other", "fp", "", 0, 0, false)
	})
	mustPanic(t, "empty client", func() {
		CreateReceipt(cross(cur), address(""), "x", "other", "fp", "", 0, 0, false)
	})
}

func TestOnlyClientCanApproveOrDispute(cur realm, t *testing.T) {
	reset()
	as(cur, worker)
	id := CreateReceipt(cross(cur), client, "SQL report", "sql-report", "fp1", "", 1000, 3, true)

	as(cur, stranger)
	mustPanic(t, "stranger approve", func() { ApproveReceipt(cross(cur), id, 5) })
	mustPanic(t, "stranger dispute", func() { DisputeReceipt(cross(cur), id, "nope") })

	as(cur, worker)
	mustPanic(t, "worker approves own receipt", func() { ApproveReceipt(cross(cur), id, 5) })

	// state untouched by failed attempts
	if receipts[id].Status != StatusPending {
		t.Fatalf("status changed by unauthorized calls: %s", receipts[id].Status)
	}
}

func TestDoubleApproveRejected(cur realm, t *testing.T) {
	reset()
	as(cur, worker)
	id := CreateReceipt(cross(cur), client, "Dashboard", "dashboard", "fp2", "", 0, 0, false)
	as(cur, client)
	ApproveReceipt(cross(cur), id, 4)
	mustPanic(t, "second approve", func() { ApproveReceipt(cross(cur), id, 5) })
	mustPanic(t, "dispute after approve", func() { DisputeReceipt(cross(cur), id, "late") })
	// aggregates credited exactly once
	if profiles[worker.String()].Approved != 1 {
		t.Fatalf("approved count = %d, want 1", profiles[worker.String()].Approved)
	}
}

func TestRatingBounds(cur realm, t *testing.T) {
	reset()
	as(cur, worker)
	id := CreateReceipt(cross(cur), client, "Chatbot", "chatbot", "fp3", "", 0, 0, false)
	as(cur, client)
	mustPanic(t, "rating 0", func() { ApproveReceipt(cross(cur), id, 0) })
	mustPanic(t, "rating 6", func() { ApproveReceipt(cross(cur), id, 6) })
	ApproveReceipt(cross(cur), id, 1) // lowest valid rating still works
}

func TestDisputeRespondResolve(cur realm, t *testing.T) {
	reset()
	as(cur, worker)
	id := CreateReceipt(cross(cur), client, "Data cleaning", "data-cleaning", "fp4", "", 5000, 40, false)

	as(cur, client)
	DisputeReceipt(cross(cur), id, "duplicates remain in column B")
	if ScoreOf(worker) != 0 {
		t.Fatalf("open dispute must not score positive, got %d", ScoreOf(worker))
	}
	mustPanic(t, "approve while disputed", func() { ApproveReceipt(cross(cur), id, 5) })
	mustPanic(t, "dispute twice", func() { DisputeReceipt(cross(cur), id, "again") })

	as(cur, stranger)
	mustPanic(t, "stranger responds", func() { RespondToDispute(cross(cur), id, "hi") })

	as(cur, worker)
	RespondToDispute(cross(cur), id, "fixed: dedupe key now includes column B, new fingerprint fp4b")
	mustPanic(t, "worker resolves own dispute", func() { ResolveDispute(cross(cur), id, 5) })

	as(cur, client)
	ResolveDispute(cross(cur), id, 4)
	// 100 + 15 + 80 rating + 5 rows(5000/1000) = 200
	if got := ScoreOf(worker); got != 200 {
		t.Fatalf("score after resolve = %d, want 200", got)
	}
	if !strings.Contains(GetReceipt(id), "duplicates remain") {
		t.Fatalf("dispute history must stay on record")
	}
}

func TestFinalizeAfterWindowOnly(cur realm, t *testing.T) {
	reset()
	as(cur, worker)
	id := CreateReceipt(cross(cur), client, "Automation script", "automation", "fp5", "", 10000, 0, true)

	mustPanic(t, "finalize inside window", func() { FinalizeReceipt(cross(cur), id) })

	// 14 days at 5s/block = 241920 blocks; skip past it.
	testing.SkipHeights(241921)

	as(cur, client)
	mustPanic(t, "dispute after window", func() { DisputeReceipt(cross(cur), id, "too late") })
	mustPanic(t, "client finalizes", func() { FinalizeReceipt(cross(cur), id) })

	as(cur, worker)
	FinalizeReceipt(cross(cur), id)
	// 60 finalized + 10 rows + 10 reconciled = 80; no rating and NO
	// unique-client bonus (client never signed)
	if got := ScoreOf(worker); got != 80 {
		t.Fatalf("finalized score = %d, want 80", got)
	}
	mustPanic(t, "finalize twice", func() { FinalizeReceipt(cross(cur), id) })
}

func TestInputValidation(cur realm, t *testing.T) {
	reset()
	as(cur, worker)
	mustPanic(t, "unknown kind", func() {
		CreateReceipt(cross(cur), client, "x", "nft-flipping", "fp", "", 0, 0, false)
	})
	mustPanic(t, "empty title", func() {
		CreateReceipt(cross(cur), client, "   ", "other", "fp", "", 0, 0, false)
	})
	mustPanic(t, "empty fingerprint", func() {
		CreateReceipt(cross(cur), client, "x", "other", "", "", 0, 0, false)
	})
	mustPanic(t, "negative rows", func() {
		CreateReceipt(cross(cur), client, "x", "other", "fp", "", -1, 0, false)
	})
	mustPanic(t, "faults exceed rows", func() {
		CreateReceipt(cross(cur), client, "x", "other", "fp", "", 10, 11, false)
	})
	mustPanic(t, "faults without rows", func() {
		CreateReceipt(cross(cur), client, "x", "other", "fp", "", 0, 1, false)
	})
	mustPanic(t, "oversized title", func() {
		CreateReceipt(cross(cur), client, strings.Repeat("a", 200), "other", "fp", "", 0, 0, false)
	})
	if GetReceipt(999) != "receipt 999 does not exist" {
		t.Fatalf("GetReceipt(999) should return not-found string, got %q", GetReceipt(999))
	}
	if ReceiptCount() != 0 {
		t.Fatalf("invalid creates must not store receipts, count=%d", ReceiptCount())
	}
}

func TestMarkdownInjectionStripped(cur realm, t *testing.T) {
	reset()
	as(cur, worker)
	RegisterProfile(cross(cur), "Evil|Name](http://x)", "a|b")
	id := CreateReceipt(cross(cur), client,
		"Title | with [link](http://evil) <script>", "other", "fp|6", "line1\nline2", 0, 0, false)
	as(cur, client)
	ApproveReceipt(cross(cur), id, 5)
	home := Render("")
	if strings.Contains(home, "http://evil") || strings.Contains(home, "<script>") {
		t.Fatalf("injection survived into Render:\n%s", home)
	}
	if strings.Contains(receipts[id].Title, "|") {
		t.Fatalf("pipe survived in stored title: %q", receipts[id].Title)
	}
}

func TestUniqueClientsAndCaps(cur realm, t *testing.T) {
	reset()
	as(cur, worker)
	// Three approvals from the same client: unique-client bonus counts once.
	for i := 0; i < 3; i++ {
		id := CreateReceipt(cross(cur), client, "Job", "sql-report", "fp", "", 100000, 0, true)
		as(cur, client)
		ApproveReceipt(cross(cur), id, 5)
		as(cur, worker)
	}
	// One from a second client.
	id := CreateReceipt(cross(cur), client2, "Job", "sql-report", "fp", "", 0, 0, false)
	as(cur, client2)
	ApproveReceipt(cross(cur), id, 5)

	// approved 4*100=400; unique 2*15=30; rating 100;
	// rows 300000/1000=300 capped 50; reconciled 3*10=30 => 610
	if got := ScoreOf(worker); got != 610 {
		t.Fatalf("score = %d, want 610", got)
	}
}

func TestRenderUnknownPaths(t *testing.T) {
	reset()
	if !strings.Contains(Render("receipt/42"), "not found") {
		t.Fatalf("unknown receipt path should say not found")
	}
	if !strings.Contains(Render("worker/"+stranger.String()), "No record") {
		t.Fatalf("unknown worker path should say no record")
	}
	if !strings.Contains(Render(""), "No countersigned work yet") {
		t.Fatalf("empty leaderboard message missing")
	}
}

package splits

import (
	"testing"
)

const (
	addrAuthor   = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	addrCoAuthor = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	addrReferrer = address("g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma")
	addrBuyer    = address("g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38")
	addrCited1   = address("g16wh83std72ctxjw5srhkl5dvzle9hvn73v5tar")
	addrCited2   = address("g196fz02krdlf6fc7a7p2w8e4rkywepwn5c9nh63")
	addrCited3   = address("g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx")
)

func TestComputeExactConservationPrimes(t *testing.T) {
	recs := []Recipient{
		{Addr: addrAuthor, Bps: 5500, Role: "author"},
		{Addr: addrCoAuthor, Bps: 2500, Role: "coauthor"},
		{Addr: addrCited1, Bps: 1000, Role: "citation"},
		{Addr: addrCited2, Bps: 500, Role: "citation"},
		{Addr: addrReferrer, Bps: 500, Role: "referrer"},
	}

	// Test awkward prime amounts where integer division creates remainders.
	totals := []int64{1, 3, 7, 13, 97, 999, 999997, 1000003, 1500001, 987654321}
	for _, total := range totals {
		allocs, err := Compute(total, recs)
		if err != nil {
			t.Fatalf("unexpected error for total=%d: %v", total, err)
		}
		var sum int64
		for _, a := range allocs {
			if a.Amount < 0 {
				t.Fatalf("negative allocation for total=%d: %+v", total, a)
			}
			sum += a.Amount
		}
		if sum != total {
			t.Fatalf("dust detected! total=%d sum=%d", total, sum)
		}
	}
}

func TestComputeRejectsInvalidInputs(t *testing.T) {
	valid := []Recipient{{Addr: addrAuthor, Bps: 10000, Role: "author"}}

	if _, err := Compute(0, valid); err == nil {
		t.Fatalf("expected error on zero total")
	}
	if _, err := Compute(-100, valid); err == nil {
		t.Fatalf("expected error on negative total")
	}
	if _, err := Compute(MaxSafeTotal+1, valid); err == nil {
		t.Fatalf("expected error on overflow bound")
	}
	if _, err := Compute(1000, nil); err == nil {
		t.Fatalf("expected error on empty recipients")
	}
	if _, err := Compute(1000, []Recipient{{Addr: addrAuthor, Bps: 9999}}); err == nil {
		t.Fatalf("expected error on bps sum != 10000")
	}
	if _, err := Compute(1000, []Recipient{{Addr: address("invalid"), Bps: 10000}}); err == nil {
		t.Fatalf("expected error on invalid address")
	}
}

func TestCoalesceMergesDuplicatesAndPreservesTotal(t *testing.T) {
	allocs := []Allocation{
		{Addr: addrAuthor, Amount: 500, Role: "author"},
		{Addr: addrCited1, Amount: 200, Role: "citation"},
		{Addr: addrAuthor, Amount: 300, Role: "citation"},
		{Addr: addrCited2, Amount: 0, Role: "citation"},
	}
	merged := Coalesce(allocs)
	if len(merged) != 2 {
		t.Fatalf("expected 2 merged allocations, got %d", len(merged))
	}
	if merged[0].Addr != addrAuthor || merged[0].Amount != 800 {
		t.Fatalf("unexpected first merged entry: %+v", merged[0])
	}
	if merged[1].Addr != addrCited1 || merged[1].Amount != 200 {
		t.Fatalf("unexpected second merged entry: %+v", merged[1])
	}
}

func TestBuildEditionSplitsFullStack(t *testing.T) {
	citations := []CitationShare{
		{PostID: 1, Author: addrCited1},
		{PostID: 2, Author: addrCited2},
		{PostID: 3, Author: addrCited3},
	}
	recs, err := BuildEditionSplits(
		addrAuthor,
		addrCoAuthor, 2000, // 20% of creator pool
		addrBuyer,
		addrReferrer, 500, // 5%
		citations, 1000, // 10% shared across 3 cited authors (334, 333, 333)
	)
	if err != nil {
		t.Fatalf("BuildEditionSplits failed: %v", err)
	}
	allocs, err := Compute(1000000, recs)
	if err != nil {
		t.Fatalf("Compute failed: %v", err)
	}
	var sum int64
	for _, a := range allocs {
		sum += a.Amount
	}
	if sum != 1000000 {
		t.Fatalf("expected 1000000 total, got %d", sum)
	}
	// Referrer gets 50,000; 3 citations get 33,400 + 33,300 + 33,300 = 100,000.
	// Remaining creator pool = 850,000; co-author gets 20% = 170,000; author gets 680,000.
	if allocs[0].Amount != 680000 {
		t.Fatalf("expected author=680000, got %d", allocs[0].Amount)
	}
}

func TestBuildEditionSplitsIgnoresSelfReferralAndSelfCitation(t *testing.T) {
	recs, err := BuildEditionSplits(
		addrAuthor,
		"", 0,
		addrBuyer,
		addrBuyer, 500, // self-referral by buyer must be ignored
		[]CitationShare{{PostID: 1, Author: addrAuthor}}, 1000, // self-citation ignored
	)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if len(recs) != 1 || recs[0].Bps != 10000 {
		t.Fatalf("expected 100%% to author, got %+v", recs)
	}
}

func TestBuildEditionSplitsBoundsValidation(t *testing.T) {
	if _, err := BuildEditionSplits(addrAuthor, addrCoAuthor, 5001, addrBuyer, "", 0, nil, 0); err == nil {
		t.Fatalf("expected error on coAuthorBps > 5000")
	}
	if _, err := BuildEditionSplits(addrAuthor, "", 0, addrBuyer, addrReferrer, 1001, nil, 0); err == nil {
		t.Fatalf("expected error on referrerBps > 1000")
	}
	if _, err := BuildEditionSplits(addrAuthor, "", 0, addrBuyer, "", 0, nil, 2001); err == nil {
		t.Fatalf("expected error on citationTotalBps > 2000")
	}
}

func TestBuildIssueSplitsMultiAuthorConservation(t *testing.T) {
	authors := []address{addrAuthor, addrCoAuthor, addrCited1}
	recs, err := BuildIssueSplits(addrReferrer, 1500, authors) // 15% editor, 85% across 3 authors
	if err != nil {
		t.Fatalf("BuildIssueSplits failed: %v", err)
	}
	allocs, err := Compute(2000003, recs)
	if err != nil {
		t.Fatalf("Compute failed: %v", err)
	}
	var sum int64
	for _, a := range allocs {
		sum += a.Amount
	}
	if sum != 2000003 {
		t.Fatalf("expected 2000003 conservation, got %d", sum)
	}
}

func TestBuildIssueSplitsRejectsInvalidEditorCutOrEmptyAuthors(t *testing.T) {
	if _, err := BuildIssueSplits(addrAuthor, 5001, []address{addrCoAuthor}); err == nil {
		t.Fatalf("expected error on editorCutBps > 5000")
	}
	if _, err := BuildIssueSplits(addrAuthor, -1, []address{addrCoAuthor}); err == nil {
		t.Fatalf("expected error on negative editorCutBps")
	}
	if _, err := BuildIssueSplits(addrAuthor, 1000, nil); err == nil {
		t.Fatalf("expected error on empty authors")
	}
}

func TestComputeMaxRecipientsBoundary(t *testing.T) {
	recs := make([]Recipient, MaxRecipients+1)
	for i := range recs {
		recs[i] = Recipient{Addr: addrAuthor, Bps: 100, Role: "author"}
	}
	if _, err := Compute(1000000, recs); err == nil {
		t.Fatalf("expected error when recipients exceed MaxRecipients")
	}
}

func TestCoalesceSkipsZeroAmounts(t *testing.T) {
	merged := Coalesce([]Allocation{
		{Addr: addrAuthor, Amount: 0, Role: "author"},
		{Addr: addrCoAuthor, Amount: 42, Role: "coauthor"},
	})
	if len(merged) != 1 || merged[0].Addr != addrCoAuthor || merged[0].Amount != 42 {
		t.Fatalf("unexpected coalesced result: %+v", merged)
	}
}

// Package splits provides a pure-Gno, zero-dust integer basis-points payout engine
// for atomic multi-party revenue distribution (authors, co-authors, cited works,
// editorial collectives, and reader referrers).
//
// Conservation invariant: for any valid total > 0 and recipient table summing to
// BpsDenominator (10,000), sum(allocations[i].Amount) == total with 0 ugnot dust lost.
package splits

import (
	"errors"
	"math"
)

const (
	BpsDenominator int64 = 10000
	MaxRecipients        = 32
	MaxSafeTotal   int64 = math.MaxInt64 / BpsDenominator
)

// Recipient defines a payout share in basis points (100 bps = 1%).
type Recipient struct {
	Addr address
	Bps  int64
	Role string
}

// Allocation is the exact integer payout computed for a recipient.
type Allocation struct {
	Addr   address
	Amount int64
	Role   string
}

// CitationShare identifies an upstream cited author eligible for citation royalties.
type CitationShare struct {
	PostID uint64
	Author address
}

// Compute distributes total across recipients using exact integer math.
// Any integer division remainder (at most len(recipients)-1 ugnot) is credited to
// the primary recipient (index 0) so total conservation is guaranteed with 0 dust.
func Compute(total int64, recipients []Recipient) ([]Allocation, error) {
	if total <= 0 {
		return nil, errors.New("total must be positive")
	}
	if total > MaxSafeTotal {
		return nil, errors.New("total exceeds safe overflow bound")
	}
	if len(recipients) == 0 {
		return nil, errors.New("at least one recipient required")
	}
	if len(recipients) > MaxRecipients {
		return nil, errors.New("recipient count exceeds maximum")
	}

	var bpsSum int64
	for _, r := range recipients {
		if !r.Addr.IsValid() {
			return nil, errors.New("invalid recipient address")
		}
		if r.Bps <= 0 || r.Bps > BpsDenominator {
			return nil, errors.New("recipient bps out of range")
		}
		bpsSum += r.Bps
	}
	if bpsSum != BpsDenominator {
		return nil, errors.New("recipient bps must sum to 10000")
	}

	out := make([]Allocation, len(recipients))
	var allocated int64
	for i := 1; i < len(recipients); i++ {
		amt := (total * recipients[i].Bps) / BpsDenominator
		out[i] = Allocation{
			Addr:   recipients[i].Addr,
			Amount: amt,
			Role:   recipients[i].Role,
		}
		allocated += amt
	}
	// Index 0 absorbs any integer division dust so sum(out) == total identically.
	out[0] = Allocation{
		Addr:   recipients[0].Addr,
		Amount: total - allocated,
		Role:   recipients[0].Role,
	}

	return out, nil
}

// Coalesce merges multiple allocations targeting the same address into a single
// transfer while preserving deterministic first-seen ordering and total conservation.
func Coalesce(allocs []Allocation) []Allocation {
	if len(allocs) <= 1 {
		return allocs
	}
	idxByAddr := make(map[address]int, len(allocs))
	merged := make([]Allocation, 0, len(allocs))
	for _, a := range allocs {
		if a.Amount <= 0 {
			continue
		}
		if idx, ok := idxByAddr[a.Addr]; ok {
			merged[idx].Amount += a.Amount
		} else {
			idxByAddr[a.Addr] = len(merged)
			merged = append(merged, a)
		}
	}
	return merged
}

// BuildEditionSplits constructs a valid 10,000-bps recipient table for a collectible
// edition purchase:
//   - Primary Author gets remaining bps after optional co-author, citations, and referrer.
//   - Co-Author receives coAuthorBps (if valid and distinct from author).
//   - Referrer receives referrerBps (if valid, distinct from author and buyer).
//   - Cited Source Authors share citationTotalBps equally (excluding self-citations).
func BuildEditionSplits(
	author address,
	coAuthor address,
	coAuthorBps int64,
	buyer address,
	referrer address,
	referrerBps int64,
	citations []CitationShare,
	citationTotalBps int64,
) ([]Recipient, error) {
	if !author.IsValid() {
		return nil, errors.New("invalid author address")
	}
	if coAuthorBps < 0 || coAuthorBps > 5000 {
		return nil, errors.New("coAuthorBps must be between 0 and 5000")
	}
	if referrerBps < 0 || referrerBps > 1000 {
		return nil, errors.New("referrerBps must be between 0 and 1000")
	}
	if citationTotalBps < 0 || citationTotalBps > 2000 {
		return nil, errors.New("citationTotalBps must be between 0 and 2000")
	}

	// Reserve index 0 for primary author; fill its final bps at the end.
	recs := []Recipient{
		{Addr: author, Bps: 0, Role: "author"},
	}
	var assigned int64

	// 1. Optional referrer reward (cannot be author or buyer).
	if referrerBps > 0 && referrer.IsValid() && referrer != author && referrer != buyer {
		recs = append(recs, Recipient{
			Addr: referrer,
			Bps:  referrerBps,
			Role: "referrer",
		})
		assigned += referrerBps
	}

	// 2. Optional upstream citation royalties (exclude self-citations to primary author).
	var validCitations []CitationShare
	for _, c := range citations {
		if c.Author.IsValid() && c.Author != author {
			validCitations = append(validCitations, c)
		}
	}
	if citationTotalBps > 0 && len(validCitations) > 0 {
		n := int64(len(validCitations))
		each := citationTotalBps / n
		rem := citationTotalBps % n
		for i, c := range validCitations {
			share := each
			if i == 0 {
				share += rem
			}
			if share > 0 {
				recs = append(recs, Recipient{
					Addr: c.Author,
					Bps:  share,
					Role: "citation",
				})
				assigned += share
			}
		}
	}

	// 3. Optional co-author split (computed on remaining pool or capped cleanly).
	if coAuthorBps > 0 && coAuthor.IsValid() && coAuthor != author {
		// Apply coAuthorBps against the non-referrer, non-citation creator share
		// so total never exceeds 10,000 bps even when citations + referrer are active.
		creatorPool := BpsDenominator - assigned
		coShare := (creatorPool * coAuthorBps) / BpsDenominator
		if coShare > 0 {
			recs = append(recs, Recipient{
				Addr: coAuthor,
				Bps:  coShare,
				Role: "coauthor",
			})
			assigned += coShare
		}
	}

	authorBps := BpsDenominator - assigned
	if authorBps <= 0 {
		return nil, errors.New("author share must remain positive")
	}
	recs[0].Bps = authorBps
	return recs, nil
}

// BuildEditionSplits2Hop constructs a 10,000-bps recipient table supporting a 2-hop
// transitive Citation Royalty DAG:
//   - When both valid Hop-1 and Hop-2 cited authors exist, 75% of citationTotalBps flows
//     to Hop-1 ("citation_hop1") and 25% flows upstream to Hop-2 ("citation_hop2"),
//     with any integer remainder credited to Hop-1[0].
//   - When only Hop-1 exists, 100% of citationTotalBps flows to Hop-1.
func BuildEditionSplits2Hop(
	author address,
	coAuthor address,
	coAuthorBps int64,
	buyer address,
	referrer address,
	referrerBps int64,
	hop1Citations []CitationShare,
	hop2Citations []CitationShare,
	citationTotalBps int64,
) ([]Recipient, error) {
	if !author.IsValid() {
		return nil, errors.New("invalid author address")
	}
	if coAuthorBps < 0 || coAuthorBps > 5000 {
		return nil, errors.New("coAuthorBps must be between 0 and 5000")
	}
	if referrerBps < 0 || referrerBps > 1000 {
		return nil, errors.New("referrerBps must be between 0 and 1000")
	}
	if citationTotalBps < 0 || citationTotalBps > 2000 {
		return nil, errors.New("citationTotalBps must be between 0 and 2000")
	}

	recs := []Recipient{
		{Addr: author, Bps: 0, Role: "author"},
	}
	var assigned int64

	if referrerBps > 0 && referrer.IsValid() && referrer != author && referrer != buyer {
		recs = append(recs, Recipient{
			Addr: referrer,
			Bps:  referrerBps,
			Role: "referrer",
		})
		assigned += referrerBps
	}

	var validHop1 []CitationShare
	for _, c := range hop1Citations {
		if c.Author.IsValid() && c.Author != author {
			validHop1 = append(validHop1, c)
		}
	}
	var validHop2 []CitationShare
	for _, c := range hop2Citations {
		if c.Author.IsValid() && c.Author != author {
			validHop2 = append(validHop2, c)
		}
	}

	if citationTotalBps > 0 && len(validHop1) > 0 {
		hop1Pool := citationTotalBps
		hop2Pool := int64(0)
		if len(validHop2) > 0 {
			hop2Pool = (citationTotalBps * 25) / 100
			hop1Pool = citationTotalBps - hop2Pool
		}

		n1 := int64(len(validHop1))
		each1 := hop1Pool / n1
		rem1 := hop1Pool % n1
		for i, c := range validHop1 {
			share := each1
			if i == 0 {
				share += rem1
			}
			if share > 0 {
				recs = append(recs, Recipient{
					Addr: c.Author,
					Bps:  share,
					Role: "citation_hop1",
				})
				assigned += share
			}
		}

		if hop2Pool > 0 && len(validHop2) > 0 {
			n2 := int64(len(validHop2))
			each2 := hop2Pool / n2
			rem2 := hop2Pool % n2
			for i, c := range validHop2 {
				share := each2
				if i == 0 {
					share += rem2
				}
				if share > 0 {
					recs = append(recs, Recipient{
						Addr: c.Author,
						Bps:  share,
						Role: "citation_hop2",
					})
					assigned += share
				}
			}
		}
	}

	if coAuthorBps > 0 && coAuthor.IsValid() && coAuthor != author {
		creatorPool := BpsDenominator - assigned
		coShare := (creatorPool * coAuthorBps) / BpsDenominator
		if coShare > 0 {
			recs = append(recs, Recipient{
				Addr: coAuthor,
				Bps:  coShare,
				Role: "coauthor",
			})
			assigned += coShare
		}
	}

	authorBps := BpsDenominator - assigned
	if authorBps <= 0 {
		return nil, errors.New("author share must remain positive")
	}
	recs[0].Bps = authorBps
	return recs, nil
}

// BuildIssueSplits constructs a valid 10,000-bps recipient table for a Publication Issue
// where an editor takes editorCutBps (0..5000) and all featured authors split the rest equally.
func BuildIssueSplits(editor address, editorCutBps int64, authors []address) ([]Recipient, error) {
	if !editor.IsValid() {
		return nil, errors.New("invalid editor address")
	}
	if editorCutBps < 0 || editorCutBps > 5000 {
		return nil, errors.New("editorCutBps must be between 0 and 5000")
	}
	if len(authors) == 0 {
		return nil, errors.New("at least one author required")
	}
	for _, a := range authors {
		if !a.IsValid() {
			return nil, errors.New("invalid featured author address")
		}
	}

	recs := make([]Recipient, 0, len(authors)+1)
	authorPool := BpsDenominator - editorCutBps
	n := int64(len(authors))
	each := authorPool / n
	rem := authorPool % n

	for i, a := range authors {
		bps := each
		if i == 0 {
			bps += rem
		}
		recs = append(recs, Recipient{
			Addr: a,
			Bps:  bps,
			Role: "author",
		})
	}
	if editorCutBps > 0 {
		recs = append(recs, Recipient{
			Addr: editor,
			Bps:  editorCutBps,
			Role: "editor",
		})
	}
	return recs, nil
}

// BuildSecondarySaleSplits constructs a 10,000-bps recipient table for a secondary edition
// sale: seller receives (10000 - royaltyBps) and the remaining royaltyBps flows perpetually
// to the original author, co-author, and 2-hop Citation Royalty DAG with zero dust.
func BuildSecondarySaleSplits(
	seller address,
	royaltyBps int64,
	author address,
	coAuthor address,
	coAuthorBps int64,
	hop1Citations []CitationShare,
	hop2Citations []CitationShare,
	citationTotalBps int64,
) ([]Recipient, error) {
	if !seller.IsValid() {
		return nil, errors.New("invalid seller address")
	}
	if royaltyBps < 0 || royaltyBps > 2500 {
		return nil, errors.New("royaltyBps must be between 0 and 2500")
	}
	if royaltyBps == 0 {
		return []Recipient{{Addr: seller, Bps: BpsDenominator, Role: "seller"}}, nil
	}

	primaryRecs, err := BuildEditionSplits2Hop(
		author,
		coAuthor,
		coAuthorBps,
		seller,
		"",
		0,
		hop1Citations,
		hop2Citations,
		citationTotalBps,
	)
	if err != nil {
		return nil, err
	}

	recs := make([]Recipient, 0, len(primaryRecs)+1)
	var assignedRoyalty int64
	for _, pr := range primaryRecs {
		sub := (pr.Bps * royaltyBps) / BpsDenominator
		role := "royalty_" + pr.Role
		recs = append(recs, Recipient{
			Addr: pr.Addr,
			Bps:  sub,
			Role: role,
		})
		assignedRoyalty += sub
	}
	rem := royaltyBps - assignedRoyalty
	if rem > 0 {
		recs[0].Bps += rem
	}

	sellerBps := BpsDenominator - royaltyBps
	if sellerBps > 0 {
		recs = append(recs, Recipient{
			Addr: seller,
			Bps:  sellerBps,
			Role: "seller",
		})
	}
	return recs, nil
}

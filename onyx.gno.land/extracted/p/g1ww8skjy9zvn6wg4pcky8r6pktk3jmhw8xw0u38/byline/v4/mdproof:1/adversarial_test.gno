package mdproof

import (
	"testing"
)

func TestHashArticleLengthPrefixPreventsBoundaryCollisions(t *testing.T) {
	h1 := HashArticle("alice", "ab", "cd", "ef")
	h2 := HashArticle("alice", "a", "bcd", "ef")
	h3 := HashArticle("alice", "ab", "c", "def")
	if h1 == h2 || h1 == h3 || h2 == h3 {
		t.Fatalf("length-prefixed HashArticle collided across field boundaries")
	}

	// Revision hash chain must change on version bump or prev-hash change
	r1 := HashRevisionChain("", h1, 1)
	r2 := HashRevisionChain(r1, h2, 2)
	r2WrongVer := HashRevisionChain(r1, h2, 3)
	if r1 == r2 || r2 == r2WrongVer {
		t.Fatalf("revision hash chain failed domain/version separation")
	}
}

func TestParseCitationsAdversarialSyntaxAndCap(t *testing.T) {
	// Zero IDs, negative, non-numeric, uint64 overflow, duplicates, and > MaxCitationsPerArticle
	body := "[[cite:0]] [[cite:-1]] [[cite:abc]] [[cite:999999999999999999999999]] " +
		"[[cite:4]] [[cite:4]] byline://post/4 [[cite:9]] byline://post/12 [[cite:15]] [[cite:99]]"
	ids := ParseCitations(body)
	if len(ids) != MaxCitationsPerArticle {
		t.Fatalf("expected %d deduplicated citations, got %d (%v)", MaxCitationsPerArticle, len(ids), ids)
	}
	// ParseCitations scans [[cite:N]] tokens first (4, 9, 15, 99) and caps at MaxCitationsPerArticle
	expected := []uint64{4, 9, 15, 99}
	for i, want := range expected {
		if ids[i] != want {
			t.Fatalf("citation[%d]: want %d, got %d", i, want, ids[i])
		}
	}
}

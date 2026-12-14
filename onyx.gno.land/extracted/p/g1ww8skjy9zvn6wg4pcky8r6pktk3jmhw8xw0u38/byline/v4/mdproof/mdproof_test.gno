package mdproof

import (
	"testing"
)

func TestHashArticleDeterministicAndDomainSeparated(t *testing.T) {
	h1 := HashArticle("clara", "Hello", "World", "Body text")
	h2 := HashArticle("clara", "Hello", "World", "Body text")
	if h1 != h2 {
		t.Fatalf("hash not deterministic: %s vs %s", h1, h2)
	}
	if len(h1) != 64 {
		t.Fatalf("expected 64-char sha256 hex, got %d", len(h1))
	}
	// Field-boundary collision test: "ab" + "c" must not equal "a" + "bc"
	c1 := HashArticle("clara", "ab", "c", "body")
	c2 := HashArticle("clara", "a", "bc", "body")
	if c1 == c2 {
		t.Fatalf("field boundary collision detected")
	}
}

func TestHashRevisionChainTamperEvident(t *testing.T) {
	h1 := HashArticle("clara", "V1", "Sum", "Body v1")
	c1 := HashRevisionChain("genesis", h1, 1)

	h2 := HashArticle("clara", "V2", "Sum", "Body v2")
	c2 := HashRevisionChain(c1, h2, 2)

	// Tampering with v1 hash must change v2 chain hash.
	c1Bad := HashRevisionChain("genesis", HashArticle("clara", "V1-tampered", "Sum", "Body v1"), 1)
	c2Bad := HashRevisionChain(c1Bad, h2, 2)
	if c2 == c2Bad {
		t.Fatalf("revision chain failed tamper detection")
	}
}

func TestParseCitationsBothSyntaxesAndCap(t *testing.T) {
	body := "See [[cite:1]] and [[cite: 4]] plus byline://post/7, duplicate [[cite:1]], invalid [[cite:0]], [[cite:abc]], and extra byline://post/9 plus [[cite:12]]."
	ids := ParseCitations(body)
	if len(ids) != 4 {
		t.Fatalf("expected 4 capped citations, got %v", ids)
	}
	if ids[0] != 1 || ids[1] != 4 || ids[2] != 12 && ids[2] != 7 {
		t.Fatalf("unexpected citation IDs: %v", ids)
	}
}

func TestMergeCitationsExcludesSelfAndDeduplicates(t *testing.T) {
	ids := MergeCitations("2, 5, 2", "Referenced [[cite:5]] and [[cite:9]] and [[cite:3]]", 5)
	if len(ids) != 3 {
		t.Fatalf("expected 3 citations (excluding self 5), got %v", ids)
	}
	for _, id := range ids {
		if id == 5 {
			t.Fatalf("self citation 5 was not excluded")
		}
	}
}

func TestSanitizeURLBlocksXSSAndInjection(t *testing.T) {
	bad := []string{
		"",
		"javascript:alert(1)",
		"JAVASCRIPT:alert(1)",
		"data:text/html,<script>alert(1)</script>",
		"vbscript:msgbox(1)",
		"https://example.com/a\r\nSet-Cookie: x=1",
		"https://example.com/<script>",
		"https://example.com/\"onclick=1",
		"ftp://example.com/file",
	}
	for _, u := range bad {
		if _, ok := SanitizeURL(u); ok {
			t.Fatalf("unsafe URL accepted: %q", u)
		}
	}

	good := []string{
		"https://byline.press/@clara",
		"http://localhost:5174",
		"gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/hub",
	}
	for _, u := range good {
		if _, ok := SanitizeURL(u); !ok {
			t.Fatalf("valid URL rejected: %q", u)
		}
	}
}

func TestValidateHandleAndSlug(t *testing.T) {
	if h, ok := ValidateHandle("Clara_99"); !ok || h != "clara_99" {
		t.Fatalf("expected valid handle, got %q %v", h, ok)
	}
	for _, bad := range []string{"ab", "1clara", "clara-vance", "clara vance", "_root"} {
		if _, ok := ValidateHandle(bad); ok {
			t.Fatalf("invalid handle accepted: %q", bad)
		}
	}

	if s, ok := ValidateSlug("On-Chain-Essays-2026"); !ok || s != "on-chain-essays-2026" {
		t.Fatalf("expected valid slug, got %q %v", s, ok)
	}
	for _, bad := range []string{"", "-leading", "trailing-", "double--hyphen", "bad slug", "bad/slug"} {
		if _, ok := ValidateSlug(bad); ok {
			t.Fatalf("invalid slug accepted: %q", bad)
		}
	}
}

func TestWordCountAndReadingMinutes(t *testing.T) {
	if WordCount("one two three") != 3 {
		t.Fatalf("expected 3 words")
	}
	if ReadingMinutes("short text") != 1 {
		t.Fatalf("expected minimum 1 min")
	}
	// 450 words -> 3 minutes
	big := ""
	for i := 0; i < 450; i++ {
		big += "word "
	}
	if ReadingMinutes(big) != 3 {
		t.Fatalf("expected 3 min for 450 words, got %d", ReadingMinutes(big))
	}
}

func TestParseCitationsEmptyAndMalformed(t *testing.T) {
	if got := ParseCitations("No citations here [[cite:]] [[cite:-5]] byline://post/"); len(got) != 0 {
		t.Fatalf("expected 0 citations, got %v", got)
	}
}

func TestSanitizeURLRejectsOversizedAndControlChars(t *testing.T) {
	long := "https://example.com/" + string(make([]byte, 210))
	if _, ok := SanitizeURL(long); ok {
		t.Fatalf("oversized URL accepted")
	}
	if _, ok := SanitizeURL("https://example.com/ok\tbad"); ok {
		t.Fatalf("tab character in URL accepted")
	}
}

func TestHashArticleDistinguishesAuthor(t *testing.T) {
	a := HashArticle("clara", "Same", "Same", "Same")
	b := HashArticle("marcus", "Same", "Same", "Same")
	if a == b {
		t.Fatalf("author domain separation failed")
	}
}

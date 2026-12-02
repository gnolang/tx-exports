package evidence

// Boundary & adversarial tests (preserving Muse M2 suite + adding M2.1 strict URL/timestamp checks).

import (
	"strings"
	"testing"
)

func TestBoundaryInvalidSlugsRejected(t *testing.T) {
	bad := []string{
		"",
		"UPPERCASE",
		"has space",
		"under_score",
		"dot.name",
		"javascript:alert(1)",
		strings.Repeat("a", 49),
		"-leading-dash",
		"trailing-dash-",
		"double--dash",
	}
	for _, slug := range bad {
		env := sampleEnvelope()
		env.CaseSlug = slug
		if err := ValidateEnvelope(env); err != ErrInvalidSlug {
			t.Fatalf("case slug %q: expected ErrInvalidSlug, got %v", slug, err)
		}
		env2 := sampleEnvelope()
		env2.ProtocolSlug = slug
		if err := ValidateEnvelope(env2); err != ErrInvalidSlug {
			t.Fatalf("protocol slug %q: expected ErrInvalidSlug, got %v", slug, err)
		}
	}
	env := sampleEnvelope()
	env.CaseSlug = strings.Repeat("a", 48)
	if err := ValidateEnvelope(env); err != nil {
		t.Fatalf("48-char slug should validate, got %v", err)
	}
}

func TestBoundaryClaimLength(t *testing.T) {
	env := sampleEnvelope()
	env.Claim = ""
	if err := ValidateEnvelope(env); err != ErrEmptyClaim {
		t.Fatalf("empty claim: expected ErrEmptyClaim, got %v", err)
	}
	env.Claim = strings.Repeat("x", 513)
	if err := ValidateEnvelope(env); err != ErrClaimTooLong {
		t.Fatalf("513-byte claim: expected ErrClaimTooLong, got %v", err)
	}
	env.Claim = strings.Repeat("x", 512)
	if err := ValidateEnvelope(env); err != nil {
		t.Fatalf("512-byte claim should validate, got %v", err)
	}
}

func TestBoundaryConfidenceSourcesAndRFC3339(t *testing.T) {
	env := sampleEnvelope()
	env.ConfidenceBps = 10001
	if err := ValidateEnvelope(env); err != ErrInvalidConfidence {
		t.Fatalf("confidence 10001: expected ErrInvalidConfidence, got %v", err)
	}
	env.ConfidenceBps = -1
	if err := ValidateEnvelope(env); err != ErrInvalidConfidence {
		t.Fatalf("confidence -1: expected ErrInvalidConfidence, got %v", err)
	}

	// Reject non-http(s), missing host, userinfo spoofing, invalid port, dotless host,
	// and browser-invalid numeric / IPv4 hosts per WHATWG URL §3.5 (L2).
	badURLs := []string{
		"javascript:alert(1)",
		"data:text/html,<script>alert(1)</script>",
		"https:///missing-host",
		"https://user:pass@example.org/secret",
		"https://localhost/internal",
		"https://example.org:99999/badport",
		"https://.badhost.com/x",
		"https://192.0.2.999/bad-ipv4",
		"https://192.0.2.01/octal-ipv4",
		"https://192.0.2/short-ipv4",
		"https://192.0.2.1.2/long-ipv4",
		"https://0.0.0.0/unspec",
		"https://foo.123/numeric-tld",
		"https://foo.0x7f/hex-tld",
	}
	for _, u := range badURLs {
		env = sampleEnvelope()
		env.Sources = []Source{{Title: "src", URL: u}}
		if err := ValidateEnvelope(env); err != ErrInvalidSources {
			t.Fatalf("URL %q: expected ErrInvalidSources, got %v", u, err)
		}
	}

	// Valid DNS with port, punycode DNS, and canonical IPv4 must pass (matching Node URL.canParse).
	goodURLs := []string{
		"https://rpc.onyx.testnets.gno.land:443/status",
		"https://192.0.2.123/doc",
		"https://sub.xn--bcher-kva.example/ref",
	}
	for _, u := range goodURLs {
		env = sampleEnvelope()
		env.Sources = []Source{{Title: "Valid", URL: u}}
		if err := ValidateEnvelope(env); err != nil {
			t.Fatalf("valid URL %q failed: %v", u, err)
		}
	}

	// Strict RFC-3339 UTC timestamp validation (L2).
	badTimes := []string{
		"",
		"not-a-timestamp",
		"2026-11-30 04:00:00Z",
		"2026-13-01T00:00:00Z",
		"2026-02-29T00:00:00Z", // 2026 is not a leap year
		"2026-11-30T24:00:00Z",
		"2026-11-30T04:00:00+09:00",
		"2026-11-30T04:00:00`Z",
	}
	for _, ts := range badTimes {
		env = sampleEnvelope()
		env.IssuedAt = ts
		if err := ValidateEnvelope(env); err != ErrInvalidIssuedAt {
			t.Fatalf("timestamp %q: expected ErrInvalidIssuedAt, got %v", ts, err)
		}
	}
	// Leap day 2028-02-29 MUST pass.
	env = sampleEnvelope()
	env.IssuedAt = "2028-02-29T23:59:59Z"
	if err := ValidateEnvelope(env); err != nil {
		t.Fatalf("valid leap-year RFC-3339 UTC rejected: %v", err)
	}
}

func TestBoundaryFactorBounds(t *testing.T) {
	good := ValuationFactors{TVLBps: 8000, RevenueBps: 7500, GrowthBps: 8200, UsersBps: 7900, RetentionBps: 7700, AuditSecurityBps: 8800, TokenomicsBps: 8100, EcosystemBps: 8500}
	if err := ValidateFactors(good); err != nil {
		t.Fatalf("valid factors rejected: %v", err)
	}
	over := good
	over.TVLBps = 10001
	if err := ValidateFactors(over); err != ErrInvalidFactor {
		t.Fatalf("factor 10001: expected ErrInvalidFactor, got %v", err)
	}
	under := good
	under.EcosystemBps = -1
	if err := ValidateFactors(under); err != ErrInvalidFactor {
		t.Fatalf("factor -1: expected ErrInvalidFactor, got %v", err)
	}
	edge := good
	edge.TVLBps = 10000
	edge.RevenueBps = 0
	if err := ValidateFactors(edge); err != nil {
		t.Fatalf("factor edges 0/10000 should validate, got %v", err)
	}
}

func TestBoundaryBaseFDVAndTGEBounds(t *testing.T) {
	f := ValuationFactors{TVLBps: 8000, RevenueBps: 7500, GrowthBps: 8200, UsersBps: 7900, RetentionBps: 7700, AuditSecurityBps: 8800, TokenomicsBps: 8100, EcosystemBps: 8500}
	if _, err := ScoreProtocol(0, f, 8500); err != ErrInvalidBaseFDV {
		t.Fatalf("baseFDV 0: expected ErrInvalidBaseFDV, got %v", err)
	}
	if _, err := ScoreProtocol(MaxBaseFDVUSD+1, f, 8500); err != ErrInvalidBaseFDV {
		t.Fatalf("baseFDV cap+1: expected ErrInvalidBaseFDV, got %v", err)
	}
	if _, err := ScoreProtocol(-5, f, 8500); err != ErrInvalidBaseFDV {
		t.Fatalf("baseFDV -5: expected ErrInvalidBaseFDV, got %v", err)
	}
	if _, err := ScoreProtocol(1000000, f, MinTGEProbBps-1); err != ErrInvalidTGEProb {
		t.Fatalf("tge 499: expected ErrInvalidTGEProb, got %v", err)
	}
	if _, err := ScoreProtocol(1000000, f, MaxTGEProbBps+1); err != ErrInvalidTGEProb {
		t.Fatalf("tge 9801: expected ErrInvalidTGEProb, got %v", err)
	}
	if _, err := ScoreProtocol(MaxBaseFDVUSD, f, 8500); err != nil {
		t.Fatalf("baseFDV exactly at cap should score, got %v", err)
	}
}

package guard

import (
	"chain"
	"encoding/base64"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestAnchoredSubRealmAuthPreventsSiblingBypass(t *testing.T) {
	host := "gno.land/r/alice/vault"

	if !IsHostOrSubRealm(host, host) {
		t.Fatalf("exact host must match")
	}
	if !IsHostOrSubRealm(host+"#v/1", host) {
		t.Fatalf("valid #subpath must match")
	}
	// Sibling prefix attacks MUST be rejected!
	if IsHostOrSubRealm(host+"2", host) {
		t.Fatalf("SECURITY FAILURE: sibling package matched host")
	}
	if IsHostOrSubRealm(host+"/evil", host) {
		t.Fatalf("SECURITY FAILURE: child directory matched host")
	}
	if IsHostOrSubRealm("", host) || IsHostOrSubRealm(host, "") {
		t.Fatalf("empty strings must be rejected")
	}
}

func TestBankSnapshotSolvencyCheck(t *testing.T) {
	addr := testutils.TestAddress("vault")
	testing.IssueCoins(addr, chain.Coins{{Denom: "ugnot", Amount: 1000}})
	snap := NewBankSnapshot(addr, "ugnot")

	// Exact conservation (delta == 0 >= 0) passes.
	if d, err := snap.AssertMinDelta(0); err != nil || d != 0 {
		t.Fatalf("expected delta=0 pass, got d=%d err=%v", d, err)
	}
	// Positive gain (+50 >= 10) passes.
	testing.IssueCoins(addr, chain.Coins{{Denom: "ugnot", Amount: 50}})
	if d, err := snap.AssertMinDelta(10); err != nil || d != 50 {
		t.Fatalf("expected delta=50 pass, got d=%d err=%v", d, err)
	}
	// Requiring delta >= 100 fails with ErrSolvencyViolated.
	if _, err := snap.AssertMinDelta(100); err != ErrSolvencyViolated {
		t.Fatalf("expected ErrSolvencyViolated, got %v", err)
	}
}

func TestVerifyLiveCallerRejectsNilRealm(t *testing.T) {
	if _, err := VerifyLiveCaller(0, nil); err != ErrSpoofedRealm {
		t.Fatalf("expected ErrSpoofedRealm for nil realm, got %v", err)
	}
}

func TestRenderCallDAGSVGOutputsBase64(t *testing.T) {
	out := RenderCallDAGSVG("PARALLAX <script>alert(1)</script>", []Hop{
		{From: "user", To: "r/continuum", Action: "ClearBatch(1)", CoinDelta: 10, Status: "PASS"},
		{From: "r/evil", To: "r/vault", Action: "<img onerror=x>", CoinDelta: 0, Status: "BLOCKED"},
	})
	idx := strings.Index(out, "data:image/svg+xml;base64,")
	if idx == -1 {
		t.Fatalf("expected Base64 SVG output, got %s", out)
	}
	b64 := strings.TrimSuffix(out[idx+len("data:image/svg+xml;base64,"):], ")")
	decoded, err := base64.StdEncoding.DecodeString(b64)
	if err != nil {
		t.Fatalf("base64 decode failed: %v", err)
	}
	xml := string(decoded)
	if strings.Contains(xml, "<script>") || strings.Contains(xml, "<img") {
		t.Fatalf("SECURITY FAILURE: unescaped XML tag inside SVG: %s", xml)
	}
}

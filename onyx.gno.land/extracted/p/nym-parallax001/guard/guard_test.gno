package guard

import (
	"chain"
	"encoding/base64"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestAnchoredSubRealmAuthPreventsSiblingBypass(t *testing.T) {
	host := "gno.land/r/nym-parallax001/vault"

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

func TestVerifyLiveCallerRejectsNilAndSpoofedRealm(t *testing.T) {
	if _, err := VerifyLiveCaller(0, nil); err != ErrSpoofedRealm {
		t.Fatalf("expected ErrSpoofedRealm for nil realm, got %v", err)
	}
	fakeUser := testutils.TestAddress("mallory")
	forged := testing.MakeRealm(fakeUser, "gno.land/r/mallory/forged", testing.OriginRealm())
	if _, err := VerifyLiveCaller(0, forged); err != ErrSpoofedRealm {
		t.Fatalf("expected ErrSpoofedRealm for non-current realm, got %v", err)
	}
}

func TestEscapeXMLAndSanitizeCell(t *testing.T) {
	rawXML := `<svg onload="alert('x')">&</svg>`
	gotXML := EscapeXML(rawXML)
	wantXML := `&lt;svg onload=&quot;alert(&#39;x&#39;)&quot;&gt;&amp;&lt;/svg&gt;`
	if gotXML != wantXML {
		t.Fatalf("EscapeXML mismatch:\ngot:  %s\nwant: %s", gotXML, wantXML)
	}

	rawCell := "pkg|inject\nnext\rrow"
	gotCell := SanitizeCell(rawCell)
	wantCell := "pkg/inject next row"
	if gotCell != wantCell {
		t.Fatalf("SanitizeCell mismatch: got %q, want %q", gotCell, wantCell)
	}
}

func TestSessionWindowSpendCapExpiryAndOverflowGuard(t *testing.T) {
	allowedDst := testutils.TestAddress("allowed_vault")
	deniedDst := testutils.TestAddress("rogue_sink")

	testing.SetHeight(100)
	sw := NewSessionWindow(1000, 10, []address{allowedDst})

	// Master-key tx (isSession=false in default test context) passes immediately.
	if err := sw.Check(deniedDst, 50_000); err != nil {
		t.Fatalf("master-key tx must bypass session window, got %v", err)
	}

	// Recipient allowlist enforcement.
	if err := sw.checkSession(deniedDst, 100, 100, 1_700_000_000, 0); err != ErrSessionRecipientDenied {
		t.Fatalf("expected ErrSessionRecipientDenied, got %v", err)
	}

	// Spend within rolling cap (600 + 400 == 1000).
	if err := sw.checkSession(allowedDst, 600, 100, 1_700_000_000, 200); err != nil {
		t.Fatalf("expected 600 spend pass, got %v", err)
	}
	if err := sw.checkSession(allowedDst, 400, 102, 1_700_000_000, 200); err != nil {
		t.Fatalf("expected +400 spend pass, got %v", err)
	}
	// +1 exceeds cap in same window.
	if err := sw.checkSession(allowedDst, 1, 105, 1_700_000_000, 200); err != ErrSessionCapExceeded {
		t.Fatalf("expected ErrSessionCapExceeded, got %v", err)
	}

	// Rolling window resets once h - WindowStart >= WindowBlocks (110 - 100 >= 10).
	if err := sw.checkSession(allowedDst, 500, 110, 1_700_000_000, 200); err != nil {
		t.Fatalf("expected spend pass after window reset at h=110, got %v", err)
	}

	// CRITICAL int64 overflow attack: sw.Spent=500, spend=MaxInt64.
	// Naive `sw.Spent + spend` wraps negative; subtraction guard must catch it!
	const maxInt64 = int64(^uint64(0) >> 1)
	if err := sw.checkSession(allowedDst, maxInt64, 111, 1_700_000_000, 200); err != ErrSessionCapExceeded {
		t.Fatalf("SECURITY FAILURE: int64 overflow bypassed session cap: %v", err)
	}
	if sw.Spent != 500 {
		t.Fatalf("failed overflow check must not mutate Spent, got %d", sw.Spent)
	}

	// Height-based session expiry (h=201 > expiresAt=200).
	if err := sw.checkSession(allowedDst, 10, 201, 1_700_000_000, 200); err != ErrSessionExpired {
		t.Fatalf("expected ErrSessionExpired for height expiry, got %v", err)
	}

	// Unix-timestamp session expiry (nowUnix >= expiresAt).
	if err := sw.checkSession(allowedDst, 10, 112, 1_700_000_500, 1_700_000_500); err != ErrSessionExpired {
		t.Fatalf("expected ErrSessionExpired for unix timestamp expiry, got %v", err)
	}
}

func TestRenderCallDAGSVGOutputsBase64Width760(t *testing.T) {
	out := RenderCallDAGSVG("PARALLAX <script>alert(1)</script>", []Hop{
		{From: "g1n558f5..5dez", To: "r/nym-parallax001/parallax", Action: "Class-2 IsCurrent Guard", CoinDelta: 10, Status: "PASS"},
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
	if !strings.Contains(xml, `width="760"`) {
		t.Fatalf("expected SVG canvas width=760, got: %s", xml)
	}
	if strings.Contains(xml, "<script>") || strings.Contains(xml, "<img") {
		t.Fatalf("SECURITY FAILURE: unescaped XML tag inside SVG: %s", xml)
	}
	if strings.Contains(xml, "...") {
		t.Fatalf("expected 87-char hop line not to truncate at 88-char limit: %s", xml)
	}
}

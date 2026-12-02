package parallax

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestAuditAttestationAndDefenseProbe(cur realm, t *testing.T) {
	auditor := testutils.TestAddress("auditor")
	testing.SetRealm(testing.NewUserRealm(auditor))

	aid := RegisterAudit(cross(cur), "gno.land/r/g1n558f577t9x2ylx4zwffwwr4zrluqqygck5dez/continuum/v2", 0, "1a,1b,2,3,4,SubRealm,Apply", "Zero Interrealm-v2 findings; nominal IsCanonical and cur.Sub verified")
	if aid != 1 {
		t.Fatalf("expected audit id=1, got %d", aid)
	}

	tid := RunLiveDefenseProbe(cross(cur), "Continuum v2 Pre-Flight X-Ray")
	if tid != 1 {
		t.Fatalf("expected trace id=1, got %d", tid)
	}

	home := Render("")
	if !strings.Contains(home, "data:image/svg+xml;base64,") || !strings.Contains(home, "continuum/v2") {
		t.Fatalf("expected Base64 SVG and continuum/v2 attestation in home render")
	}
	tp := Render("trace/1")
	if !strings.Contains(tp, "data:image/svg+xml;base64,") {
		t.Fatalf("expected Base64 SVG in trace/1 render")
	}
}

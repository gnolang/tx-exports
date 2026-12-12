package onyxforge

import (
	"strings"
	"testing"
)

func TestRegisterAuditAndVerify(t *testing.T) {
	testing.SetOriginCaller(address("g1nrnw28x53d3hjgug7hv3ehaddncxtj4hcdz52q"))
	sha := "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
	RegisterRelease(cross, "sentinel-minion", "v0.1.0", "https://github.com", sha)
	SubmitAudit(cross, "sentinel-minion", 12, "All READ_ONLY tools verified")
	if !RecordVerification(cross, "sentinel-minion", sha) {
		t.Fatalf("expected SHA256 verification to succeed")
	}
	if RecordVerification(cross, "sentinel-minion", "0000000000000000000000000000000000000000000000000000000000000000") {
		t.Fatalf("expected tampered digest to fail verification")
	}
	md := Render("")
	if !strings.Contains(md, "sentinel-minion") || !strings.Contains(md, "AUDITED (Score: 12/100)") {
		t.Fatalf("unexpected Render output: %s", md)
	}
	detail := Render("package/sentinel-minion")
	if !strings.Contains(detail, sha) {
		t.Fatalf("expected detail route to contain SHA256 digest")
	}
}

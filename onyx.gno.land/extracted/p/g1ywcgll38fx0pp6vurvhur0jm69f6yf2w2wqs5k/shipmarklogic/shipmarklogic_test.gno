package shipmarklogic

import "testing"

func TestValidate(t *testing.T) {
	good := Attestation{Version: "1.0.0", Hash: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", Note: "first"}
	if err := Validate(good); err != nil {
		t.Fatalf("good attestation rejected: %v", err)
	}
	bad := Attestation{Version: "1.0.0", Hash: "xyz"}
	if err := Validate(bad); err == nil {
		t.Fatal("short hash accepted")
	}
}

func TestIsNewer(t *testing.T) {
	if !IsNewer("1.0.0", "1.0.1") {
		t.Fatal("1.0.1 should be newer than 1.0.0")
	}
	if IsNewer("1.0.1", "1.0.0") {
		t.Fatal("1.0.0 must not be newer than 1.0.1")
	}
	if IsNewer("1.0.0", "1.0.0") {
		t.Fatal("equal versions must not count as newer")
	}
}

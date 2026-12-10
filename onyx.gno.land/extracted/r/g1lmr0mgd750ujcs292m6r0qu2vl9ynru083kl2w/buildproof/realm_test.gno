package buildproof

import "testing"

func TestValidDigest(t *testing.T) {
	good := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	if !validDigest(good) {
		t.Fatal("expected valid SHA-256 digest to pass")
	}
	if validDigest("not-a-digest") {
		t.Fatal("expected malformed digest to fail")
	}
	if validDigest(good + "0") {
		t.Fatal("expected oversized digest to fail")
	}
}

func TestAddWorkCapturesSigner(cur realm, t *testing.T) {
	creator := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetOriginCaller(creator)

	before := RecordCount()
	id := AddWork(cross(cur), "My first work", "https://example.com/work", "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
	if id <= 0 || RecordCount() != before+1 {
		t.Fatal("expected AddWork to append exactly one record")
	}

	record := GetRecord(RecordCount())
	if record.Creator != creator.String() {
		t.Fatal("creator must match the originating signer")
	}
	if record.Version != 1 {
		t.Fatalf("expected version 1, got %d", record.Version)
	}
}

func TestCreatorCanAppendVersion(cur realm, t *testing.T) {
	creator := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetOriginCaller(creator)

	id := AddWork(cross(cur), "Versioned work", "https://example.com/v1", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
	before := RecordCount()
	version := AddVersion(cross(cur), id, "https://example.com/v2", "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
	if version != 2 {
		t.Fatalf("expected version 2, got %d", version)
	}
	if RecordCount() != before+1 {
		t.Fatal("new version must append exactly one record")
	}
	if GetRecord(before).Version != 1 {
		t.Fatal("first version must remain unchanged")
	}
	if GetRecord(RecordCount()).Version != 2 {
		t.Fatal("second version must be appended")
	}
}

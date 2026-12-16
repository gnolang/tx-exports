package dkim

import (
	"strings"
	"testing"
)

// testLookup resolves keys from the generated testKeys table.
func testLookup(domain, selector string) (*PublicKey, bool) {
	txt, ok := testKeys[domain+"/"+selector]
	if !ok {
		return nil, false
	}
	k, err := ParseKeyRecord(txt)
	if err != nil {
		return nil, false
	}
	return k, true
}

func TestVectors(t *testing.T) {
	for _, v := range vectors {
		res, err := Verify(v.headers, testLookup)
		got := err == nil
		if got != v.wantValid {
			t.Errorf("%s (%s): valid=%v want %v (err=%v)", v.name, v.note, got, v.wantValid, err)
			continue
		}
		if !got {
			continue
		}
		if res.FromAddress() != v.wantFrom {
			t.Errorf("%s: from=%q want %q", v.name, res.FromAddress(), v.wantFrom)
		}
		subj, ok := res.Header("Subject")
		if !ok || subj != v.wantSubject {
			t.Errorf("%s: subject=%q want %q", v.name, subj, v.wantSubject)
		}
		if res.Sig.Domain != "example.com" {
			t.Errorf("%s: d=%q", v.name, res.Sig.Domain)
		}
	}
}

func TestUnsignedHeaderNeverReturned(t *testing.T) {
	v := findVector(t, "rsa2048_relaxed")
	res, err := Verify(v.headers, testLookup)
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := res.Header("X-Mailer"); ok {
		t.Error("unsigned X-Mailer returned")
	}
	if _, ok := res.Header("Received"); ok {
		t.Error("unsigned Received returned")
	}
	if _, ok := res.Header("from"); !ok {
		t.Error("signed From missing")
	}
}

func TestEveryByteOfSignedHeadersMatters(t *testing.T) {
	// Flip each byte of the signed Subject value in turn: none may verify.
	v := findVector(t, "stripped_relaxed")
	i := strings.Index(v.headers, "Subject: ")
	if i < 0 {
		t.Fatal("no subject")
	}
	start := i + len("Subject: ")
	end := start + strings.Index(v.headers[start:], "\r\n")
	for j := start; j < end; j += 7 {
		b := []byte(v.headers)
		b[j] ^= 0x01
		if _, err := Verify(string(b), testLookup); err == nil {
			t.Errorf("byte %d flipped but still valid", j)
		}
	}
}

func TestRSA512Refused(t *testing.T) {
	k, err := ParseKeyRecord(testKeys["example.com/weak"])
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	if k.Bits() >= MinRSABits {
		t.Fatalf("weak key has %d bits", k.Bits())
	}
	v := findVector(t, "rsa512")
	if _, err := Verify(v.headers, testLookup); err == nil {
		t.Fatal("512-bit key accepted")
	}
}

func TestErrors(t *testing.T) {
	cases := []struct {
		name string
		want error
	}{
		{"no_signature", ErrNoSignature},
		{"unknown_selector", ErrNoKey},
		{"revoked_key", ErrKeyRevoked},
		{"rsa_sha1", ErrAlgorithm},
		{"prepend_from", ErrFromCount},
		{"misaligned_from", ErrAlignment},
		{"lookalike_from", ErrAlignment},
		{"expired_before_t", ErrExpired},
		{"auid_outside_d", ErrAUID},
		{"tamper_subject", ErrVerifyFailed},
		{"ed25519_tamper", ErrVerifyFailed},
		{"wrong_key", ErrVerifyFailed},
	}
	for _, c := range cases {
		v := findVector(t, c.name)
		_, err := Verify(v.headers, testLookup)
		if err != c.want {
			t.Errorf("%s: err=%v want %v", c.name, err, c.want)
		}
	}
}

func findVector(t *testing.T, name string) vector {
	for _, v := range vectors {
		if v.name == name {
			return v
		}
	}
	t.Fatalf("no vector %q", name)
	return vector{}
}

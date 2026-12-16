package chit

import (
	"encoding/hex"
	"strings"
	"testing"
)

// Vectors signed off-chain with a throwaway key; only its public half is kept.
// vecSigMainnet signs the same receipt for gnoland-1. vecSigMalleable is vecSig
// with S replaced by S + L, the group order: same point, non-canonical scalar.
const (
	vecPub          = "3a8d49373b42f4ac80e862c64f5bbdb540f3ed160765f41588d149a0f2be09e3"
	vecMsg          = "434849545f56312f7265636569707400066f6e79782d310017676e6f2e6c616e642f722f64656d6f2f636869742f7631000000000000000700000000000005dc"
	vecSig          = "544135f703357316851b48589da91dbb92a22fff3c2befcd3e18a4e9e95df7b590fc066727cd17a7de78967a53cdaa06a3af76c49e51e8379a09dd4f35bac703"
	vecSigMainnet   = "a0272eb0e3637d58998045c3f82d495bb55794b5203c0fbdf3360b9d80d0658dd1d67014c848e43aa5e4ace0893316a9b23176bc31925d56e651aea5dab3560c"
	vecSigMalleable = "544135f703357316851b48589da91dbb92a22fff3c2befcd3e18a4e9e95df7b57dd0fcc341302affb4158e1d32c7891ba3af76c49e51e8379a09dd4f35bac713"
	vecChain        = "onyx-1"
	vecMainnet      = "gnoland-1"
	vecRealm        = "gno.land/r/demo/chit/v1"
	vecCh           = uint64(7)
	vecCum          = int64(1500)
)

func mustHex(t *testing.T, s string) []byte {
	t.Helper()
	b, err := hex.DecodeString(s)
	if err != nil {
		t.Fatalf("bad hex: %v", err)
	}
	return b
}

func TestEncodeReceiptMatchesVector(t *testing.T) {
	msg, err := EncodeReceipt(vecChain, vecRealm, vecCh, vecCum)
	if err != nil {
		t.Fatalf("encode: %v", err)
	}
	if got := hex.EncodeToString(msg); got != vecMsg {
		t.Fatalf("encoding drifted:\n got %s\nwant %s", got, vecMsg)
	}
}

func TestVerifyReceiptAcceptsValid(t *testing.T) {
	err := VerifyReceipt(mustHex(t, vecPub), vecChain, vecRealm, vecCh, vecCum, mustHex(t, vecSig))
	if err != nil {
		t.Fatalf("valid receipt rejected: %v", err)
	}
}

func TestVerifyReceiptRejectsOtherBindings(t *testing.T) {
	pub, sig := mustHex(t, vecPub), mustHex(t, vecSig)
	cases := []struct {
		name    string
		chainID string
		realm   string
		ch      uint64
		cum     int64
	}{
		{"mainnet instead of testnet", vecMainnet, vecRealm, vecCh, vecCum},
		{"another realm", vecChain, "gno.land/r/someone/chit/v1", vecCh, vecCum},
		{"another channel", vecChain, vecRealm, vecCh + 1, vecCum},
		{"higher total", vecChain, vecRealm, vecCh, vecCum + 1},
		{"lower total", vecChain, vecRealm, vecCh, vecCum - 1},
	}
	for _, c := range cases {
		err := VerifyReceipt(pub, c.chainID, c.realm, c.ch, c.cum, sig)
		if err != ErrInvalidSignature {
			t.Errorf("%s: want ErrInvalidSignature, got %v", c.name, err)
		}
	}
}

func TestVerifyReceiptRejectsTamperedSignature(t *testing.T) {
	sig := mustHex(t, vecSig)
	sig[0] ^= 0x01
	err := VerifyReceipt(mustHex(t, vecPub), vecChain, vecRealm, vecCh, vecCum, sig)
	if err != ErrInvalidSignature {
		t.Fatalf("want ErrInvalidSignature, got %v", err)
	}
}

func TestVerifyReceiptAcceptsMainnetOnlyOnMainnet(t *testing.T) {
	pub, sig := mustHex(t, vecPub), mustHex(t, vecSigMainnet)
	if err := VerifyReceipt(pub, vecMainnet, vecRealm, vecCh, vecCum, sig); err != nil {
		t.Fatalf("mainnet receipt rejected on mainnet: %v", err)
	}
	if err := VerifyReceipt(pub, vecChain, vecRealm, vecCh, vecCum, sig); err != ErrInvalidSignature {
		t.Fatalf("mainnet receipt on testnet: want ErrInvalidSignature, got %v", err)
	}
}

func TestVerifyReceiptRejectsMalleableSignature(t *testing.T) {
	err := VerifyReceipt(mustHex(t, vecPub), vecChain, vecRealm, vecCh, vecCum, mustHex(t, vecSigMalleable))
	if err != ErrInvalidSignature {
		t.Fatalf("S + L signature: want ErrInvalidSignature, got %v", err)
	}
}

func TestVerifyReceiptRejectsSmallOrderKey(t *testing.T) {
	// The identity point with signature (R = identity, S = 0) passes a
	// permissive verifier for any message; chit refuses the key itself.
	pub := make([]byte, PubKeySize)
	pub[0] = 0x01
	sig := make([]byte, SignatureSize)
	sig[0] = 0x01
	err := VerifyReceipt(pub, vecChain, vecRealm, vecCh, vecCum, sig)
	if err != ErrSmallOrderPubKey {
		t.Fatalf("want ErrSmallOrderPubKey, got %v", err)
	}
}

func TestEncodeReceiptRejectsNegativeTotal(t *testing.T) {
	if _, err := EncodeReceipt(vecChain, vecRealm, vecCh, -1); err != ErrNegativeAmount {
		t.Fatalf("want ErrNegativeAmount, got %v", err)
	}
	if err := VerifyReceipt(mustHex(t, vecPub), vecChain, vecRealm, vecCh, -1, mustHex(t, vecSig)); err != ErrNegativeAmount {
		t.Fatalf("verify: want ErrNegativeAmount, got %v", err)
	}
}

func TestEncodeReceiptStartsWithReceiptDomain(t *testing.T) {
	msg, err := EncodeReceipt(vecChain, vecRealm, vecCh, vecCum)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(string(msg), "CHIT_V1/receipt") {
		t.Fatalf("message does not start with the receipt domain: %q", msg[:16])
	}
}

func TestVerifyReceiptRejectsMalformedInput(t *testing.T) {
	pub, sig := mustHex(t, vecPub), mustHex(t, vecSig)
	long := strings.Repeat("a", maxFieldLen+1)
	cases := []struct {
		name    string
		pub     []byte
		sig     []byte
		chainID string
		realm   string
		want    error
	}{
		{"short key", pub[:31], sig, vecChain, vecRealm, ErrBadPubKey},
		{"nil key", nil, sig, vecChain, vecRealm, ErrBadPubKey},
		{"long key", append(append([]byte{}, pub...), 0), sig, vecChain, vecRealm, ErrBadPubKey},
		{"short sig", pub, sig[:63], vecChain, vecRealm, ErrBadSignature},
		{"nil sig", pub, nil, vecChain, vecRealm, ErrBadSignature},
		{"empty chain", pub, sig, "", vecRealm, ErrEmptyChainID},
		{"empty realm", pub, sig, vecChain, "", ErrEmptyRealm},
		{"long chain", pub, sig, long, vecRealm, ErrFieldTooLong},
		{"long realm", pub, sig, vecChain, long, ErrFieldTooLong},
	}
	for _, c := range cases {
		err := VerifyReceipt(c.pub, c.chainID, c.realm, vecCh, vecCum, c.sig)
		if err != c.want {
			t.Errorf("%s: want %v, got %v", c.name, c.want, err)
		}
	}
}

func TestEncodeReceiptAcceptsLongestFields(t *testing.T) {
	longest := strings.Repeat("a", maxFieldLen)
	if maxFieldLen != 65535 {
		t.Fatalf("maxFieldLen is %d, want 65535", maxFieldLen)
	}
	if _, err := EncodeReceipt(longest, longest, 1, 1); err != nil {
		t.Fatalf("fields of exactly 65535 bytes: %v", err)
	}
}

func TestEncodeReceiptLengthPrefixesAvoidAmbiguity(t *testing.T) {
	a, err := EncodeReceipt("ab", "c", 1, 1)
	if err != nil {
		t.Fatal(err)
	}
	b, err := EncodeReceipt("a", "bc", 1, 1)
	if err != nil {
		t.Fatal(err)
	}
	if string(a) == string(b) {
		t.Fatal("different fields produced the same message")
	}
}

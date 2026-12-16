package chit

import "testing"

func TestValidatePubKeyRejectsEverySmallOrderEncoding(t *testing.T) {
	for i, enc := range smallOrderEncodings {
		for _, sign := range []byte{0x00, 0x80} {
			k := enc
			k[PubKeySize-1] |= sign
			if err := ValidatePubKey(k[:]); err != ErrSmallOrderPubKey {
				t.Errorf("encoding %d with sign bit %#x: want ErrSmallOrderPubKey, got %v", i, sign, err)
			}
		}
	}
}

func TestValidatePubKeyAcceptsRealKey(t *testing.T) {
	if err := ValidatePubKey(mustHex(t, vecPub)); err != nil {
		t.Fatalf("real key rejected: %v", err)
	}
}

func TestValidatePubKeyRejectsWrongLength(t *testing.T) {
	for _, n := range []int{0, 31, 33, 64} {
		if err := ValidatePubKey(make([]byte, n)); err != ErrBadPubKey {
			t.Errorf("length %d: want ErrBadPubKey, got %v", n, err)
		}
	}
}

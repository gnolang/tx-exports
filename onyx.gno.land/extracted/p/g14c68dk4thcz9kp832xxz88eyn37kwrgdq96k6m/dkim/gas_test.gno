package dkim

import "testing"

// Gas reference points: `gno test -v -run Gas` prints the gas of each.
// The key is parsed outside the measured verification, the way r/cachet
// stores keys already parsed.

func gasVerify(t *testing.T, name string) {
	v := findVector(t, name)
	// Only the signing key is parsed (once); subtract TestGasParseKey*.
	lookup := func(d, s string) (*PublicKey, bool) {
		txt, ok := testKeys[d+"/"+s]
		if !ok {
			return nil, false
		}
		pk, err := ParseKeyRecord(txt)
		return pk, err == nil
	}
	if _, err := Verify(v.headers, lookup); err != nil {
		t.Fatal(err)
	}
}

func TestGasBaseline(t *testing.T)        { findVector(t, "stripped_relaxed") }
func TestGasParseKeyRSA2048(t *testing.T) { ParseKeyRecord(testKeys["example.com/rsa2048"]) }
func TestGasParseKeyEd25519(t *testing.T) { ParseKeyRecord(testKeys["example.com/ed"]) }
func TestGasStrippedRSA(t *testing.T)     { gasVerify(t, "stripped_relaxed") }
func TestGasStrippedEd25519(t *testing.T) { gasVerify(t, "stripped_ed25519") }
func TestGasFullRSA(t *testing.T)         { gasVerify(t, "rsa2048_relaxed") }
func TestGasMultiSig(t *testing.T)        { gasVerify(t, "multi_sig") }

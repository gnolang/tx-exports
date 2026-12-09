// Package probe is Totient's Day-1 gas probe on onyx-1. It verifies one fixed
// RS256 signature with gno.land/p/nym-totient000/rs256 so the transaction's
// gas_used is the measured cost of an on-chain RSA-2048 check.
package probe

import (
	"strconv"

	"chain/runtime"

	"gno.land/p/nym-totient000/rs256"
)

var (
	runs    int
	lastErr string
	lastAt  int64
)

// ProbeRS256 verifies the fixed vector and records the outcome.
func ProbeRS256(cur realm) string {
	err := rs256.Verify(probeModulus, probeMessage, probeSignature)
	runs++
	lastAt = runtime.ChainHeight()
	if err != nil {
		lastErr = err.Error()
		return "fail: " + lastErr
	}
	lastErr = ""
	return "ok"
}

// ProbeTampered flips one signature bit and must be rejected.
func ProbeTampered(cur realm) string {
	sig := make([]byte, len(probeSignature))
	copy(sig, probeSignature)
	sig[len(sig)-1] ^= 1
	if err := rs256.Verify(probeModulus, probeMessage, sig); err != nil {
		return "rejected: " + err.Error()
	}
	panic("tampered signature accepted")
}

func Render(path string) string {
	status := "ok"
	if lastErr != "" {
		status = lastErr
	}
	return "# Totient RS256 probe\n\n" +
		"Verifies one RSA-2048 PKCS#1 v1.5 SHA-256 signature on chain with `crypto/modexp`.\n\n" +
		"- Runs: " + strconv.Itoa(runs) + "\n" +
		"- Last run at block: " + strconv.FormatInt(lastAt, 10) + "\n" +
		"- Last result: " + status + "\n"
}

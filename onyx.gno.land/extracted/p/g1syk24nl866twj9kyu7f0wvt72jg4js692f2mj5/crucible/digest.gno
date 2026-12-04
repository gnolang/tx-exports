package crucible

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

// ComputeReportDigest returns a deterministic SHA-256 hex digest over a
// canonical Crucible Proof-of-Fuzzing payload. Both the pure-Gno package,
// the on-chain Arena realm, and the off-chain Go CLI use this exact domain-
// separated encoding so attestations can be verified end-to-end.
func ComputeReportDigest(
	pkgOrSuite string,
	seed uint64,
	runs int,
	propertiesCount int,
	invariantsCount int,
	passed bool,
	shrunkTrace string,
) string {
	passStr := "0"
	if passed {
		passStr = "1"
	}
	payload := "crucible:v1|" +
		pkgOrSuite + "|" +
		strconv.FormatUint(seed, 10) + "|" +
		strconv.Itoa(runs) + "|" +
		strconv.Itoa(propertiesCount) + "|" +
		strconv.Itoa(invariantsCount) + "|" +
		passStr + "|" +
		shrunkTrace
	sum := sha256.Sum256([]byte(payload))
	return hex.EncodeToString(sum[:])
}

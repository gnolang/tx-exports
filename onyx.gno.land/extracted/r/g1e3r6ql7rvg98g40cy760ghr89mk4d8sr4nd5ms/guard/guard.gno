// Package guard shows realm-to-realm composition: it reads RealmProof's
// on-chain score before allowing an interaction with a target realm.
package guard

import (
	"strconv"
	"strings"

	"gno.land/r/g1e3r6ql7rvg98g40cy760ghr89mk4d8sr4nd5ms/realmproof"
)

// IsFlagged reports whether target has any active unsafe attestation.
func IsFlagged(target string) bool {
	_, negative := realmproof.Score(target)
	return negative > 0
}

// AssertNotFlagged panics if target has any active unsafe attestation.
func AssertNotFlagged(target string) {
	if IsFlagged(target) {
		panic("target has unsafe attestations on RealmProof")
	}
}

// Render shows the live check for a target: /r/.../guard:gno.land/r/some/realm
func Render(path string) string {
	out := "# guard\n\nExample realm that calls RealmProof on-chain before interacting with a target.\n\n"
	if path == "" {
		return out + "Append `:<target path>` to the URL to check a target.\n"
	}
	pos, neg := realmproof.Score(path)
	verdict := "✅ allowed"
	if IsFlagged(path) {
		verdict = "⛔ refused (unsafe attestations)"
	}
	return out + "Target `" + strings.ReplaceAll(path, "`", "") + "`: " + verdict +
		" (RealmProof score: +" + strconv.Itoa(pos) + " / -" + strconv.Itoa(neg) + ")\n"
}

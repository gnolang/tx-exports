package sentinelaudit

import (
"crypto/sha256"
"encoding/hex"
"strings"
"testing"
)

func TestCommitAndReveal(cur realm, t *testing.T) {
preimage := "unbounded loop in Render:fix-v1:nonce-42"
sum := sha256.Sum256([]byte(preimage))
digest := hex.EncodeToString(sum[:])

id := SubmitCommitment(cross(cur), "gno.land/r/example/vault", "high", digest, "DoS via unbounded iteration")
if id != 1 {
t.Fatalf("expected id 1, got %d", id)
}

AcknowledgeFinding(cross(cur), id, "reviewing patch")
RevealAndResolve(cross(cur), id, preimage)

out := Render("finding/1")
if !strings.Contains(out, "`resolved`") || !strings.Contains(out, preimage) {
t.Fatalf("unexpected render output: %s", out)
}
}

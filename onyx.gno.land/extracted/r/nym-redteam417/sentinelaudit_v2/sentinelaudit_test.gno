package sentinelaudit_v2

import (
"chain"
"chain/banker"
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

func TestEscrowFundingAndPayout(cur realm, t *testing.T) {
preimage := "missing auth check in AdminWithdraw:patch-2:salt-77"
sum := sha256.Sum256([]byte(preimage))
digest := hex.EncodeToString(sum[:])

id := SubmitCommitment(cross(cur), "gno.land/r/example/escrow", "critical", digest, "Unauthorized withdrawal path")

realmAddr := cur.Address()
bountyAmt := int64(2500000)
testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", bountyAmt)))

funded := FundFinding(cross(cur), id)
if funded != bountyAmt {
t.Fatalf("expected funded escrow %d, got %d", bountyAmt, funded)
}

renderedBefore := Render("finding/2")
if !strings.Contains(renderedBefore, "2500000ugnot") {
t.Fatalf("expected escrowed bounty in render output, got: %s", renderedBefore)
}

RevealAndResolve(cross(cur), id, preimage)

roBank := banker.NewReadonlyBanker()
rem := roBank.GetCoins(realmAddr).AmountOf("ugnot")
if totalPaidOut != bountyAmt {
t.Fatalf("expected totalPaidOut %d, got %d (remaining bal=%d)", bountyAmt, totalPaidOut, rem)
}
}

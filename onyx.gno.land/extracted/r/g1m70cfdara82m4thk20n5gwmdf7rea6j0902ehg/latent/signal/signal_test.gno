package signal

import (
	"strings"
	"testing"
)

func assertAborts(t *testing.T, name string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("%s: expected cross-realm abort, but succeeded", name)
	}
}

func TestEndToEndAnonymousVoteWithRealGroth16Proof(cur realm, t *testing.T) {
	alice := address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	testing.SetRealm(testing.NewUserRealm(alice))

	// 1. Create group and poll
	gid := CreateGroup(cross(cur), "GovDAO Privacy Working Group")
	if gid != 1 {
		t.Fatalf("expected group id 1, got %d", gid)
	}
	pid := CreatePoll(cross(cur), gid, "Enable Phase II Transfers?", "YES,NO,ABSTAIN")
	if pid != 1 {
		t.Fatalf("expected poll id 1, got %d", pid)
	}

	// 2. Register real identity commitment and confirm IMT root matches off-chain prover
	idx := JoinGroup(cross(cur), gid, testSignalCommitmentHex)
	if idx != 0 {
		t.Fatalf("expected leaf index 0, got %d", idx)
	}
	if gotRoot := GetGroupRoot(gid); gotRoot != testSignalRootHex {
		t.Fatalf("on-chain IMT root mismatch:\n got: %s\nwant: %s", gotRoot, testSignalRootHex)
	}

	// 3. Tampered choice ("NO" with proof bound to "YES") must fail Groth16 verification
	assertAborts(t, "tampered choice", func() {
		Vote(cross(cur), pid, testSignalRootHex, testSignalNullifierHex, "NO", testSignalProofHex)
	})

	// 4. Submit real anonymous vote ("YES") from a completely unrelated fresh address
	anonRelayer := address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	testing.SetRealm(testing.NewUserRealm(anonRelayer))
	Vote(cross(cur), pid, testSignalRootHex, testSignalNullifierHex, "YES", testSignalProofHex)

	if tally := GetPollTally(pid, "YES"); tally != 1 {
		t.Fatalf("expected YES tally 1, got %d", tally)
	}

	// 5. Replaying the same nullifier must fail (double-vote protection)
	assertAborts(t, "double vote replay", func() {
		Vote(cross(cur), pid, testSignalRootHex, testSignalNullifierHex, "YES", testSignalProofHex)
	})

	// 6. Verify gnoweb Render() output
	rendered := Render("")
	if !strings.Contains(rendered, "GovDAO Privacy Working Group") || !strings.Contains(rendered, "**YES**: 1") {
		t.Fatalf("unexpected Render output:\n%s", rendered)
	}
}

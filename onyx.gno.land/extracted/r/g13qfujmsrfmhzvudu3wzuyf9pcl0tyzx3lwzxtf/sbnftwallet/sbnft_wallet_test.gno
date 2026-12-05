package sbnftwallet

import (
	"strings"
	"testing"
)

func TestMintAndDualBiometricAuthorize(cur realm, t *testing.T) {
	owner := address("g1owner0000000000000000000000000000000001")
	agent := address("g1agent0000000000000000000000000000000002")

	testing.SetRealm(testing.NewUserRealm(owner))

	MintSoulbound(
		cross(cur),
		"did:t3n:asgard-demo-0001",
		"kyc_commit_sha256_0001",
		"bio1_passkey_commit_aaaa",
		"bio2_voice_commit_bbbb",
		agent,
	)

	// Agent executes with valid 2-of-2 biometric proofs and nonce 0
	testing.SetRealm(testing.NewUserRealm(agent))
	AuthorizeAgentAction(cross(cur), owner, "bio1_passkey_commit_aaaa", "bio2_voice_commit_bbbb", 0, "swap-10-gnot")

	id := identities[owner]
	if id.Nonce != 1 || id.TxCount != 1 {
		t.Fatalf("expected nonce=1, txCount=1, got nonce=%d, txCount=%d", id.Nonce, id.TxCount)
	}

	out := Render("")
	if !strings.Contains(out, "AGENT_EXEC:swap-10-gnot") {
		t.Fatalf("expected audit entry in Render output, got:\n%s", out)
	}
}

func TestFreezeAgentBlocksExecution(cur realm, t *testing.T) {
	owner := address("g1owner0000000000000000000000000000000003")
	agent := address("g1agent0000000000000000000000000000000004")

	testing.SetRealm(testing.NewUserRealm(owner))
	MintSoulbound(
		cross(cur),
		"did:t3n:asgard-demo-0002",
		"kyc_commit_sha256_0002",
		"bio1_passkey_commit_cccc",
		"bio2_voice_commit_dddd",
		agent,
	)

	FreezeAgent(cross(cur), true)

	testing.SetRealm(testing.NewUserRealm(agent))
	r := revive(func() {
		AuthorizeAgentAction(cross(cur), owner, "bio1_passkey_commit_cccc", "bio2_voice_commit_dddd", 0, "blocked-tx")
	})
	if r == nil {
		t.Fatalf("expected panic when frozen agent attempts execution")
	}
}

func TestSoulboundCannotTransfer(cur realm, t *testing.T) {
	r := revive(func() {
		Transfer(cross(cur), address("g1thief0000000000000000000000000000000009"))
	})
	if r == nil {
		t.Fatalf("expected panic on Transfer of soulbound NFT")
	}
}

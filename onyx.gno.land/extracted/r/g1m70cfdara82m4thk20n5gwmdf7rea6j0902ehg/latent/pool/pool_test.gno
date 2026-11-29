package pool

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

func assertAborts(t *testing.T, name string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("%s: expected cross-realm abort, but succeeded", name)
	}
}

func TestEndToEndShieldedDepositAndWithdraw(cur realm, t *testing.T) {
	depositor := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	recipient := address(testPoolRecipientAddr)
	relayer := address(testPoolRelayerAddr)
	attacker := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	realmAddr := chain.PackageAddress("gno.land/r/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/pool")

	// Fund the realm's deposit envelope in testing context to mirror maketx call -send.
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(NativeDenom, DefaultDenomination)))
	testing.SetRealm(testing.NewUserRealm(depositor))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(NativeDenom, DefaultDenomination)))

	// 1. Deposit exact 1 GNOT with real commitment
	idx := Deposit(cross(cur), 1, testPoolCommitmentHex)
	if idx != 0 {
		t.Fatalf("expected leaf index 0, got %d", idx)
	}
	if gotRoot := GetPoolRoot(1); gotRoot != testPoolRootHex {
		t.Fatalf("on-chain IMT root mismatch:\n got: %s\nwant: %s", gotRoot, testPoolRootHex)
	}

	// 2. Front-running attempt: attacker swaps recipient address while reusing valid proof -> MUST FAIL
	testing.SetRealm(testing.NewUserRealm(attacker))
	testing.SetOriginSend(nil)
	assertAborts(t, "front-run recipient swap", func() {
		Withdraw(cross(cur), 1, testPoolRootHex, testPoolNullifierHex, attacker, relayer, testPoolRelayerFee, testPoolProofHex)
	})

	// 3. Relayer executes valid withdrawal on behalf of fresh recipient
	testing.SetRealm(testing.NewUserRealm(relayer))
	Withdraw(cross(cur), 1, testPoolRootHex, testPoolNullifierHex, recipient, relayer, testPoolRelayerFee, testPoolProofHex)

	if !IsNullifierSpent(1, testPoolNullifierHex) {
		t.Fatal("nullifier must be marked spent after withdrawal")
	}

	ro := banker.NewReadonlyBanker()
	wantRecipient := DefaultDenomination - testPoolRelayerFee
	if got := ro.GetCoin(recipient, NativeDenom); got != wantRecipient {
		t.Fatalf("recipient balance mismatch: got %d, want %d", got, wantRecipient)
	}
	if got := ro.GetCoin(relayer, NativeDenom); got != testPoolRelayerFee {
		t.Fatalf("relayer fee balance mismatch: got %d, want %d", got, testPoolRelayerFee)
	}
	if got := ro.GetCoin(realmAddr, NativeDenom); got != 0 {
		t.Fatalf("pool balance after full withdrawal should be 0, got %d", got)
	}

	// 4. Double-spend replay must panic
	assertAborts(t, "double spend replay", func() {
		Withdraw(cross(cur), 1, testPoolRootHex, testPoolNullifierHex, recipient, relayer, testPoolRelayerFee, testPoolProofHex)
	})

	// 5. Verify gnoweb Render() output
	rendered := Render("")
	if !strings.Contains(rendered, "1 GNOT Shielded Pool") {
		t.Fatalf("unexpected Render output:\n%s", rendered)
	}
}

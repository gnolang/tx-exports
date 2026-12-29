package pool

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
)

const user = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")

func setup(chainID string, coins chain.Coins) {
	entries, commitments, nullifiers = avl.Tree{}, avl.Tree{}, avl.Tree{}
	nextIndex, currentRoot = 0, emptyRoot
	ctx := testing.GetContext()
	ctx.ChainID = chainID
	ctx.OriginCaller = user
	ctx.OriginSend = coins
	ctx.CurrentRealm = testing.NewUserRealm(user)
	testing.SetContext(ctx)
}

func exact() chain.Coins { return chain.Coins{{"ugnot", Denomination}} }

func expectPanic(t *testing.T, want string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected panic %q", want)
	}
	if got, ok := r.(string); !ok || !strings.Contains(got, want) {
		t.Fatalf("expected panic %q, got %v", want, r)
	}
}

func balance(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, "ugnot") }

func TestDepositGuards(cur realm, t *testing.T) {
	dep := func() { Deposit(cross(cur), 0, commitment0, root0, depositProof0) }
	setup("gnoland-1", exact())
	expectPanic(t, "only accepted on onyx-1", dep)
	setup("onyx-1", chain.Coins{{"ugnot", Denomination - 1}})
	expectPanic(t, "must send exactly", dep)
	setup("onyx-1", nil)
	expectPanic(t, "must send exactly", dep)
	setup("onyx-1", chain.Coins{{"foo", 1}, {"ugnot", Denomination}})
	expectPanic(t, "must send exactly", dep)
	setup("onyx-1", exact())
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/wrapper"))
	expectPanic(t, "must be called directly", dep)

	setup("onyx-1", exact())
	expectPanic(t, "stale tree", func() { Deposit(cross(cur), 1, commitment0, root0, depositProof0) })
	expectPanic(t, "invalid deposit proof", func() { Deposit(cross(cur), 0, commitment1, root0, depositProof0) })
	expectPanic(t, "invalid deposit proof", func() { Deposit(cross(cur), 0, commitment0, root0, "00") })
	expectPanic(t, "canonical", func() { Deposit(cross(cur), 0, strings.ToUpper(commitment0), root0, depositProof0) })
	nextIndex = Capacity
	expectPanic(t, "pool is full", dep)
}

func TestLifecycle(cur realm, t *testing.T) {
	setup("onyx-1", exact())
	pool := chain.PackageAddress("gno.land/r/g17ed82zs0gf9rv5nyjj2zdks6epw7dvypy4fked/pool/v1")
	testing.IssueCoins(pool, chain.Coins{{"ugnot", 2 * Denomination}})
	Deposit(cross(cur), 0, commitment0, root0, depositProof0)
	expectPanic(t, "already deposited", func() { Deposit(cross(cur), 1, commitment0, root1, depositProof1) })
	Deposit(cross(cur), 1, commitment1, root1, depositProof1)
	if Entries(0, 10) != commitment0+root0+commitment1+root1 || Entries(1, 1) != commitment1+root1 {
		t.Fatal("unexpected entries")
	}

	wd := func(root int, nh string, to, relayer address, fee int64, proof string) func() {
		return func() { Withdraw(cross(cur), root, nh, to, relayer, fee, proof) }
	}
	expectPanic(t, "unknown root", wd(2, nullifier0, vecRecipient, vecRelayer, vecFee, withdrawProofOld))
	expectPanic(t, "invalid withdrawal proof", wd(0, nullifier0, user, vecRelayer, vecFee, withdrawProofOld))
	expectPanic(t, "invalid withdrawal proof", wd(0, nullifier0, vecRecipient, vecRecipient, vecFee, withdrawProofOld))
	expectPanic(t, "invalid withdrawal proof", wd(0, nullifier0, vecRecipient, vecRelayer, vecFee+1, withdrawProofOld))
	expectPanic(t, "invalid withdrawal proof", wd(1, nullifier0, vecRecipient, vecRelayer, vecFee, withdrawProofOld))
	expectPanic(t, "invalid fee", wd(0, nullifier0, vecRecipient, vecRelayer, -1, withdrawProofOld))
	expectPanic(t, "invalid fee", wd(0, nullifier0, vecRecipient, vecRelayer, Denomination+1, withdrawProofOld))
	expectPanic(t, "invalid recipient", wd(0, nullifier0, address("nope"), vecRelayer, vecFee, withdrawProofOld))

	before, relayerBefore := balance(vecRecipient), balance(vecRelayer)
	wd(0, nullifier0, vecRecipient, vecRelayer, vecFee, withdrawProofOld)()
	if balance(vecRecipient)-before != Denomination-vecFee || balance(vecRelayer)-relayerBefore != vecFee {
		t.Fatal("wrong payout")
	}
	if balance(pool) != Denomination {
		t.Fatal("pool balance does not match unspent notes")
	}
	expectPanic(t, "already spent", wd(1, nullifier0, vecRecipient, vecRelayer, vecFee, withdrawProofNew))
	expectPanic(t, "canonical", wd(1, strings.ToUpper(nullifier0), vecRecipient, vecRelayer, vecFee, withdrawProofNew))
	expectPanic(t, "canonical", wd(1, fieldOrder, vecRecipient, vecRelayer, vecFee, withdrawProofNew))
	if Nullifiers("", 10) != nullifier0 || Nullifiers(nullifier0, 10) != "" {
		t.Fatal("unexpected nullifiers")
	}
}

func TestExtDataHashMatchesClient(t *testing.T) {
	if extDataHash("gno.land/r/g17ed82zs0gf9rv5nyjj2zdks6epw7dvypy4fked/pool/v1", vecRecipient, vecRelayer, vecFee) != extHash {
		t.Fatal("ext data hash differs from circuits/lib.mjs")
	}
}

package escrow

import (
	"chain"
	"gno.land/p/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/testkit/v3"
	"testing"
	"time"
)

const coordinatorPath = "gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/coordinator/v3"

func TestRejectsPhantomPayment(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/wrapper"))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	testkit.AbortsWithMessage(t, cur, "direct user call required", func() {
		Deposit(cross(cur), "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc", testkit.TestAddress("recipient"), 100, time.Now().UnixMilli()+3600000, coordinatorPath)
	})
}

func TestRejectsWrongEnvelope(cur realm, t *testing.T) {
	sponsor := testkit.TestAddress("exact-sponsor")
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 99}})
	testkit.AbortsWithMessage(t, cur, "send the exact ugnot deposit", func() {
		Deposit(cross(cur), "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd", testkit.TestAddress("recipient"), 100, time.Now().UnixMilli()+3600000, coordinatorPath)
	})
}

func TestAnotherSponsorCannotPreemptDeposit(cur realm, t *testing.T) {
	digest := "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
	recipient := testkit.TestAddress("recipient")
	deadline := time.Now().UnixMilli() + 3600000
	for _, label := range []string{"owner-a", "owner-b"} {
		testing.SetRealm(testing.NewUserRealm(testkit.TestAddress(label)))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
		Deposit(cross(cur), digest, recipient, 100, deadline, coordinatorPath)
	}
	testkit.True(t, IsFunded(digest, testkit.TestAddress("owner-a")))
	testkit.True(t, IsFunded(digest, testkit.TestAddress("owner-b")))
}

func TestRefundAndReplay(cur realm, t *testing.T) {
	sponsor := testkit.TestAddress("refund-sponsor")
	recipient := testkit.TestAddress("refund-recipient")
	digest := "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
	deadline := time.Now().UnixMilli() + 3600000
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/escrow/v3"), chain.Coins{{Denom: "ugnot", Amount: 1000}})
	Deposit(cross(cur), digest, recipient, 100, deadline, coordinatorPath)
	testkit.AbortsWithMessage(t, cur, "commitment is still live", func() { Withdraw(cross(cur), digest) })
	testkit.AbortsWithMessage(t, cur, "deposit not authorized", func() { Release(cross(cur), digest, sponsor, recipient, 100, deadline) })
	testing.SetRealm(testing.NewCodeRealm(coordinatorPath))
	Unlock(cross(cur), digest, sponsor)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	Withdraw(cross(cur), digest)
	testkit.True(t, IsWithdrawn(digest, sponsor))
	testkit.False(t, IsFunded(digest, sponsor))
	testkit.AbortsWithMessage(t, cur, "deposit already consumed", func() { Withdraw(cross(cur), digest) })
}

func TestCancellationBeforeFundingCannotTrapFunds(cur realm, t *testing.T) {
	sponsor := testkit.TestAddress("cancel-first")
	digest := "1111111111111111111111111111111111111111111111111111111111111111"
	testing.SetRealm(testing.NewCodeRealm(coordinatorPath))
	Unlock(cross(cur), digest, sponsor)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	testkit.AbortsWithMessage(t, cur, "agreement was cancelled", func() { Deposit(cross(cur), digest, sponsor, 100, time.Now().UnixMilli()+3600000, coordinatorPath) })
}

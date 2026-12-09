package config

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestConfig(cur realm, t *testing.T) {
	deployer := testutils.TestAddress("deployer")
	other := testutils.TestAddress("other")
	owner = deployer // in unit tests init() ran with another origin caller

	t.Run("defaults", func(cur realm, t *testing.T) {
		if FeeThread() != 100_000 || FeeReply() != 10_000 || TipFeePct() != 1 {
			t.Fatal("defaults")
		}
	})

	t.Run("only the owner may change", func(cur realm, t *testing.T) {
		// cur.Previous() is not the owner here, so every owner call must fail.
		uassert.AbortsWithMessage(t, cur, "unauthorized: only the owner may do this", func() { SetFees(cross(cur), 1, 1, 1) })
		uassert.AbortsWithMessage(t, cur, "unauthorized: only the owner may do this", func() { TransferOwnership(cross(cur), other) })
		if FeeThread() != 100_000 || Owner() != deployer {
			t.Fatal("state changed by a non-owner")
		}
	})
}

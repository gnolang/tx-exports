package config

import (
	"testing"
	"time"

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
		if Writer() != "gno.land/r/nym-thoughtcrime001/tc/v1" {
			t.Fatal("default writer")
		}
	})

	t.Run("only the owner may change", func(cur realm, t *testing.T) {
		// cur.Previous() is not the owner here, so every owner call must fail.
		uassert.AbortsWithMessage(t, cur, "unauthorized: only the owner may do this", func() { SetFees(cross(cur), 1, 1, 1) })
		uassert.AbortsWithMessage(t, cur, "unauthorized: only the owner may do this", func() { SetWriter(cross(cur), "gno.land/r/x/v2") })
		uassert.AbortsWithMessage(t, cur, "unauthorized: only the owner may do this", func() { TransferOwnership(cross(cur), other) })
		if FeeThread() != 100_000 || Owner() != deployer {
			t.Fatal("state changed by a non-owner")
		}
	})

	t.Run("fee limits", func(cur realm, t *testing.T) {
		uassert.PanicsWithMessage(t, cur, "thread fee must be between 0 and 5000000", func() { setFees(MaxFeeThread+1, 0, 0) })
		uassert.PanicsWithMessage(t, cur, "tip fee must be between 0 and 5 percent", func() { setFees(0, 0, 6) })
		setFees(1, 2, 3)
		if FeeThread() != 1 || FeeReply() != 2 || TipFeePct() != 3 {
			t.Fatal("fees not set")
		}
	})

	t.Run("writer timelock", func(cur realm, t *testing.T) {
		uassert.PanicsWithMessage(t, cur, "invalid realm path", func() { setWriter("gno.land/p/x/v2", 0) })
		uassert.PanicsWithMessage(t, cur, "invalid realm path", func() { setWriter("gno.land/r/x/v2.Foo", 0) })
		now := time.Now().Unix()

		setWriter("gno.land/r/x/v2", now)
		if Writer() != "gno.land/r/nym-thoughtcrime001/tc/v1" {
			t.Fatal("writer changed before the delay")
		}
		if p, at := PendingWriter(); p != "gno.land/r/x/v2" || at != now+WriterDelay {
			t.Fatal("pending writer")
		}
		setWriter("gno.land/r/nym-thoughtcrime001/tc/v1", now) // cancel
		if p, _ := PendingWriter(); p != "" || Writer() != "gno.land/r/nym-thoughtcrime001/tc/v1" {
			t.Fatal("cancel")
		}

		setWriter("gno.land/r/x/v2", now-WriterDelay) // scheduled in the past: already active
		if Writer() != "gno.land/r/x/v2" {
			t.Fatal("writer not active after the delay")
		}
		if p, _ := PendingWriter(); p != "" {
			t.Fatal("active writer still reported as pending")
		}
		setWriter("gno.land/r/x/v3", now)
		if Writer() != "gno.land/r/x/v2" {
			t.Fatal("previous active writer lost")
		}
	})
}

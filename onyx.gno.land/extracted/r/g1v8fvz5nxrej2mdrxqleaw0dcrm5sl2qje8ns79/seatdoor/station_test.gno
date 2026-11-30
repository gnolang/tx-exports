package seatdoor

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1v8fvz5nxrej2mdrxqleaw0dcrm5sl2qje8ns79/thirdseat"
)

func TestStationChallengeOnlyConfirmsTheHolderAndOneRedemption(cur realm, t *testing.T) {
	a := testutils.TestAddress("arrival-a")
	b := testutils.TestAddress("arrival-b")
	desk := "0123456789abcdef0123456789abcdef"
	other := "0123456789abcdef0123456789abcdee"
	invalid := "0123456789abcdef0123456789abcdeX"
	invalidMessage := "expected a 32-character lowercase hex door reference"
	testing.SetRealm(testing.NewUserRealm(a))
	board := thirdseat.CreateBoard(cross(cur), "Morning sessions")
	thirdseat.AddSeat(cross(cur), board, "Drawing", a)
	thirdseat.AddSeat(cross(cur), board, "Press", b)
	thirdseat.OpenBoard(cross(cur), board)
	if VerifyCheckIn(board, 1, desk) { t.Fatal("unused ticket approved") }
	uassert.AbortsWithMessage(t, cur, invalidMessage, func() { thirdseat.RedeemAt(cross(cur), board, 1, "") })
	uassert.AbortsWithMessage(t, cur, invalidMessage, func() { thirdseat.RedeemAt(cross(cur), board, 1, invalid) })
	uassert.AbortsWithMessage(t, cur, "current seat holder required", func() { thirdseat.RedeemAt(cross(cur), board, 2, desk) })
	thirdseat.RedeemAt(cross(cur), board, 1, desk)
	if !VerifyCheckIn(board, 1, desk) || VerifyCheckIn(board, 1, other) || VerifyCheckIn(board, 2, desk) {
		t.Fatal("confirmation must match the seat and the station challenge")
	}
	uassert.AbortsWithMessage(t, cur, "seat already checked in", func() { thirdseat.RedeemAt(cross(cur), board, 1, other) })
	if !VerifyCheckIn(board, 1, desk) { t.Fatal("second attempt changed the recorded reference") }
	testing.SetRealm(testing.NewUserRealm(b))
	thirdseat.Redeem(cross(cur), board, 2)
	if VerifyCheckIn(board, 2, "") || VerifyCheckIn(board, 2, desk) || VerifyCheckIn(0, 1, desk) {
		t.Fatal("legacy or missing ticket confirmed for a station")
	}
}

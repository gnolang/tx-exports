package magnacoda_v4r2

import (
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

func TestExpiredHashJobRejectsAcceptanceAndRefunds(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
	startBal := feeBal(alice)
	id := postHash(cur, alice, "Known answer task", "Reveal the phrase I already committed to.", "research", 2000000, sha256Hex(knownPhrase), minRevealSecs)
	bidID := bid(cur, carol, id, 2000000, "ready")
	testing.SkipHeights(13)
	uassert.True(t, time.Now().After(mustGetTask(id).RevealBy))
	beforeRep := ReputationJSON(carol)
	escrow := feeRealmBal()

	urequire.AbortsWithMessage(t, cur, "the reveal deadline has passed; cancel the task to refund the poster", func() {
		accept(cur, alice, id, bidID)
	})
	tk := mustGetTask(id)
	uassert.Equal(t, StatusOpen, tk.Status)
	uassert.Equal(t, address(""), tk.Winner)
	uassert.Equal(t, 0, tk.WinningBidID)
	uassert.False(t, tk.Settled)
	uassert.Equal(t, escrow, feeRealmBal())

	cancel(cur, alice, id)
	uassert.Equal(t, StatusCancelled, mustGetTask(id).Status)
	uassert.True(t, mustGetTask(id).Settled)
	uassert.Equal(t, startBal+2000000, feeBal(alice))
	uassert.Equal(t, escrow-2000000, feeRealmBal())
	uassert.Equal(t, beforeRep, ReputationJSON(carol))
}

func TestHashJobAcceptsBidBeforeDeadline(cur realm, t *testing.T) {
	reset()
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
	id := postHash(cur, alice, "Known answer task", "Reveal the phrase I already committed to.", "research", 2000000, sha256Hex(knownPhrase), minRevealSecs)
	bidID := bid(cur, carol, id, 2000000, "ready")
	testing.SkipHeights(11)
	uassert.False(t, time.Now().After(mustGetTask(id).RevealBy))
	accept(cur, alice, id, bidID)
	uassert.Equal(t, StatusInProgress, mustGetTask(id).Status)
	reveal(cur, carol, id, knownPhrase)
	uassert.Equal(t, StatusCompleted, mustGetTask(id).Status)
}

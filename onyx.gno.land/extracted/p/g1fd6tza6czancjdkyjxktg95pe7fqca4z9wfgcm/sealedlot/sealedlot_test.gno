package sealedlot

import (
	"testing"
)

var (
	seller = address("g1seller00000000000000000000000000000000")
	alice  = address("g1alice000000000000000000000000000000000")
	bob    = address("g1bob00000000000000000000000000000000000")
	carol  = address("g1carol000000000000000000000000000000000")
)

func mustOK(t *testing.T, err error) {
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
}

func bid(t *testing.T, hs *House, id int, who address, amount, deposit int64, h int64) {
	mustOK(t, hs.Bid(id, who, Commitment(id, who, amount, "salt-"+string(who)), deposit, h))
}

func reveal(t *testing.T, hs *House, id int, who address, amount, h int64) {
	mustOK(t, hs.Reveal(id, who, amount, "salt-"+string(who), h))
}

// A worked auction: three bids of 70, 50 and 30 with a reserve of 40.
// Alice wins and pays Bob's 50; Carol's bid is below the reserve.
func TestSecondPriceAuction(t *testing.T) {
	hs := NewHouse()
	id, err := hs.Open(seller, "Lot", 40, 10, 5, 5)
	mustOK(t, err)
	bid(t, hs, id, alice, 70, 100, 11)
	bid(t, hs, id, bob, 50, 50, 12)
	bid(t, hs, id, carol, 30, 35, 15)
	if err := hs.Reveal(id, alice, 70, "salt-"+string(alice), 15); err != ErrNotRevealPhase {
		t.Fatalf("a reveal inside the commit window must be refused, got %v", err)
	}
	reveal(t, hs, id, alice, 70, 16)
	reveal(t, hs, id, bob, 50, 17)
	reveal(t, hs, id, carol, 30, 20)
	if err := hs.Settle(id, 20); err != ErrNotEnded {
		t.Fatalf("settling inside the reveal window must be refused, got %v", err)
	}
	mustOK(t, hs.Settle(id, 21))
	l, _ := hs.Lot(id)
	if !l.Sold || l.Winner != alice || l.Price != 50 {
		t.Fatalf("expected alice to win at 50, got sold=%t winner=%s price=%d", l.Sold, l.Winner, l.Price)
	}
	for who, want := range map[address]int64{seller: 50, alice: 50, bob: 50, carol: 35} {
		if got := hs.Credit(who); got != want {
			t.Fatalf("credit of %s: got %d, want %d", who, got, want)
		}
	}
	if hs.TotalHeld() != 0 || hs.TotalCredits() != 185 {
		t.Fatalf("all 185 deposited should now be credits, held=%d credits=%d", hs.TotalHeld(), hs.TotalCredits())
	}
}

func TestSingleBidPaysTheReserve(t *testing.T) {
	hs := NewHouse()
	id, _ := hs.Open(seller, "Lot", 25, 0, 2, 2)
	bid(t, hs, id, alice, 90, 90, 1)
	reveal(t, hs, id, alice, 90, 3)
	mustOK(t, hs.Settle(id, 5))
	l, _ := hs.Lot(id)
	if l.Price != 25 || hs.Credit(alice) != 65 || hs.Credit(seller) != 25 {
		t.Fatalf("a lone bid pays the reserve: price=%d alice=%d seller=%d", l.Price, hs.Credit(alice), hs.Credit(seller))
	}
}

func TestTieGoesToTheEarlierBidAtThatPrice(t *testing.T) {
	hs := NewHouse()
	id, _ := hs.Open(seller, "Lot", 0, 0, 2, 2)
	bid(t, hs, id, alice, 40, 40, 1)
	bid(t, hs, id, bob, 40, 40, 2)
	reveal(t, hs, id, bob, 40, 3)
	reveal(t, hs, id, alice, 40, 4)
	mustOK(t, hs.Settle(id, 5))
	l, _ := hs.Lot(id)
	if l.Winner != alice || l.Price != 40 {
		t.Fatalf("the earlier of two equal bids wins at that price, got %s at %d", l.Winner, l.Price)
	}
}

func TestUnrevealedAndBelowReserveAreRefunded(t *testing.T) {
	hs := NewHouse()
	id, _ := hs.Open(seller, "Lot", 100, 0, 2, 2)
	bid(t, hs, id, alice, 60, 80, 1)
	bid(t, hs, id, bob, 150, 150, 2)
	reveal(t, hs, id, alice, 60, 3)
	mustOK(t, hs.Settle(id, 5))
	l, _ := hs.Lot(id)
	if l.Sold || hs.Credit(alice) != 80 || hs.Credit(bob) != 150 || hs.Credit(seller) != 0 {
		t.Fatalf("nothing clears the reserve, so every deposit returns: sold=%t", l.Sold)
	}
}

func TestRejectedActions(t *testing.T) {
	hs := NewHouse()
	id, _ := hs.Open(seller, "Lot", 0, 0, 2, 2)
	cases := []struct {
		name string
		got  error
		want error
	}{
		{"seller bids", hs.Bid(id, seller, Commitment(id, seller, 5, "x"), 5, 1), ErrSellerBid},
		{"no deposit", hs.Bid(id, alice, Commitment(id, alice, 5, "x"), 0, 1), ErrNoDeposit},
		{"bad hash", hs.Bid(id, alice, "abc", 5, 1), ErrBadHash},
		{"unknown lot", hs.Bid(9, alice, Commitment(9, alice, 5, "x"), 5, 1), ErrNoLot},
		{"empty title", func() error { _, e := hs.Open(seller, "", 0, 0, 1, 1); return e }(), ErrBadTitle},
		{"zero window", func() error { _, e := hs.Open(seller, "t", 0, 0, 0, 1); return e }(), ErrBadWindows},
	}
	for _, c := range cases {
		if c.got != c.want {
			t.Fatalf("%s: got %v, want %v", c.name, c.got, c.want)
		}
	}
	mustOK(t, hs.Bid(id, alice, Commitment(id, alice, 10, "x"), 9, 1))
	if err := hs.Bid(id, alice, Commitment(id, alice, 10, "x"), 9, 2); err != ErrAlreadyBid {
		t.Fatalf("a second bid from one address must be refused, got %v", err)
	}
	if err := hs.Reveal(id, alice, 10, "y", 3); err != ErrHashMismatch {
		t.Fatalf("a wrong salt must be refused, got %v", err)
	}
	if err := hs.Reveal(id, alice, 10, "x", 3); err != ErrOverDeposit {
		t.Fatalf("a bid above its deposit must be refused, got %v", err)
	}
}

func TestWithdrawEmptiesCredits(t *testing.T) {
	hs := NewHouse()
	id, _ := hs.Open(seller, "Lot", 0, 0, 1, 1)
	bid(t, hs, id, alice, 10, 10, 1)
	mustOK(t, hs.Settle(id, 3))
	if got := hs.Withdraw(alice); got != 10 {
		t.Fatalf("expected a 10 refund, got %d", got)
	}
	if got := hs.Withdraw(alice); got != 0 || hs.TotalPaid() != 10 {
		t.Fatalf("a second withdraw must pay nothing, got %d (paid %d)", got, hs.TotalPaid())
	}
}

// A bidder who copies another bidder's sealed commitment cannot reveal it:
// the commitment includes the bidder's address.
func TestCopiedCommitmentCannotBeRevealed(t *testing.T) {
	hs := NewHouse()
	id, _ := hs.Open(seller, "Lot", 0, 0, 2, 2)
	h := Commitment(id, alice, 70, "secret")
	mustOK(t, hs.Bid(id, alice, h, 70, 1))
	mustOK(t, hs.Bid(id, bob, h, 70, 1))
	mustOK(t, hs.Reveal(id, alice, 70, "secret", 3))
	if err := hs.Reveal(id, bob, 70, "secret", 3); err != ErrHashMismatch {
		t.Fatalf("a copied commitment must not reveal, got %v", err)
	}
}

package stampcard

import (
	"strings"
	"testing"
)

var (
	ownerAddr = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	amyAddr   = address("g1mtmrdmqfu0aryqfl4aw65n35haw2wdjkh5p4cp")
	benAddr   = address("g1w4ek2u33ta047h6lta047h6lta047h6ldvdwpn")
)

func as(cur realm, addr address) {
	testing.SetRealm(testing.NewUserRealm(addr))
	_ = cur
}

func TestStampCardFlow(cur realm, t *testing.T) {
	programs = nil
	memberByKey = map[string]*member{}

	as(cur, ownerAddr)
	programID := CreateProgram(cross(cur), "Corner Coffee Club", "Free coffee", 3)
	if programID != 1 {
		t.Fatalf("programID = %d, want 1", programID)
	}
	if ProgramCount() != 1 {
		t.Fatalf("ProgramCount = %d, want 1", ProgramCount())
	}

	as(cur, amyAddr)
	if n := Join(cross(cur), programID, "Amy"); n != 1 {
		t.Fatalf("Amy join member count = %d, want 1", n)
	}
	as(cur, benAddr)
	if n := Join(cross(cur), programID, "Ben"); n != 2 {
		t.Fatalf("Ben join member count = %d, want 2", n)
	}
	if Members(programID) != 2 {
		t.Fatalf("Members = %d, want 2", Members(programID))
	}
	if StampsOf(programID, amyAddr) != 0 || IsRedeemable(programID, amyAddr) {
		t.Fatalf("Amy should start with an empty, non-redeemable card")
	}

	// The owner awards stamps; Amy's card fills up at exactly the cap.
	as(cur, ownerAddr)
	if n := AwardStamp(cross(cur), programID, amyAddr); n != 1 {
		t.Fatalf("Amy stamps = %d, want 1", n)
	}
	if n := AwardStamp(cross(cur), programID, amyAddr); n != 2 {
		t.Fatalf("Amy stamps = %d, want 2", n)
	}
	if IsRedeemable(programID, amyAddr) {
		t.Fatalf("Amy redeemable at 2/3, want not yet")
	}
	if n := AwardStamp(cross(cur), programID, benAddr); n != 1 {
		t.Fatalf("Ben stamps = %d, want 1", n)
	}
	if n := AwardStamp(cross(cur), programID, amyAddr); n != 3 {
		t.Fatalf("Amy stamps = %d, want 3", n)
	}
	if !IsRedeemable(programID, amyAddr) || IsRedeemable(programID, benAddr) {
		t.Fatalf("redeemable Amy/Ben = %v/%v, want true/false",
			IsRedeemable(programID, amyAddr), IsRedeemable(programID, benAddr))
	}

	// The public board shows the full progress bar and the redeem list.
	board := Render("")
	if !strings.Contains(board, "Corner Coffee Club") ||
		!strings.Contains(board, "███") ||
		!strings.Contains(board, "Ready to redeem") ||
		!strings.Contains(board, "Amy") ||
		!strings.Contains(board, "3/3 — redeemable") {
		t.Fatalf("board missing stamp state:\n%s", board)
	}
	// A single-program board works, and a bad path does not panic.
	if one := Render("1"); !strings.Contains(one, "Ben") {
		t.Fatalf("single-program board missing Ben:\n%s", one)
	}
	if bad := Render("99"); !strings.Contains(bad, "Program not found") {
		t.Fatalf("bad path board = %q, want not-found message", bad)
	}

	// Redeeming resets the card but keeps lifetime history.
	as(cur, amyAddr)
	if n := Redeem(cross(cur), programID); n != 1 {
		t.Fatalf("Amy rewards redeemed = %d, want 1", n)
	}
	if StampsOf(programID, amyAddr) != 0 || IsRedeemable(programID, amyAddr) {
		t.Fatalf("Amy card should be reset after redeem")
	}
	if LifetimeStampsOf(programID, amyAddr) != 3 || RewardsRedeemedOf(programID, amyAddr) != 1 {
		t.Fatalf("Amy lifetime/rewards = %d/%d, want 3/1",
			LifetimeStampsOf(programID, amyAddr), RewardsRedeemedOf(programID, amyAddr))
	}

	// After redeeming, the cap lifts and Amy can collect again.
	as(cur, ownerAddr)
	if n := AwardStamp(cross(cur), programID, amyAddr); n != 1 {
		t.Fatalf("Amy stamps after redeem = %d, want 1", n)
	}
	if LifetimeStampsOf(programID, amyAddr) != 4 {
		t.Fatalf("Amy lifetime = %d, want 4", LifetimeStampsOf(programID, amyAddr))
	}

	// Pausing keeps existing cards and totals visible on the board.
	SetActive(cross(cur), programID, false)
	board = Render("")
	if !strings.Contains(board, "Status: paused") ||
		!strings.Contains(board, "Members: 2") ||
		!strings.Contains(board, "Rewards redeemed: 1") {
		t.Fatalf("paused board missing totals:\n%s", board)
	}
	SetActive(cross(cur), programID, true)
}

func TestSecondProgramIsIndependent(cur realm, t *testing.T) {
	programs = nil
	memberByKey = map[string]*member{}

	as(cur, ownerAddr)
	coffee := CreateProgram(cross(cur), "Coffee Club", "Free coffee", 5)
	as(cur, benAddr)
	nails := CreateProgram(cross(cur), "Nail Studio Card", "Free polish change", 2)
	if coffee != 1 || nails != 2 || ProgramCount() != 2 {
		t.Fatalf("program IDs/count = %d/%d/%d, want 1/2/2", coffee, nails, ProgramCount())
	}

	// The same customer can hold cards in both programs, tracked apart.
	as(cur, amyAddr)
	Join(cross(cur), coffee, "Amy")
	Join(cross(cur), nails, "Amy")
	as(cur, ownerAddr)
	AwardStamp(cross(cur), coffee, amyAddr)
	as(cur, benAddr)
	AwardStamp(cross(cur), nails, amyAddr)
	AwardStamp(cross(cur), nails, amyAddr)

	if StampsOf(coffee, amyAddr) != 1 || IsRedeemable(coffee, amyAddr) {
		t.Fatalf("coffee card = %d stamps, want 1 and not redeemable", StampsOf(coffee, amyAddr))
	}
	if StampsOf(nails, amyAddr) != 2 || !IsRedeemable(nails, amyAddr) {
		t.Fatalf("nails card = %d stamps, want 2 and redeemable", StampsOf(nails, amyAddr))
	}
	if Members(coffee) != 1 || Members(nails) != 1 {
		t.Fatalf("members coffee/nails = %d/%d, want 1/1", Members(coffee), Members(nails))
	}
	// A stranger who never joined reads as zero, not an error.
	if StampsOf(coffee, benAddr) != 0 || LifetimeStampsOf(coffee, benAddr) != 0 {
		t.Fatalf("non-member should read as 0 stamps")
	}
}

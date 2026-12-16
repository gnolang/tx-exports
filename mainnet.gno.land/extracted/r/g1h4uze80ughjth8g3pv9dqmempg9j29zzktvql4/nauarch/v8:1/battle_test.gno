package nauarch

import (
	"crypto/sha256"
	"strconv"
	"strings"
	"testing"

	seabed "gno.land/p/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/seabed/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const (
	inviteKey    = "ed3903f032423c780b5c8cf3175d75743356a6b8ae0b171fa556a2f0e5ef15a9"
	inviteForBob = "4737b43cdb5fe69ff849b0b612565c84252b79a1d9a0ee69a0fab3122f7b1214293d29dfb3c2cc109d4c53f8214a0be895c69e8aae966d1e4f34c9f32f87fc08"
	inviteBattle = 901
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

type board struct {
	cells []int
	salts []seabed.Hash
}

func saltsFor(seed int) []seabed.Hash {
	s := make([]seabed.Hash, seabed.Cells)
	for i := range s {
		s[i] = seabed.Hash(sha256.Sum256([]byte{byte(seed), byte(i)}))
	}
	return s
}

func fleet(offset int) board {
	c := make([]int, seabed.Cells)
	for _, i := range []int{0, 1, 2, 3, 20, 21, 22, 26, 27, 28, 40, 41, 44, 45, 48, 49, 60, 62, 64, 66} {
		c[(i+offset)%seabed.Cells] = 1
	}
	return board{c, saltsFor(offset)}
}

func scattered() board {
	c := make([]int, seabed.Cells)
	for row := 0; row < seabed.Size; row += 2 {
		for col := 0; col < 8; col += 2 {
			c[row*seabed.Size+col] = 1
		}
	}
	return board{c, saltsFor(200)}
}

func (b board) cellsText() string {
	return fleetString(b.cells)
}

func (b board) saltsHex() string {
	var sb strings.Builder
	for _, h := range b.salts {
		sb.WriteString(h.String())
	}
	return sb.String()
}

func (b board) root() string { return seabed.BoardRoot(b.cells, b.salts).String() }

func (b board) proof(i int) string {
	var sb strings.Builder
	for _, h := range seabed.Proof(b.cells, b.salts, i) {
		sb.WriteString(h.String())
	}
	return sb.String()
}

func (b board) ships() []int {
	out := []int{}
	for i, c := range b.cells {
		if c == 1 {
			out = append(out, i)
		}
	}
	return out
}

func (b board) water() []int {
	out := []int{}
	for i, c := range b.cells {
		if c == 0 {
			out = append(out, i)
		}
	}
	return out
}

func exchange(t *testing.T, b *Battle, shooter address, target address, at board, cell int) {
	t.Helper()
	if err := b.fire(shooter, cell, now()); err != nil {
		t.Fatalf("fire %d: %v", cell, err)
	}
	if err := b.answer(target, cell, at.cells[cell] == 1, at.salts[cell], seabed.Proof(at.cells, at.salts, cell), now()); err != nil {
		t.Fatalf("answer %d: %v", cell, err)
	}
}

func skirmish(t *testing.T, b *Battle, a board, bb board, hits int) {
	t.Helper()
	exchange(t, b, bob, alice, a, a.water()[0])
	exchange(t, b, alice, bob, bb, bb.water()[0])
	for _, cell := range a.ships()[:hits] {
		exchange(t, b, bob, alice, a, cell)
	}
}

func TestFullBattleWithProofs(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	if load(id).Shooter != 1 {
		t.Fatal("the captain who joins is online, so he fires first")
	}
	for _, cell := range a.ships() {
		testing.SetRealm(testing.NewUserRealm(bob))
		Fire(cross(cur), id, cell)
		testing.SetRealm(testing.NewUserRealm(alice))
		Answer(cross(cur), id, cell, true, a.salts[cell].String(), a.proof(cell), NoCell)
	}
	battle := load(id)
	if battle.Status != Revealing || battle.Winner != 1 {
		t.Fatalf("bob should await his reveal: status=%d winner=%d", battle.Status, battle.Winner)
	}
	cb, _ := captainOf(bob)
	if cb.XP != 0 {
		t.Fatal("no XP before the winner proves a legal fleet")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, b.cellsText(), b.saltsHex())
	if battle.Status != Finished || battle.Winner != 1 || battle.Reason != FleetSunk {
		t.Fatalf("bob should have won: status=%d winner=%d reason=%d", battle.Status, battle.Winner, battle.Reason)
	}
	ca, _ := captainOf(alice)
	if cb.Wins != 1 || cb.XP != FleetCells*XPHit+XPWin+bountyCount(battle, 1)*BountyXP || ca.Losses != 1 || ca.XP != 0 {
		t.Fatalf("records wrong: bob wins=%d xp=%d, alice losses=%d xp=%d", cb.Wins, cb.XP, ca.Losses, ca.XP)
	}
	if gold.BalanceOf(alice) != StartGold || gold.BalanceOf(bob) != StartGold {
		t.Fatal("every captain starts with gold")
	}
	page := Render("battle/" + strconv.Itoa(id))
	for _, want := range []string{"Hits taken 20/20", "fleet legal", "data:image/svg+xml;base64,", "](" + home + ")", "](" + home + ":captain/" + bob.String() + ")"} {
		if !strings.Contains(page, want) {
			t.Fatalf("battle page lacks %q", want)
		}
	}
	index := Render("")
	if !strings.Contains(index, "]("+home+":battle/"+strconv.Itoa(id)+")") || !strings.Contains(index, "1 floors") {
		t.Fatal("index must link the battle and show the winner's tower")
	}
	if !strings.Contains(Render("captain/"+bob.String()), "Watchtower with 1 floors") {
		t.Fatal("captain page must draw the tower")
	}
}

func TestLyingAnswerIsRejected(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	Fire(cross(cur), id, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrLie.Error(), func() {
		Answer(cross(cur), id, 0, false, a.salts[0].String(), a.proof(0), NoCell)
	})
	uassert.AbortsWithMessage(t, cur, ErrHitKeepsTurn.Error(), func() {
		Answer(cross(cur), id, 0, true, a.salts[0].String(), a.proof(0), 50)
	})
	Answer(cross(cur), id, 0, true, a.salts[0].String(), a.proof(0), NoCell)
	if load(id).Shooter != 1 {
		t.Fatal("after a hit bob keeps the turn")
	}
}

func TestTurnsAndSeatsAreEnforced(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	uassert.AbortsWithMessage(t, cur, ErrOwnBattle.Error(), func() { JoinBattle(cross(cur), id, a.root(), "") })
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, ErrNotWaiting.Error(), func() { JoinBattle(cross(cur), id, b.root(), "") })
	uassert.AbortsWithMessage(t, cur, ErrNotPlayer.Error(), func() { Fire(cross(cur), id, 5) })
	uassert.AbortsWithMessage(t, cur, ErrNotPlayer.Error(), func() { Resign(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrNotYourTurn.Error(), func() { Fire(cross(cur), id, 5) })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrBadCell.Error(), func() { Fire(cross(cur), id, 100) })
	Fire(cross(cur), id, 99)
	uassert.AbortsWithMessage(t, cur, ErrNotYourTurn.Error(), func() { Fire(cross(cur), id, 98) })
	uassert.AbortsWithMessage(t, cur, ErrNoShot.Error(), func() {
		Answer(cross(cur), id, 99, false, a.salts[99].String(), a.proof(99), NoCell)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrWrongCell.Error(), func() {
		Answer(cross(cur), id, 98, false, a.salts[98].String(), a.proof(98), NoCell)
	})
	Answer(cross(cur), id, 99, false, a.salts[99].String(), a.proof(99), 0)
	testing.SetRealm(testing.NewUserRealm(bob))
	Answer(cross(cur), id, 0, false, b.salts[0].String(), b.proof(0), NoCell)
	uassert.AbortsWithMessage(t, cur, ErrShotTaken.Error(), func() { Fire(cross(cur), id, 99) })
	uassert.AbortsWithMessage(t, cur, ErrNoGame.Error(), func() { Fire(cross(cur), 99999999999, 1) })
}

func TestFleetRules(t *testing.T) {
	legal, _ := parseCells(fleet(0).cellsText())
	if err := validateFleet(legal); err != nil {
		t.Fatalf("legal fleet rejected: %v", err)
	}
	touching := append([]int{}, legal...)
	touching[60], touching[61] = 0, 1
	if validateFleet(touching) == nil {
		t.Fatal("ships that touch must be rejected")
	}
	short := append([]int{}, legal...)
	short[0] = 0
	if validateFleet(short) != ErrFleetCells {
		t.Fatal("a fleet with 19 cells must be rejected")
	}
	bent := make([]int, seabed.Cells)
	for _, i := range []int{0, 1, 11, 20, 21, 22, 26, 27, 28, 40, 41, 44, 45, 48, 49, 60, 62, 64, 66, 99} {
		bent[i] = 1
	}
	if validateFleet(bent) == nil {
		t.Fatal("a bent ship must be rejected")
	}
	long := make([]int, seabed.Cells)
	for _, i := range []int{0, 1, 2, 3, 4, 20, 21, 22, 26, 27, 40, 41, 44, 45, 48, 49, 60, 62, 64, 66} {
		long[i] = 1
	}
	if validateFleet(long) != ErrFleetLong {
		t.Fatal("a five-cell ship must be rejected")
	}
	if validateFleet(scattered().cells) != ErrFleetCount {
		t.Fatal("twenty single cells must be rejected")
	}
	if _, err := parseCells("01"); err != ErrFleetLetters {
		t.Fatal("short board string must fail")
	}
	if _, err := parseCells(strings.Repeat("2", seabed.Cells)); err != ErrFleetLetters {
		t.Fatal("letters other than 0 and 1 must fail")
	}
}

func TestCheaterWithIllegalFleetGetsNothing(cur realm, t *testing.T) {
	a, cheat := fleet(0), scattered()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(carol))
	JoinBattle(cross(cur), id, cheat.root(), "")
	b := load(id)
	for _, cell := range a.ships() {
		exchange(t, b, carol, alice, a, cell)
	}
	ca, _ := captainOf(alice)
	before := ca.XP
	Reveal(cross(cur), id, cheat.cellsText(), cheat.saltsHex())
	cc, _ := captainOf(carol)
	if b.Status != Finished || b.Winner != 0 || b.Reason != IllegalFleet {
		t.Fatalf("illegal fleet must hand the win to alice: status=%d winner=%d reason=%d", b.Status, b.Winner, b.Reason)
	}
	if cc.XP != 0 || cc.Wins != 0 || cc.Losses != 1 || ca.XP != before+XPWin {
		t.Fatalf("cheater must earn nothing: carol xp=%d wins=%d, alice xp gain=%d", cc.XP, cc.Wins, ca.XP-before)
	}
	if page := Render("battle/" + strconv.Itoa(id)); !strings.Contains(page, "opponent's fleet was illegal") {
		t.Fatalf("the page blames the cheater, not the winner: %s", page)
	}
}

func TestInviteIsBoundToTheInvitedCaptain(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	nextID = inviteBattle - 1
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrBadInvite.Error(), func() { OpenBattle(cross(cur), a.root(), "abcd") })
	id := OpenBattle(cross(cur), a.root(), inviteKey)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, ErrBadInvite.Error(), func() { JoinBattle(cross(cur), id, b.root(), inviteForBob) })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrBadInvite.Error(), func() { JoinBattle(cross(cur), id, b.root(), "") })
	JoinBattle(cross(cur), id, b.root(), inviteForBob)
	if load(id).Status != Playing {
		t.Fatal("the signed invite must seat bob")
	}
}

func TestEarlyExitIsNoContest(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	ca, _ := captainOf(alice)
	wins, xp := ca.Wins, ca.XP
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	Resign(cross(cur), id)
	battle := load(id)
	if battle.Status != Finished || battle.scored() || ca.Wins != wins || ca.XP != xp {
		t.Fatal("resigning before 20 answered shots must not score")
	}
	uassert.AbortsWithMessage(t, cur, ErrOver.Error(), func() { Resign(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, ErrOver.Error(), func() { ClaimTimeout(cross(cur), id) })
	if !strings.Contains(Render("battle/"+strconv.Itoa(id)), "no contest") {
		t.Fatal("page must call it a no contest")
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	id2 := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id2, b.root(), "")
	uassert.AbortsWithMessage(t, cur, ErrTooEarly.Error(), func() { ClaimTimeout(cross(cur), id2) })
	testing.SkipHeights(MoveTimeout + 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	ClaimTimeout(cross(cur), id2)
	if b2 := load(id2); b2.Winner != 0 || b2.Reason != TimedOut || b2.scored() || ca.Wins != wins {
		t.Fatal("an ambush timeout with no shots must not score")
	}
}

func TestConcessionStillNeedsAReveal(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	battle := load(id)
	skirmish(t, battle, a, b, 18)
	uassert.AbortsWithMessage(t, cur, ErrNotDecided.Error(), func() { Reveal(cross(cur), id, b.cellsText(), b.saltsHex()) })
	testing.SetRealm(testing.NewUserRealm(alice))
	Resign(cross(cur), id)
	if battle.Status != Revealing || battle.Winner != 1 || battle.Reason != Resigned {
		t.Fatalf("after 20 shots a resignation waits for the winner's reveal: status=%d", battle.Status)
	}
	cb, _ := captainOf(bob)
	ca, _ := captainOf(alice)
	wins, xp := cb.Wins, cb.XP
	Reveal(cross(cur), id, a.cellsText(), a.saltsHex())
	if battle.Status != Revealing || !battle.Sides[0].Revealed {
		t.Fatal("the loser may reveal, but it decides nothing")
	}
	uassert.AbortsWithMessage(t, cur, ErrRevealed.Error(), func() { Reveal(cross(cur), id, a.cellsText(), a.saltsHex()) })
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, ErrNotPlayer.Error(), func() { Reveal(cross(cur), id, b.cellsText(), b.saltsHex()) })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrBadReveal.Error(), func() { Reveal(cross(cur), id, b.cellsText(), a.saltsHex()) })
	lossesBefore := ca.Losses
	Reveal(cross(cur), id, b.cellsText(), b.saltsHex())
	if battle.Status != Finished || battle.Reason != Resigned || cb.Wins != wins+1 || cb.XP != xp+18*XPHit+XPWin || ca.Losses != lossesBefore+1 {
		t.Fatalf("a proven fleet keeps the win: status=%d reason=%d wins=%d xp gain=%d", battle.Status, battle.Reason, cb.Wins-wins, cb.XP-xp)
	}
}

func TestWinnerWhoHidesTheFleetLoses(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	battle := load(id)
	skirmish(t, battle, a, b, 18)
	must(battle.fire(bob, a.ships()[18], now()))
	testing.SkipHeights(MoveTimeout + 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimTimeout(cross(cur), id)
	if battle.Status != Revealing || battle.Winner != 1 || battle.Reason != TimedOut {
		t.Fatalf("alice stalled on an answer, bob leads pending his reveal: status=%d winner=%d", battle.Status, battle.Winner)
	}
	uassert.AbortsWithMessage(t, cur, ErrTooEarly.Error(), func() { ClaimTimeout(cross(cur), id) })
	cb, _ := captainOf(bob)
	ca, _ := captainOf(alice)
	bobXP, aliceXP, aliceWins := cb.XP, ca.XP, ca.Wins
	testing.SkipHeights(RevealTimeout + 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	ClaimTimeout(cross(cur), id)
	if battle.Status != Finished || battle.Winner != 0 || battle.Reason != RevealTimedOut {
		t.Fatalf("no reveal, the win flips: status=%d winner=%d reason=%d", battle.Status, battle.Winner, battle.Reason)
	}
	if cb.XP != bobXP || ca.XP != aliceXP+XPWin || ca.Wins != aliceWins+1 {
		t.Fatal("the captain who hid his fleet earns nothing, the other gets the win")
	}
}

func TestLobbyWithdrawAndExpiry(cur realm, t *testing.T) {
	a := fleet(0)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	Resign(cross(cur), id)
	if _, ok := find(id); ok {
		t.Fatal("a withdrawn battle is removed and its deposit released")
	}
	id2 := OpenBattle(cross(cur), a.root(), "")
	uassert.AbortsWithMessage(t, cur, ErrTooEarly.Error(), func() { ClaimTimeout(cross(cur), id2) })
	testing.SkipHeights(LobbyTimeout + 1)
	testing.SetRealm(testing.NewUserRealm(carol))
	ClaimTimeout(cross(cur), id2)
	if _, ok := find(id2); ok {
		t.Fatal("an expired open battle is removed")
	}
}

func TestRenderHandlesBadPaths(t *testing.T) {
	for _, path := range []string{"battle/0", "battle/-4", "battle/99999999999", "battle/x", "captain/nobody", "elsewhere"} {
		if !strings.Contains(Render(path), "# Not found") {
			t.Fatalf("%q must render Not found", path)
		}
	}
	if cellName(0) != "A1" || cellName(9) != "J1" || cellName(99) != "J10" {
		t.Fatal("cell names follow the board labels")
	}
}

var navy = testutils.TestAddress("nauarch")

func TestNauarchBattlePaysTheBounty(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, ownable.ErrUnauthorized.Error(), func() { SetNauarch(cross(cur), navy) })
	testing.SetRealm(testing.NewUserRealm(admin.Owner()))
	SetNauarch(cross(cur), navy)
	if Treasury() < TreasurySeed || EntryFee() != BaseEntry || Bounty() != BountyCap {
		t.Fatalf("seeded treasury: %d entry %d bounty %d", Treasury(), EntryFee(), Bounty())
	}
	p, n := fleet(0), fleet(10)
	dave := testutils.TestAddress("dave")
	testing.SetRealm(testing.NewUserRealm(dave))
	id := ChallengeNauarch(cross(cur), p.root(), 0)
	if gold.BalanceOf(dave) != StartGold-TierEntry(0) || !strings.Contains(NauarchJobs(), strconv.Itoa(id)+" 0 ") {
		t.Fatal("the entry fee goes to escrow and the battle waits for the Nauarch")
	}
	if page := Render("battle/" + strconv.Itoa(id)); strings.Contains(page, "Empty seat") || !strings.Contains(page, "Lieutenant Brack") {
		t.Fatalf("a battle against his side never offers the seat to anyone else: %s", page)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrNauarchSeat.Error(), func() { JoinBattle(cross(cur), id, n.root(), "") })
	uassert.AbortsWithMessage(t, cur, ErrNotNauarch.Error(), func() { Speak(cross(cur), id, "Ahoy") })
	testing.SetRealm(testing.NewUserRealm(navy))
	uassert.AbortsWithMessage(t, cur, ErrSelfBattle.Error(), func() { ChallengeNauarch(cross(cur), n.root(), 0) })
	JoinBattle(cross(cur), id, n.root(), "")
	Speak(cross(cur), id, "I have read forty fleets. Yours will be forty-one.")
	uassert.AbortsWithMessage(t, cur, ErrLineLength.Error(), func() { Speak(cross(cur), id, strings.Repeat("a", MaxLine+1)) })
	b := load(id)
	exchange(t, b, navy, dave, p, p.water()[0])
	for _, cell := range n.ships() {
		exchange(t, b, dave, navy, n, cell)
	}
	if Marks(id, 1)[n.ships()[0]] != '2' {
		t.Fatal("marks are readable for the client and the agent")
	}
	treasuryBefore := Treasury()
	testing.SetRealm(testing.NewUserRealm(dave))
	Reveal(cross(cur), id, p.cellsText(), p.saltsHex())
	if b.Status != Finished || b.Winner != 0 {
		t.Fatal("dave sank the Nauarch and proved his fleet")
	}
	extra := int64(bountyCount(b, 0) * BountyGold)
	if gold.BalanceOf(dave) != StartGold+Tiers[0].Cap+extra || Treasury() != treasuryBefore-Tiers[0].Cap-extra {
		t.Fatalf("stake back plus bounty: dave %d treasury %d", gold.BalanceOf(dave), Treasury())
	}
	if LadderOf(dave) != 1 || !strings.Contains(PlayerJSON(dave), `"ladder":1`) || !strings.Contains(GameJSON(id), `"tier":0`) {
		t.Fatal("beating the lieutenant opens the commodore")
	}
	if boards != 1 || heat[p.ships()[0]] != 1 || !strings.HasPrefix(Heat(), "1,") {
		t.Fatal("dave's proven board is charted on the Admiralty map")
	}
	if shotBoards != 1 || shotHeat[n.ships()[0]] != 1 || shotHeat[n.ships()[OpeningShots]] != 0 {
		t.Fatal("dave's opening shots feed the map of where captains fire")
	}
	prof := ProfileJSON(dave)
	if !strings.Contains(prof, `"boards":1,`) || !strings.HasPrefix(prof, `{"account":`) {
		t.Fatalf("dave has a captain profile: %s", prof)
	}
	pf, ok := profileOf(dave)
	if !ok || pf.Hide[p.ships()[0]] != 1 || pf.Opens[n.ships()[0]] != 1 || pf.Opens[n.ships()[ProfileOpens]] != 0 {
		t.Fatal("the profile remembers where dave hid and where he opened fire")
	}
	if !strings.Contains(AdmiraltyJSON(), `"shot_boards":1`) {
		t.Fatal("the shot map is published")
	}
	if !strings.Contains(Render("admiralty"), "charted from 1 boards") || !strings.Contains(Render(""), "Admiralty map") {
		t.Fatal("the Admiralty map is published")
	}
	if !strings.Contains(NauarchJobs(), strconv.Itoa(id)+" 3 ") || !strings.HasSuffix(NauarchJobs(), " 1 1 0") {
		t.Fatalf("a battle he lost waits in his queue for his reveal: %s", NauarchJobs())
	}
	testing.SetRealm(testing.NewUserRealm(navy))
	Reveal(cross(cur), id, n.cellsText(), n.saltsHex())
	if strings.Contains(NauarchJobs(), strconv.Itoa(id)+" ") || !load(id).Sides[1].Valid {
		t.Fatal("his reveal is checked and the battle leaves his queue")
	}
	if page := Render("captain/" + navy.String()); !strings.Contains(page, "holds no rank") || strings.Contains(page, "Ensign") {
		t.Fatalf("the Nauarch's page is not a captain's page: %s", page)
	}
	if page := Render("battle/" + strconv.Itoa(id)); !strings.Contains(page, "### Lieutenant Brack") {
		t.Fatalf("a battle page names the rung that was fought: %s", page)
	}
	if strings.Contains(Render(""), "| "+captainLink(navy)+" |") {
		t.Fatal("the captains table leaves the Nauarch out")
	}
}

func TestNauarchWinTakesTheStake(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin.Owner()))
	SetNauarch(cross(cur), navy)
	p, n := fleet(0), fleet(10)
	erin := testutils.TestAddress("erin")
	testing.SetRealm(testing.NewUserRealm(erin))
	id := ChallengeNauarch(cross(cur), p.root(), 0)
	testing.SetRealm(testing.NewUserRealm(navy))
	JoinBattle(cross(cur), id, n.root(), "")
	b := load(id)
	exchange(t, b, navy, erin, p, p.water()[0])
	exchange(t, b, erin, navy, n, n.water()[0])
	for _, cell := range p.ships() {
		exchange(t, b, navy, erin, p, cell)
	}
	before := Treasury()
	testing.SetRealm(testing.NewUserRealm(navy))
	Reveal(cross(cur), id, n.cellsText(), n.saltsHex())
	if b.Winner != 1 || Treasury() != before+TierEntry(0) || gold.BalanceOf(erin) != StartGold-TierEntry(0) || LadderOf(erin) != 0 {
		t.Fatal("the Nauarch keeps the stake when he wins")
	}
	testing.SetRealm(testing.NewUserRealm(erin))
	Reveal(cross(cur), id, p.cellsText(), p.saltsHex())
	if heat[p.ships()[0]] < 1 {
		t.Fatal("the loser's proven board also feeds the map")
	}
	if nauarchBoards < 1 || nauarchHide[n.ships()[0]] < 1 || !strings.Contains(AdmiraltyJSON(), `"nauarch_boards":`) {
		t.Fatal("the Nauarch's own proven fleets are charted apart")
	}
	if ProfileJSON(testutils.TestAddress("nobody")) != "null" {
		t.Fatal("an unknown captain has no profile")
	}
}

func TestNauarchNoShowRefunds(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin.Owner()))
	SetNauarch(cross(cur), navy)
	frank := testutils.TestAddress("frank")
	testing.SetRealm(testing.NewUserRealm(frank))
	id := ChallengeNauarch(cross(cur), fleet(0).root(), 0)
	testing.SkipHeights(LobbyTimeout + 1)
	ClaimTimeout(cross(cur), id)
	if gold.BalanceOf(frank) != StartGold {
		t.Fatal("a challenge the Nauarch never took is refunded")
	}
}

func TestJSONViewsForTheGameClient(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	gina := testutils.TestAddress("gina")
	testing.SetRealm(testing.NewUserRealm(gina))
	id := OpenBattle(cross(cur), a.root(), "")
	if ActiveBattleOf(gina) != id || !strings.Contains(PlayerJSON(gina), `"active":`+strconv.Itoa(id)) {
		t.Fatal("the captain's active battle is tracked")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	Fire(cross(cur), id, a.water()[0])
	g := GameJSON(id)
	for _, want := range []string{`"status":"Playing"`, `"pending_index":` + strconv.Itoa(a.water()[0]), `"turn":"` + gina.String() + `"`, `"mode":"PvP"`, `"root_a":"` + a.root() + `"`} {
		if !strings.Contains(g, want) {
			t.Fatalf("game json lacks %s: %s", want, g)
		}
	}
	if !strings.Contains(HistoryJSON(id), `{"n":0,`) || !strings.Contains(HistoryJSON(id), `"result":"Pending"`) || !strings.Contains(g, `"shots":1,`) {
		t.Fatal("the pending shot is in the history and counted in shots")
	}
	testing.SetRealm(testing.NewUserRealm(gina))
	Answer(cross(cur), id, a.water()[0], false, a.salts[a.water()[0]].String(), a.proof(a.water()[0]), b.ships()[0])
	testing.SetRealm(testing.NewUserRealm(bob))
	Answer(cross(cur), id, b.ships()[0], true, b.salts[b.ships()[0]].String(), b.proof(b.ships()[0]), NoCell)
	h := HistoryJSON(id)
	if !strings.Contains(h, `"n":0,"by":"`+bob.String()+`","index":`+strconv.Itoa(a.water()[0])+`,"result":"Miss"`) || !strings.Contains(h, `"n":1,"by":"`+gina.String()+`","index":`+strconv.Itoa(b.ships()[0])+`,"result":"Hit"`) {
		t.Fatalf("history is ordered with shooter and result: %s", h)
	}
	Resign(cross(cur), id)
	if ActiveBattleOf(gina) != 0 || ActiveBattleOf(bob) != 0 {
		t.Fatal("a finished battle is no longer active")
	}
	if GameJSON(0) != "null" || HistoryJSON(0) != "[]" || PlayerJSON(testutils.TestAddress("nobody")) != "null" {
		t.Fatal("missing things read as null")
	}
	if !strings.HasPrefix(AdmiraltyJSON(), `{"heat":[`) || !strings.Contains(ConfigJSON(), `"move_timeout_blocks":180`) || !strings.Contains(ConfigJSON(), `"start_gold":"100"`) || !strings.Contains(TreasuryJSON(), `"threshold":"500"`) {
		t.Fatal("treasury, map and config views are published")
	}
}

func TestNickname(cur realm, t *testing.T) {
	alice := testutils.TestAddress("nick-alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	SetNickname(cross(cur), "Grace O Malley")
	if name(alice) != "Grace O Malley" {
		t.Fatalf("nickname not used: %s", name(alice))
	}
	if !strings.Contains(PlayerJSON(alice), `"display_name":"Grace O Malley"`) {
		t.Fatalf("player json misses nickname: %s", PlayerJSON(alice))
	}
	for _, bad := range []string{"ab", " Lead", "g1impostor", "9lives", "Bad<b>", "two  spaces", "aaaaaaaaaaaaaaaaaaaaaaaaa"} {
		if validNickname(bad) {
			t.Fatalf("accepted %q", bad)
		}
	}
	uassert.AbortsWithMessage(t, cur, ErrNickname.Error(), func() { SetNickname(cross(cur), "x") })
	page := CaptainsJSON(0, 500)
	if !strings.Contains(page, `"name":"Grace O Malley"`) || !strings.HasPrefix(page, `{"total":`) {
		t.Fatalf("captains page misses the captain: %s", page)
	}
	if CaptainsJSON(1000000, 5) != `{"total":`+strconv.Itoa(captains.Size())+`,"captains":[]}` {
		t.Fatal("an offset past the end is an empty page")
	}
}

func TestTheLadderOpensOneCaptainAtATime(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin.Owner()))
	SetNauarch(cross(cur), navy)
	hugo := testutils.TestAddress("ladder-hugo")
	testing.SetRealm(testing.NewUserRealm(hugo))
	uassert.AbortsWithMessage(t, cur, ErrTierLocked.Error(), func() { ChallengeNauarch(cross(cur), fleet(0).root(), 1) })
	uassert.AbortsWithMessage(t, cur, ErrNoTier.Error(), func() { ChallengeNauarch(cross(cur), fleet(0).root(), len(Tiers)) })
	uassert.AbortsWithMessage(t, cur, ErrNoTier.Error(), func() { ChallengeNauarch(cross(cur), fleet(0).root(), -1) })
	for tier := 0; tier < len(Tiers)-1; tier++ {
		if TierEntry(tier) >= TierEntry(tier+1) || TierBounty(tier) >= TierBounty(tier+1) {
			t.Fatalf("stakes and bounties rise up the ladder at tier %d", tier)
		}
	}
	if !strings.Contains(TreasuryJSON(), `"name":"Commodore Hale"`) {
		t.Fatal("the ladder is published")
	}
}

func TestTheWatchtowerHasOneFloorPerWin(t *testing.T) {
	for _, wins := range []int{0, 1, 3} {
		if got := strings.Count(towerSVG(wins), `fill="#8c97a3"`); got != wins {
			t.Fatalf("%d wins drew %d floors", wins, got)
		}
	}
}

func TestRenderSpeaksPlainly(t *testing.T) {
	if percent(1, 3) != 33 || percent(2, 3) != 67 || percent(5, 0) != 0 {
		t.Fatalf("percent rounds to the nearest: %d %d", percent(1, 3), percent(2, 3))
	}
	if towerCap(3) != "" || !strings.Contains(towerCap(maxFloors+1), "drawn up to") {
		t.Fatal("the tower text says when the drawing stops")
	}
}

package undercup

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nym-undercup001/cup"
	ld "gno.land/p/nym-undercup001/liarsdice"
)

const (
	realmPath = "gno.land/r/nym-undercup001/undercup"
	buyIn     = int64(1_000_000)
	chainLen  = 40
)

// player is a test wallet with its own hash chain, as the web client keeps.
type player struct {
	addr  address
	links [][]byte
	next  int // index of the next link to reveal
}

func newPlayer(name string) *player {
	return &player{
		addr:  testutils.TestAddress(name),
		links: cup.Chain([]byte("seed of "+name), chainLen),
		next:  1,
	}
}

func (p *player) tip() string { return cup.Encode(p.links[0]) }

// link returns the next link to reveal and moves past it.
func (p *player) link() string {
	l := cup.Encode(p.links[p.next])
	p.next++
	return l
}

// peek is the link a reveal would show now: the one this round's hand is
// rolled from.
func (p *player) peek() []byte { return p.links[p.next] }

// user is a wallet calling directly. testing.SetRealm applies to the frame
// that calls it, so tests call it inline right before each move.
func user(p *player) runtime.Realm { return testing.NewUserRealm(p.addr) }

// send sets the coins attached to the next call (0 for none).
func send(amount int64) {
	if amount == 0 {
		testing.SetOriginSend(nil)
		return
	}
	testing.SetOriginSend(chain.Coins{{"ugnot", amount}})
}

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, "ugnot")
}

// reset clears realm state between tests.
func reset() {
	tables = avl.Tree{}
	live = avl.Tree{}
	stats = avl.Tree{}
	lastID = 0
}

// openTable seats players at a fresh table and runs the shake.
func openTable(cur realm, t *testing.T, dice int, players ...*player) int {
	pkg := chain.PackageAddress(realmPath)
	testing.IssueCoins(pkg, chain.Coins{{"ugnot", buyIn * int64(len(players))}})
	testing.SetRealm(user(players[0]))
	send(buyIn)
	id := NewTable(cross(cur), len(players)+1, dice, 60, players[0].tip())
	for _, p := range players[1:] {
		testing.SetRealm(user(p))
		send(buyIn)
		Join(cross(cur), id, p.tip())
	}
	testing.SetRealm(user(players[0]))
	send(0)
	Start(cross(cur), id)
	for _, p := range players {
		testing.SetRealm(user(p))
		send(0)
		Reveal(cross(cur), id, p.link())
	}
	return id
}

func TestFullGame(cur realm, t *testing.T) {
	reset()
	alice, bob, cara := newPlayer("alice"), newPlayer("bob"), newPlayer("cara")
	ps := []*player{alice, bob, cara}
	id := openTable(cur, t, 3, ps...)
	tb := mustTable(id)
	uassert.Equal(t, Bidding.String(), tb.Phase.String())
	uassert.Equal(t, 1, tb.Round)
	uassert.Equal(t, buyIn*3, tb.Pot)

	before := map[address]int64{}
	for _, p := range ps {
		before[p.addr] = balance(p.addr)
	}

	// Play to the end with a simple strategy: each player knows only their
	// own hand (rolled off-chain, as the client does). Call when the bid
	// asks for more than your own count plus a third of the other dice,
	// otherwise raise to the lowest bid on your best face.
	for steps := 0; tb.Phase != Over; steps++ {
		if steps > 500 {
			t.Fatal("game did not end")
		}
		switch tb.Phase {
		case Bidding:
			p := ps[tb.Turn]
			mine := cup.Roll(p.peek(), []byte(tb.Salt), tb.Seats[tb.Turn].Dice)
			others := tb.TotalDice() - len(mine)
			testing.SetRealm(user(p))
			send(0)
			bid := tb.CurrentBid()
			if !bid.IsZero() && bid.Qty > ld.Count([][]int{mine}, bid.Face)+others/3 {
				Call(cross(cur), id)
				continue
			}
			face, bestN := 2, -1
			for f := 2; f <= 6; f++ {
				if n := ld.Count([][]int{mine}, f); n > bestN {
					face, bestN = f, n
				}
			}
			qty := ld.Lowest(tb.CurrentBid(), tb.TotalDice())[face]
			if qty == 0 {
				Call(cross(cur), id)
				continue
			}
			Bid(cross(cur), id, qty, face)
		case Lifting:
			for i, s := range tb.Seats {
				if s.Out == In && !s.Shown {
					testing.SetRealm(user(ps[i]))
					send(0)
					Reveal(cross(cur), id, ps[i].link())
					break
				}
			}
		default:
			t.Fatalf("unexpected phase %s", tb.Phase)
		}
	}

	// Each round took exactly one die, and only the winner has dice left.
	uassert.True(t, tb.Winner >= 0, "no winner")
	left := 0
	for i, s := range tb.Seats {
		if i != tb.Winner {
			uassert.Equal(t, 0, s.Dice)
		}
		left += s.Dice
	}
	uassert.True(t, left >= 1, "winner has no dice")
	uassert.Equal(t, 3*3-left, len(tb.Rounds))

	// Anyone can re-check every round from the logged links alone.
	for _, r := range tb.Rounds {
		var hands [][]int
		for i := range tb.Seats {
			l := r.LinkOf(i)
			if l == nil {
				continue
			}
			shown := r.HandOf(i)
			h := cup.Roll(l, []byte(r.Salt), len(shown))
			for k := range h {
				uassert.Equal(t, h[k], shown[k])
			}
			hands = append(hands, h)
		}
		uassert.Equal(t, r.Count, ld.Count(hands, r.BidFace))
		if r.Count >= r.BidQty {
			uassert.Equal(t, r.Caller, r.Loser)
		} else {
			uassert.Equal(t, r.Bidder, r.Loser)
		}
	}

	// The winner was paid the whole pot.
	winner := tb.Seats[tb.Winner].Player
	uassert.Equal(t, before[winner]+buyIn*3, balance(winner))
	uassert.Equal(t, int64(0), tb.Pot)
	uassert.Equal(t, 1, GetStats(winner).Wins)
	uassert.False(t, live.Has(key(id)), "finished table still listed as live")

	calls, caught := 0, 0
	for _, p := range ps {
		st := GetStats(p.addr)
		uassert.Equal(t, 1, st.Games)
		calls += st.Calls
		caught += st.Caught
	}
	uassert.Equal(t, len(tb.Rounds), calls)
	uassert.True(t, caught <= calls)
}

func TestHandsStayHiddenUntilLift(cur realm, t *testing.T) {
	reset()
	alice, bob := newPlayer("alice"), newPlayer("bob")
	id := openTable(cur, t, 5, alice, bob)
	tb := mustTable(id)
	// The realm knows the salt but holds only the links revealed so far,
	// which are one step behind the links the hands are rolled from.
	for i, p := range []*player{alice, bob} {
		uassert.Equal(t, cup.Encode(p.links[1]), cup.Encode([]byte(tb.Seats[i].Link)))
		uassert.False(t, cup.Encode(p.peek()) == cup.Encode([]byte(tb.Seats[i].Link)))
	}
}

func TestRejectsWrongLink(cur realm, t *testing.T) {
	reset()
	alice, bob := newPlayer("alice"), newPlayer("bob")
	id := openTable(cur, t, 2, alice, bob)
	tb := mustTable(id)
	ps := []*player{alice, bob}
	testing.SetRealm(user(ps[tb.Turn]))
	send(0)
	Bid(cross(cur), id, 1, 3)
	testing.SetRealm(user(ps[tb.Turn]))
	send(0)
	Call(cross(cur), id)

	// Skipping a link, reusing an old one or sending someone else's all fail.
	testing.SetRealm(user(alice))
	send(0)
	uassert.AbortsWithMessage(t, cur, errBadLink.Error(), func(cur realm) {
		Reveal(cur, id, cup.Encode(alice.links[3]))
	})
	uassert.AbortsWithMessage(t, cur, errBadLink.Error(), func(cur realm) {
		Reveal(cur, id, cup.Encode(alice.links[1]))
	})
	uassert.AbortsWithMessage(t, cur, errBadLink.Error(), func(cur realm) {
		Reveal(cur, id, cup.Encode(bob.links[2]))
	})
	uassert.AbortsWithMessage(t, cur, cup.ErrBadHex.Error(), func(cur realm) {
		Reveal(cur, id, "not hex")
	})
	Reveal(cross(cur), id, alice.link())
	uassert.AbortsWithMessage(t, cur, errShown.Error(), func(cur realm) {
		Reveal(cur, id, alice.link())
	})
}

func TestTurnsAndBidRules(cur realm, t *testing.T) {
	reset()
	alice, bob := newPlayer("alice"), newPlayer("bob")
	ps := []*player{alice, bob}
	id := openTable(cur, t, 5, alice, bob)
	tb := mustTable(id)
	first, second := ps[tb.Turn], ps[1-tb.Turn]

	testing.SetRealm(user(second))
	send(0)
	uassert.AbortsWithMessage(t, cur, errNotTurn.Error(), func(cur realm) { Bid(cur, id, 1, 2) })
	testing.SetRealm(user(first))
	send(0)
	uassert.AbortsWithMessage(t, cur, errNoBid.Error(), func(cur realm) { Call(cur, id) })
	uassert.AbortsWithMessage(t, cur, ld.ErrOpenOnes.Error(), func(cur realm) { Bid(cur, id, 2, 1) })
	uassert.AbortsWithMessage(t, cur, ld.ErrTooMany.Error(), func(cur realm) { Bid(cur, id, 11, 2) })
	Bid(cross(cur), id, 3, 4)
	testing.SetRealm(user(second))
	send(0)
	uassert.AbortsWithMessage(t, cur, ld.ErrNotARaise.Error(), func(cur realm) { Bid(cur, id, 3, 3) })
	Bid(cross(cur), id, 2, 1) // onto 1s: half of 3, rounded up
	uassert.Equal(t, 2, len(tb.BidList()))
	uassert.Equal(t, indexOf(ps, first), tb.Turn)
}

func indexOf(ps []*player, p *player) int {
	for i, q := range ps {
		if q == p {
			return i
		}
	}
	return -1
}

func TestLeaveRefundsBeforeStart(cur realm, t *testing.T) {
	reset()
	alice, bob := newPlayer("alice"), newPlayer("bob")
	testing.IssueCoins(chain.PackageAddress(realmPath), chain.Coins{{"ugnot", 2 * buyIn}})
	testing.SetRealm(user(alice))
	send(buyIn)
	id := NewTable(cross(cur), 3, 5, 60, alice.tip())
	testing.SetRealm(user(bob))
	send(buyIn)
	Join(cross(cur), id, bob.tip())
	tb := mustTable(id)
	uassert.Equal(t, 2*buyIn, tb.Pot)

	was := balance(bob.addr)
	testing.SetRealm(user(bob))
	send(0)
	Leave(cross(cur), id)
	uassert.Equal(t, was+buyIn, balance(bob.addr))
	uassert.Equal(t, buyIn, tb.Pot)
	uassert.Equal(t, 1, len(tb.Seats))

	testing.SetRealm(user(alice))
	send(0)
	uassert.AbortsWithMessage(t, cur, errTooFew.Error(), func(cur realm) { Start(cur, id) })
	Leave(cross(cur), id)
	uassert.Equal(t, Over.String(), tb.Phase.String())
	uassert.False(t, live.Has(key(id)), "empty table still live")
}

func TestJoinNeedsExactBuyIn(cur realm, t *testing.T) {
	reset()
	alice, bob := newPlayer("alice"), newPlayer("bob")
	testing.SetRealm(user(alice))
	send(buyIn)
	id := NewTable(cross(cur), 2, 5, 60, alice.tip())

	testing.SetRealm(user(bob))
	send(buyIn - 1)
	uassert.AbortsWithMessage(t, cur, errWrongPay.Error(), func(cur realm) { Join(cur, id, bob.tip()) })
	testing.SetRealm(testing.NewUserRealm(bob.addr))
	testing.SetOriginSend(chain.Coins{{"ugnot", buyIn}, {"uatom", 1}})
	uassert.AbortsWithMessage(t, cur, errWrongPay.Error(), func(cur realm) { Join(cur, id, bob.tip()) })

	// A code realm in between could keep the coins: only direct calls sit.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/wrapper"))
	testing.SetOriginSend(chain.Coins{{"ugnot", buyIn}})
	uassert.AbortsWithMessage(t, cur, errUserOnly.Error(), func(cur realm) { Join(cur, id, bob.tip()) })

	testing.SetRealm(user(alice))
	send(buyIn)
	uassert.AbortsWithMessage(t, cur, errSeated.Error(), func(cur realm) { Join(cur, id, alice.tip()) })

	// Joining the last seat starts the game.
	testing.SetRealm(user(bob))
	send(buyIn)
	Join(cross(cur), id, bob.tip())
	uassert.Equal(t, Shaking.String(), mustTable(id).Phase.String())

	// Coins sent with a call that takes none are refused.
	testing.SetRealm(user(bob))
	send(5)
	uassert.AbortsWithMessage(t, cur, errCoinsHere.Error(), func(cur realm) { Reveal(cur, id, bob.link()) })
}

func TestNewTableLimits(cur realm, t *testing.T) {
	reset()
	alice := newPlayer("alice")
	testing.SetRealm(user(alice))
	send(0)
	uassert.AbortsWithMessage(t, cur, errBadSeats.Error(), func(cur realm) { NewTable(cur, 1, 5, 60, alice.tip()) })
	uassert.AbortsWithMessage(t, cur, errBadSeats.Error(), func(cur realm) { NewTable(cur, 7, 5, 60, alice.tip()) })
	uassert.AbortsWithMessage(t, cur, errBadDice.Error(), func(cur realm) { NewTable(cur, 2, 0, 60, alice.tip()) })
	uassert.AbortsWithMessage(t, cur, errBadDice.Error(), func(cur realm) { NewTable(cur, 2, 6, 60, alice.tip()) })
	uassert.AbortsWithMessage(t, cur, errBadTurn.Error(), func(cur realm) { NewTable(cur, 2, 5, 10, alice.tip()) })
	uassert.AbortsWithMessage(t, cur, cup.ErrBadHex.Error(), func(cur realm) { NewTable(cur, 2, 5, 60, "abc") })
	// A free table is fine.
	id := NewTable(cross(cur), 2, 5, 60, alice.tip())
	uassert.Equal(t, int64(0), mustTable(id).BuyIn)
}

func TestNudgeWhileBidding(cur realm, t *testing.T) {
	reset()
	alice, bob, cara := newPlayer("alice"), newPlayer("bob"), newPlayer("cara")
	ps := []*player{alice, bob, cara}
	id := openTable(cur, t, 2, ps...)
	tb := mustTable(id)
	late := tb.Turn
	salt := cup.Encode([]byte(tb.Salt))

	testing.SetRealm(user(alice))
	send(0)
	uassert.AbortsWithMessage(t, cur, errNotLate.Error(), func(cur realm) { Nudge(cur, id) })
	testing.SkipHeights(13) // 65 seconds, past the 60 second clock
	Nudge(cross(cur), id)

	uassert.Equal(t, ClockBid, tb.Seats[late].Out)
	uassert.Equal(t, Bidding.String(), tb.Phase.String())
	uassert.Equal(t, salt, cup.Encode([]byte(tb.Salt))) // nothing was revealed, hands unchanged
	uassert.Equal(t, 2, len(tb.InHand()))
	uassert.False(t, tb.Turn == late)
}

func TestNudgeLastTwoEndsGame(cur realm, t *testing.T) {
	reset()
	alice, bob := newPlayer("alice"), newPlayer("bob")
	ps := []*player{alice, bob}
	id := openTable(cur, t, 2, alice, bob)
	tb := mustTable(id)
	stays := ps[1-tb.Turn]
	was := balance(stays.addr)
	testing.SkipHeights(13)
	testing.SetRealm(user(stays))
	send(0)
	Nudge(cross(cur), id)
	uassert.Equal(t, Over.String(), tb.Phase.String())
	uassert.Equal(t, stays.addr, tb.Seats[tb.Winner].Player)
	uassert.Equal(t, was+2*buyIn, balance(stays.addr))
}

func TestNudgeDuringLiftVoidsRound(cur realm, t *testing.T) {
	reset()
	alice, bob, cara := newPlayer("alice"), newPlayer("bob"), newPlayer("cara")
	ps := []*player{alice, bob, cara}
	id := openTable(cur, t, 2, ps...)
	tb := mustTable(id)
	bidder := tb.Turn
	testing.SetRealm(user(ps[bidder]))
	send(0)
	Bid(cross(cur), id, 1, 2)
	caller := tb.Turn
	testing.SetRealm(user(ps[caller]))
	send(0)
	Call(cross(cur), id)
	// Everyone but one lifts their cup; the third never does.
	silent := tb.next(caller)
	for i, p := range ps {
		if i != silent {
			testing.SetRealm(user(p))
			send(0)
			Reveal(cross(cur), id, p.link())
		}
	}
	testing.SkipHeights(13)
	Nudge(cross(cur), id)

	uassert.Equal(t, NeverLifted, tb.Seats[silent].Out)
	last := tb.Rounds[len(tb.Rounds)-1]
	uassert.Equal(t, -1, last.Loser)
	for i, s := range tb.Seats {
		if i != silent {
			uassert.Equal(t, 2, s.Dice) // nobody else lost a die
		}
	}
	uassert.Equal(t, 2, tb.Round)
	uassert.Equal(t, Bidding.String(), tb.Phase.String())
}

func TestEveryoneWalksAwayDuringShake(cur realm, t *testing.T) {
	reset()
	alice, bob := newPlayer("alice"), newPlayer("bob")
	testing.IssueCoins(chain.PackageAddress(realmPath), chain.Coins{{"ugnot", 2*buyIn + 1}})
	testing.SetRealm(user(alice))
	send(buyIn)
	id := NewTable(cross(cur), 2, 5, 60, alice.tip())
	testing.SetRealm(user(bob))
	send(buyIn)
	Join(cross(cur), id, bob.tip())
	a0, b0 := balance(alice.addr), balance(bob.addr)
	testing.SkipHeights(13)
	testing.SetRealm(user(alice))
	send(0)
	Nudge(cross(cur), id)
	tb := mustTable(id)
	uassert.Equal(t, Over.String(), tb.Phase.String())
	uassert.Equal(t, -1, tb.Winner)
	uassert.Equal(t, a0+buyIn, balance(alice.addr))
	uassert.Equal(t, b0+buyIn, balance(bob.addr))
}

func TestRender(cur realm, t *testing.T) {
	reset()
	alice, bob := newPlayer("alice"), newPlayer("bob")
	id := openTable(cur, t, 2, alice, bob)
	home := Render("")
	uassert.True(t, len(home) > 0, "empty home page")
	page := Render("table/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(page, "Round 1"), "table page missing round")
	uassert.Equal(t, "No such table.", Render("table/99"))
	uassert.Equal(t, "No such table.", Render("table/abc"))
	uassert.True(t, strings.Contains(TableJSON(id), `"phase":"bidding"`), "json missing phase")
}

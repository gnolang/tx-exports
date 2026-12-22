package sealedlot

import (
	"errors"
	"strconv"
	"testing"

	"gno.land/p/g1fd6tza6czancjdkyjxktg95pe7fqca4z9wfgcm/proofmark"
)

// The model below restates the auction rules in the plainest form: lists,
// a sort by amount, and running totals. proofmark compares it with the House
// after every step of random sequences.

type mBid struct {
	bidder   address
	amount   int64 // what the bidder intends to bid
	salt     string
	deposit  int64
	revealed bool
}

type mLot struct {
	seller             address
	reserve            int64
	commitEnd, revealEnd int64
	bids               []*mBid
	settled            bool
	winner             address
	price              int64
	sold               bool
}

type model struct {
	height    int64
	lots      []*mLot
	credits   map[address]int64
	deposited int64
	paid      int64
}

type sut struct {
	house  *House
	height int64
}

const actorCount = 4

func lotOf(m *model, id int64) *mLot {
	if id < 1 || id > int64(len(m.lots)) {
		return nil
	}
	return m.lots[id-1]
}

func (l *mLot) find(a address) *mBid {
	for _, b := range l.bids {
		if b.bidder == a {
			return b
		}
	}
	return nil
}

func phase(l *mLot, h int64) Phase {
	if l.settled {
		return Settled
	}
	if h <= l.commitEnd {
		return Commit
	}
	if h <= l.revealEnd {
		return Reveal
	}
	return Ended
}

func same(got, want error) error {
	if got == want {
		return nil
	}
	s := func(e error) string {
		if e == nil {
			return "success"
		}
		return e.Error()
	}
	return errors.New("House returned " + s(got) + ", model expected " + s(want))
}

// settleModel picks the winner by scanning revealed bids at or above the
// reserve in bid order, keeping the first highest; the price is the highest
// amount among the others, raised to the reserve.
func settleModel(m *model, l *mLot) {
	l.settled = true
	var win *mBid
	for _, b := range l.bids {
		if b.revealed && b.amount >= l.reserve && (win == nil || b.amount > win.amount) {
			win = b
		}
	}
	if win != nil {
		l.sold, l.winner, l.price = true, win.bidder, l.reserve
		for _, b := range l.bids {
			if b != win && b.revealed && b.amount >= l.reserve && b.amount > l.price {
				l.price = b.amount
			}
		}
		m.credits[l.seller] += l.price
	}
	for _, b := range l.bids {
		refund := b.deposit
		if b == win {
			refund -= l.price
		}
		m.credits[b.bidder] += refund
	}
}

func auctionMachine() proofmark.Machine {
	actor := proofmark.Actors(actorCount)
	lotID := proofmark.IntRange(1, 3)
	small := proofmark.IntRange(1, 3)
	salt := proofmark.OneOf("s", "t")
	return proofmark.Machine{
		Init: func() (any, any) {
			return &model{height: 100, credits: map[address]int64{}}, &sut{house: NewHouse(), height: 100}
		},
		MaxSteps: 30,
		Commands: []proofmark.Command{
			{
				Name: "Open",
				Args: []proofmark.Gen{actor, proofmark.IntRange(0, 40), small, small},
				Pre:  func(mm any, a []any) bool { return len(mm.(*model).lots) < 3 },
				Run: func(s any, a []any) (any, error) {
					st := s.(*sut)
					return st.house.Open(a[0].(address), "lot", a[1].(int64), st.height, a[2].(int64), a[3].(int64))
				},
				Post: func(mm any, a []any, res any, err error) error {
					m := mm.(*model)
					if err == nil && res.(int) != len(m.lots)+1 {
						return errors.New("Open returned id " + strconv.Itoa(res.(int)))
					}
					return same(err, nil)
				},
				Next: func(mm any, a []any, res any, err error) any {
					m := mm.(*model)
					m.lots = append(m.lots, &mLot{seller: a[0].(address), reserve: a[1].(int64), commitEnd: m.height + a[2].(int64), revealEnd: m.height + a[2].(int64) + a[3].(int64)})
					return m
				},
			},
			{
				Name: "Bid",
				Args: []proofmark.Gen{lotID, actor, proofmark.IntRange(1, 60), proofmark.IntRange(0, 20), salt},
				Run: func(s any, a []any) (any, error) {
					st := s.(*sut)
					id := int(a[0].(int64))
					h := Commitment(id, a[1].(address), a[2].(int64), a[4].(string))
					return nil, st.house.Bid(id, a[1].(address), h, a[2].(int64)+a[3].(int64), st.height)
				},
				Post: func(mm any, a []any, res any, err error) error {
					m := mm.(*model)
					l := lotOf(m, a[0].(int64))
					switch {
					case l == nil:
						return same(err, ErrNoLot)
					case phase(l, m.height) != Commit:
						return same(err, ErrNotCommitPhase)
					case a[1].(address) == l.seller:
						return same(err, ErrSellerBid)
					case l.find(a[1].(address)) != nil:
						return same(err, ErrAlreadyBid)
					}
					return same(err, nil)
				},
				Next: func(mm any, a []any, res any, err error) any {
					m := mm.(*model)
					if err == nil {
						l := lotOf(m, a[0].(int64))
						d := a[2].(int64) + a[3].(int64)
						l.bids = append(l.bids, &mBid{bidder: a[1].(address), amount: a[2].(int64), salt: a[4].(string), deposit: d})
						m.deposited += d
					}
					return m
				},
			},
			{
				Name: "Reveal",
				Args: []proofmark.Gen{lotID, actor, proofmark.Bool()},
				Run: func(s any, a []any) (any, error) {
					st := s.(*sut)
					id := int(a[0].(int64))
					// The amount and salt are read back from the House's own record of the
					// commitment by trying both salts; wrong=true sends a mismatching salt.
					l, err := st.house.Lot(id)
					if err != nil {
						return nil, st.house.Reveal(id, a[1].(address), 1, "x", st.height)
					}
					b := l.bidOf(a[1].(address))
					if b == nil {
						return nil, st.house.Reveal(id, a[1].(address), 1, "x", st.height)
					}
					amount, s2 := recoverBid(id, b)
					if a[2].(bool) {
						s2 = "wrong"
					}
					return nil, st.house.Reveal(id, a[1].(address), amount, s2, st.height)
				},
				Post: func(mm any, a []any, res any, err error) error {
					m := mm.(*model)
					l := lotOf(m, a[0].(int64))
					switch {
					case l == nil:
						return same(err, ErrNoLot)
					case phase(l, m.height) != Reveal:
						return same(err, ErrNotRevealPhase)
					}
					b := l.find(a[1].(address))
					switch {
					case b == nil:
						return same(err, ErrNoBid)
					case b.revealed:
						return same(err, ErrRevealed)
					case a[2].(bool):
						return same(err, ErrHashMismatch)
					}
					return same(err, nil)
				},
				Next: func(mm any, a []any, res any, err error) any {
					m := mm.(*model)
					if err == nil {
						lotOf(m, a[0].(int64)).find(a[1].(address)).revealed = true
					}
					return m
				},
			},
			{
				Name: "Advance",
				Args: []proofmark.Gen{small},
				Run: func(s any, a []any) (any, error) {
					s.(*sut).height += a[0].(int64)
					return nil, nil
				},
				Next: func(mm any, a []any, res any, err error) any {
					mm.(*model).height += a[0].(int64)
					return mm
				},
			},
			{
				Name: "Settle",
				Args: []proofmark.Gen{lotID},
				Run: func(s any, a []any) (any, error) {
					st := s.(*sut)
					return nil, st.house.Settle(int(a[0].(int64)), st.height)
				},
				Post: func(mm any, a []any, res any, err error) error {
					m := mm.(*model)
					l := lotOf(m, a[0].(int64))
					switch {
					case l == nil:
						return same(err, ErrNoLot)
					case l.settled:
						return same(err, ErrSettled)
					case phase(l, m.height) != Ended:
						return same(err, ErrNotEnded)
					}
					return same(err, nil)
				},
				Next: func(mm any, a []any, res any, err error) any {
					m := mm.(*model)
					if err == nil {
						settleModel(m, lotOf(m, a[0].(int64)))
					}
					return m
				},
			},
			{
				Name: "Withdraw",
				Args: []proofmark.Gen{actor},
				Run: func(s any, a []any) (any, error) {
					return s.(*sut).house.Withdraw(a[0].(address)), nil
				},
				Post: func(mm any, a []any, res any, err error) error {
					if got, want := res.(int64), mm.(*model).credits[a[0].(address)]; got != want {
						return errors.New("Withdraw paid " + strconv.FormatInt(got, 10) + ", model says " + strconv.FormatInt(want, 10))
					}
					return nil
				},
				Next: func(mm any, a []any, res any, err error) any {
					m := mm.(*model)
					m.paid += m.credits[a[0].(address)]
					delete(m.credits, a[0].(address))
					return m
				},
			},
		},
		Invariant: func(mm any, s any) error {
			m, h := mm.(*model), s.(*sut).house
			if in, out := m.deposited, h.TotalHeld()+h.TotalCredits()+h.TotalPaid(); in != out {
				return errors.New("money not conserved: " + strconv.FormatInt(in, 10) + " deposited, " + strconv.FormatInt(out, 10) + " accounted for")
			}
			if h.TotalPaid() != m.paid {
				return errors.New("paid out differs from the model")
			}
			for i := 0; i < actorCount; i++ {
				a := proofmark.Actor(i)
				if h.Credit(a) != m.credits[a] {
					return errors.New("credit of actor" + strconv.Itoa(i) + " is " + strconv.FormatInt(h.Credit(a), 10) + ", model says " + strconv.FormatInt(m.credits[a], 10))
				}
			}
			for i, ml := range m.lots {
				l := h.Lots()[i]
				if l.Settled != ml.settled || l.Sold != ml.sold || l.Price != ml.price || (ml.sold && l.Winner != ml.winner) {
					return errors.New("lot " + strconv.Itoa(i+1) + " outcome differs from the model: price " + strconv.FormatInt(l.Price, 10) + ", model " + strconv.FormatInt(ml.price, 10))
				}
			}
			return nil
		},
	}
}

// recoverBid finds the amount and salt behind a commitment by search, so the
// system side of the test never reads the model.
func recoverBid(id int, b *Bid) (int64, string) {
	for amount := int64(1); amount <= 60; amount++ {
		for _, s := range []string{"s", "t"} {
			if Commitment(id, b.Bidder, amount, s) == b.Hash {
				return amount, s
			}
		}
	}
	return 1, "none"
}

func TestHouseMatchesModel(t *testing.T) {
	proofmark.ForAllSequences(t, proofmark.Config{Runs: 400, MaxShrinks: 2000}, auctionMachine())
}

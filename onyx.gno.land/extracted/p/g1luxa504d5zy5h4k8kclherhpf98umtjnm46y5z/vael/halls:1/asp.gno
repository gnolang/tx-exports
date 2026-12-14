package halls

import "gno.land/p/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael/rng"

// ---------- The Asp's Basket (House Thorne) ----------
//
// Hold to reach into a basket of gold past a coiled asp; let go to bank the
// handful. The asp sways, then tells (rears, hisses) and strikes: be out of
// the basket when it lands. From the second quarter some tells are feints.
// Bank thirty coins in sixty seconds, with three lives.
//
// The round runs on a fixed clock of 50 ms ticks, here and in the browser
// (web/src/games/judges.ts, AspSim), and the asp's moods are drawn from the
// round's seed. moves are the ticks at which the player pressed or let go, in
// order: two base-36 digits each (00 to zz). The kingdom replays them.

const (
	AspTick  = 50   // ms
	AspTicks = 1200 // sixty seconds
	AspToWin = 30
	AspLives = 3

	aspFull  = 352 // reach is counted in 352nds of the way into the heap
	aspIn    = 55  // a tick holding on: 50 ms of the 320 the arm takes
	aspOut   = 80  // a tick let go: 50 ms of the 220 it takes to come out
	aspFangs = 124 // past this (0.35 of the way in) the fangs reach you
)

const (
	aspSway = iota
	aspTell
	aspStrike
	aspRecoil
	aspSettle
)

// AspSim is one round of the Asp's Basket, a tick at a time.
type AspSim struct {
	r *rng.Rand

	T, Tick                    int // ms, ticks
	Banked, Hand, Lives        int
	Reach                      int
	Held, NeedRelease, Over    bool
	Stun, CoinT                int // ms
	Mood, MoodT, MoodLen       int
	Feint, Struck              bool
	Bites, Coins, Banks, Tells int
}

// NewAspSim starts a round from its seed.
func NewAspSim(seed uint32) *AspSim {
	return &AspSim{r: rng.New(seed), Lives: AspLives, NeedRelease: true, Mood: aspSway, MoodLen: 3000}
}

func (s *AspSim) bank() {
	if s.Hand <= 0 {
		return
	}
	add := s.Hand
	if s.Hand >= 6 {
		add += 2 // a greedy hand
	}
	s.Banked += add
	s.Hand = 0
	s.Banks++
}

func (s *AspSim) pickMood() {
	s.Mood, s.MoodT = aspSway, 0
	base := 1900 - 900*s.T/60000
	spread := 1800 - 600*s.T/60000
	s.MoodLen = base + int(s.r.Int(uint32(spread)))
}

// Step plays one tick with the key down or up.
func (s *AspSim) Step(down bool) {
	if s.Over {
		return
	}
	s.Tick++
	s.T += AspTick
	s.Stun -= AspTick
	if s.Stun < 0 {
		s.Stun = 0
	}
	if !down {
		s.NeedRelease = false
	}
	want := s.Stun <= 0 && !s.NeedRelease && down
	if !want && s.Held {
		s.bank()
	}
	s.Held = want
	if s.Held {
		s.Reach += aspIn
		if s.Reach > aspFull {
			s.Reach = aspFull
		}
	} else {
		s.Reach -= aspOut
		if s.Reach < 0 {
			s.Reach = 0
		}
	}
	// Coins come out while the hand is in the heap: one, then quicker.
	if s.Reach >= aspFull {
		s.CoinT += AspTick
		every := 550 - s.Hand*25
		if every < 300 {
			every = 300
		}
		if s.CoinT > every {
			s.CoinT -= every
			s.Hand++
			s.Coins++
		}
	} else {
		s.CoinT = 0
	}
	// The asp's mind.
	s.MoodT += AspTick
	switch {
	case s.Mood == aspSway && s.MoodT > s.MoodLen:
		s.Mood, s.MoodT = aspTell, 0
		tl := 750 - 470*s.T/60000
		s.MoodLen = tl*9/10 + int(s.r.Int(uint32(tl/5+1)))
		// Feints come in after the first quarter, more often toward the end.
		s.Feint = s.T > 15000 && s.r.Chance(uint32(18+22*s.T/60000))
		s.Tells++
	case s.Mood == aspTell && s.MoodT > s.MoodLen:
		if s.Feint && s.r.Chance(60) {
			s.Mood = aspSettle
		} else {
			s.Mood, s.Struck = aspStrike, false
		}
		s.MoodT = 0
	case s.Mood == aspStrike && !s.Struck && s.MoodT > 80:
		s.Struck = true
		if s.Reach >= aspFangs && !s.Feint {
			s.Lives--
			s.Bites++
			s.Hand, s.Stun, s.NeedRelease, s.Held = 0, 1100, true, false
			if s.Lives <= 0 {
				s.Over = true
			}
		}
	case s.Mood == aspStrike && s.MoodT > 420:
		s.Mood, s.MoodT = aspRecoil, 0
	case (s.Mood == aspRecoil && s.MoodT > 700) || (s.Mood == aspSettle && s.MoodT > 400):
		s.pickMood()
	}
	if s.Tick >= AspTicks && !s.Over {
		s.bank()
		s.Over = true
	}
}

// judgeAsp replays a round and returns the coins banked.
func judgeAsp(seed uint32, moves []byte) int {
	toggles := pairs(moves)
	s := NewAspSim(seed)
	down, next := false, 0
	for !s.Over {
		k := s.Tick + 1
		for next < len(toggles) && toggles[next] <= k {
			down = !down
			next++
		}
		s.Step(down)
	}
	return s.Banked
}

// aspVerdict grades coins banked: a win from 30, a little better for each
// coin past it, the best grade at 66.
func aspVerdict(banked int) Verdict {
	v := Verdict{Score: banked}
	if banked >= AspToWin {
		v.Won = true
		v.Grade = 10 + (banked-AspToWin)*5/2
		if v.Grade > 100 {
			v.Grade = 100
		}
	}
	return v
}

// pairs reads moves as two base-36 digits each, in ascending order.
func pairs(moves []byte) []int {
	if len(moves)%2 != 0 {
		panic("halls: moves come in pairs here")
	}
	out := make([]int, len(moves)/2)
	for i := range out {
		out[i] = int(moves[2*i])*36 + int(moves[2*i+1])
		if i > 0 && out[i] <= out[i-1] {
			panic("halls: moves out of order")
		}
	}
	return out
}

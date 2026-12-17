package backgammon

// The bot is a one-ply heuristic player: it scores the position after each
// legal play and keeps the best. It knows the race, made points, primes,
// anchors, blots and how many rolls hit them. It is a fair sparring partner,
// not a strong player.

// pointValue[p] rewards owning point p (own numbering) with two or more checkers.
var pointValue = [25]int{0, 12, 18, 30, 48, 66, 60, 54, 30, 18, 12, 9, 9, 6, 6, 6, 6, 6, 6, 12, 36, 36, 16, 8, 6}

// primeBonus[n] rewards n consecutive made points.
var primeBonus = [7]int{0, 0, 6, 18, 45, 90, 150}

// hitRolls[d] is how many of the 36 rolls hit a blot d pips away from one
// shooter on an open board.
var hitRolls = [25]int{0, 11, 12, 14, 15, 15, 17, 6, 6, 5, 3, 2, 3, 0, 0, 1, 1, 0, 1, 0, 1, 0, 0, 0, 1}

// Contact reports whether a checker of c still has to pass an opponent checker.
func Contact(pos Position, c Color) bool {
	mine := 0
	if pos.OnBar(c) > 0 {
		mine = 25
	} else {
		for p := 24; p >= 1; p-- {
			if pos.Own(c, p) > 0 {
				mine = p
				break
			}
		}
	}
	o := c.Opponent()
	theirs := 0
	if pos.OnBar(o) > 0 {
		theirs = 25
	} else {
		for p := 24; p >= 1; p-- {
			if pos.Own(o, p) > 0 {
				theirs = p
				break
			}
		}
	}
	return mine+theirs > 25
}

// Evaluate scores a position from c's side, after c has played: higher is better.
func Evaluate(pos Position, c Color) int {
	s := side(c)
	if int(pos.Off[s]) == Checkers {
		return 1000000
	}
	// one pass over the board, in c's numbering
	var mine, theirs [25]int
	myPips := int(pos.Bar[s]) * 25
	opPips := int(pos.Bar[1-s]) * 25
	myMax, opMin := 0, 25 // c's furthest-back checker, the opponent's furthest back (in c's numbering)
	if pos.Bar[s] > 0 {
		myMax = 25
	}
	if pos.Bar[1-s] > 0 {
		opMin = 0
	}
	for p := 1; p <= 24; p++ {
		i := p - 1
		if c == Black {
			i = 24 - p
		}
		v := int(pos.Points[i]) * int(c)
		if v > 0 {
			mine[p] = v
			myPips += v * p
			if p > myMax {
				myMax = p
			}
		} else if v < 0 {
			theirs[p] = -v
			opPips -= v * (25 - p)
			if p < opMin {
				opMin = p
			}
		}
	}
	score := (opPips - myPips) * 4
	if myMax <= opMin {
		// no contact: a pure race
		return score + int(pos.Off[s])*8
	}
	score += int(pos.Bar[1-s]) * 40
	run, bestRun := 0, 0
	for p := 1; p <= 24; p++ {
		n := mine[p]
		if p >= 19 {
			score -= n * 8 // back checkers still have to escape
		}
		if n >= 2 {
			score += pointValue[p]
			if n > 3 {
				score -= (n - 3) * 5
			}
			if p <= 12 {
				run++
				if run > bestRun {
					bestRun = run
				}
			}
			continue
		}
		run = 0
		if n == 1 {
			// a blot: count the rolls that hit it and what a hit costs
			rolls := 0
			if pos.Bar[1-s] > 0 && p <= 6 {
				rolls += hitRolls[p] // an entering checker lands on c's points 1..6
			}
			for q := opMin; q < p; q++ {
				if q > 0 && theirs[q] > 0 {
					rolls += hitRolls[p-q]
				}
			}
			if rolls > 36 {
				rolls = 36
			}
			score -= rolls * ((25-p)*4 + 30) / 36
		}
	}
	if bestRun > 6 {
		bestRun = 6
	}
	return score + primeBonus[bestRun]
}

type scored struct {
	play  Play
	score int
}

// TopPlays returns up to k legal plays for c, best first by Evaluate.
func TopPlays(pos Position, c Color, d1, d2, k int) []Play {
	plays := LegalPlays(pos, c, d1, d2)
	if k <= 0 || len(plays[0].Moves) == 0 {
		return plays[:1]
	}
	var top []scored
	for _, p := range plays {
		s := Evaluate(p.Result, c)
		if len(top) == k && s <= top[k-1].score {
			continue
		}
		i := len(top)
		if i < k {
			top = append(top, scored{})
		} else {
			i = k - 1
		}
		for i > 0 && top[i-1].score < s {
			top[i] = top[i-1]
			i--
		}
		top[i] = scored{play: p, score: s}
	}
	out := make([]Play, len(top))
	for i, t := range top {
		out[i] = t.play
	}
	return out
}

// BestPlay returns the bot's choice for c with dice d1 and d2.
func BestPlay(pos Position, c Color, d1, d2 int) Play {
	return TopPlays(pos, c, d1, d2, 1)[0]
}

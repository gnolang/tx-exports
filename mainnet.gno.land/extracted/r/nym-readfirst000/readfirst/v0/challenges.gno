package readfirst

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nym-readfirst000/review/v0"
)

// Challenge disputes a clearance. While it is open the path leaves the
// trusted list.
type Challenge struct {
	ID         uint64
	Path       string
	Challenger address
	Claim      string
	Bond       int64
	CreatedAt  time.Time
	Liable     bool      // opened while the clearers were still liable
	Clearers   []address // the reviewers whose clearance is disputed
	Round      *round
	Closed     bool
	Outcome    review.Verdict
	ClosedAt   time.Time
	Slashed    int64
}

func getChallenge(id uint64) *Challenge {
	v := challenges.Get(pad(id))
	ok := v != nil
	if !ok {
		panic("unknown challenge " + strconv.FormatUint(id, 10))
	}
	return v.(*Challenge)
}

// OpenChallenge disputes a cleared package. Lock at least ChallengeBond
// ugnot and describe the flaw: a failing checklist item, an exploit, or an
// unreviewed package deployed under the cleared path (gnoweb trusts a
// path and everything below it).
func OpenChallenge(cur realm, pkgpath, claim string) uint64 {
	amount := sent(cur)
	p := Network()
	if amount < p.ChallengeBond {
		panic("the bond is at least " + gnotStr(p.ChallengeBond))
	}
	if len(claim) < 20 {
		panic("describe the flaw in at least 20 bytes")
	}
	validateText(claim, 1000, "claim")
	rec := getRecord(pkgpath)
	if rec == nil || rec.Status != StatusCleared {
		panic("only a cleared package can be challenged")
	}
	caller := cur.Previous().Address()
	lastChallengeID++
	c := &Challenge{
		ID: lastChallengeID, Path: pkgpath, Challenger: caller, Claim: claim, Bond: amount,
		CreatedAt: time.Now(), Liable: !time.Now().After(rec.LiableUntil), Clearers: rec.Clearers,
	}
	challenges.Set(pad(c.ID), c)
	rec.Status = StatusChallenged
	rec.ChallengeID = c.ID
	for _, a := range c.Clearers {
		getReviewer(a).Disputed++
	}
	entropy = mix(entropy, "challenge", pkgpath, caller.String())
	log("challenge #" + strconv.FormatUint(c.ID, 10) + " opened against " + pkgpath)
	totalDeposited += amount
	chain.Emit("ChallengeOpened", "id", strconv.FormatUint(c.ID, 10), "path", pkgpath, "bond", strconv.FormatInt(amount, 10))
	return c.ID
}

// DrawJury seats the jurors of a challenge: reviewers who neither cleared
// the package, nor opened the challenge, nor own its namespace.
func DrawJury(cur realm, id uint64) {
	noCoins(cur)
	c := getChallenge(id)
	p := Network()
	if c.Closed || c.Round != nil {
		panic("this challenge is already drawn or closed")
	}
	if time.Now().Before(c.CreatedAt.Add(p.DrawDelay)) {
		panic("too early to draw")
	}
	exclude := append([]address{c.Challenger}, c.Clearers...)
	if o := namespaceOwner(c.Path); o != "" {
		exclude = append(exclude, o)
	}
	seats := review.Draw(eligible(exclude), p.Seats, seed("jury", id))
	if seats == nil {
		panic("not enough eligible jurors yet")
	}
	c.Round = newRound(seats)
	log("challenge #" + strconv.FormatUint(id, 10) + ": jury drawn")
	chain.Emit("JuryDrawn", "id", strconv.FormatUint(id, 10))
}

// CommitJury records a juror's sealed vote: the hash returned by
// review.JuryCommit(id, you, verdict, salt).
func CommitJury(cur realm, id uint64, hash string) {
	noCoins(cur)
	c := getChallenge(id)
	if c.Round == nil || c.Closed {
		panic("this challenge has no open jury")
	}
	c.Round.commit(cur.Previous().Address(), hash)
	chain.Emit("JuryCommitted", "id", strconv.FormatUint(id, 10), "juror", cur.Previous().Address().String())
}

// RevealJury opens a juror's vote: uphold (the flaw is real) or dismiss.
func RevealJury(cur realm, id uint64, verdict, note, salt string) {
	noCoins(cur)
	c := getChallenge(id)
	if c.Round == nil || c.Closed {
		panic("this challenge has no open jury")
	}
	v, err := review.ParseVerdict(verdict)
	if err != nil || !v.IsJuryVerdict() {
		panic("verdict must be uphold or dismiss")
	}
	if err := review.ValidateSalt(salt); err != nil {
		panic(err.Error())
	}
	validateText(note, 1000, "note")
	caller := cur.Previous().Address()
	s := c.Round.seatOf(caller)
	if s == nil {
		panic("you do not hold a seat in this round")
	}
	c.Round.reveal(caller, review.JuryCommit(id, caller, v, salt), s, v, "", "", note, salt)
	chain.Emit("JuryRevealed", "id", strconv.FormatUint(id, 10), "juror", caller.String(), "verdict", v.String())
}

// FinalizeChallenge closes a challenge once its jury round is done.
//
//	uphold:  the path is revoked. The challenger gets the bond back less
//	         the jury fee. If the clearance was still within its liability
//	         period, each clearer loses SlashBps of its stake: 70% to the
//	         challenger, 30% to the jurors who upheld.
//	dismiss: the path is cleared again; the bond, less the jury fee, goes
//	         to the clearers.
//	no decision: the path is cleared again and the bond, less the jury
//	         fee, returns to the challenger.
func FinalizeChallenge(cur realm, id uint64) {
	noCoins(cur)
	c := getChallenge(id)
	if c.Round == nil || c.Closed {
		panic("this challenge has no open jury")
	}
	if !c.Round.done() {
		panic("the round is still in its " + c.Round.phase() + " phase")
	}
	p := Network()
	decision, ok, majority, missed := c.Round.close(p.Quorum)
	rec := getRecord(c.Path)
	c.Closed = true
	c.ClosedAt = time.Now()
	for _, a := range c.Clearers {
		getReviewer(a).Disputed--
	}
	juryFee := bpsOf(c.Bond, p.JuryFeeBps)
	rest := c.Bond - juryFee
	idStr := strconv.FormatUint(id, 10)

	switch {
	case ok && decision.Verdict == review.Uphold:
		c.Outcome = review.Uphold
		rec.Status = StatusRevoked
		var slashed int64
		if c.Liable {
			for _, a := range c.Clearers {
				rv := getReviewer(a)
				rv.Slashes++
				slashed += slash(rv, p.SlashBps)
			}
		}
		c.Slashed = slashed
		toChallenger := slashed * 7 / 10
		credit(c.Challenger, rest+toChallenger)
		totalPaid += toChallenger
		split(juryFee+slashed-toChallenger+missed, majority)
	case ok && decision.Verdict == review.Dismiss:
		c.Outcome = review.Dismiss
		rec.Status = StatusCleared
		split(rest, c.Clearers)
		split(juryFee+missed, majority)
	default:
		rec.Status = StatusCleared
		credit(c.Challenger, rest)
		var revealed []address
		for _, s := range c.Round.Seats {
			if s.Revealed {
				revealed = append(revealed, s.Addr)
			}
		}
		split(juryFee+missed, revealed)
	}
	log("challenge #" + idStr + " closed: " + c.Path + " is " + rec.Status.String())
	chain.Emit("ChallengeFinalized", "id", idStr, "path", c.Path, "outcome", c.Outcome.String(), "slashed", strconv.FormatInt(c.Slashed, 10))
}

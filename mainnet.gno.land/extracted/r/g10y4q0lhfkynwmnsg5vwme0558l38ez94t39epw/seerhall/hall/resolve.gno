package hall

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g10y4q0lhfkynwmnsg5vwme0558l38ez94t39epw/seerhall/score"
	"gno.land/r/sys/users"
)

// Report states the outcome of a question once its event has happened,
// with a deposit of the question's Bond in ugnot. If nobody challenges it
// within the challenge window, it becomes final and the deposit is
// returned. outcome is yes, no or invalid (the question could not be
// resolved as written).
func Report(cur realm, id int, outcome string) {
	q := getQuestion(id)
	o := parseOutcome(outcome)
	caller := cur.Previous().Address()
	switch {
	case q.Final != None:
		panic("question #" + strconv.Itoa(id) + " is already settled")
	case q.Reporter != "":
		panic("question #" + strconv.Itoa(id) + " was already reported; challenge it instead")
	case now() < q.ResolveAt:
		panic("too early: question #" + strconv.Itoa(id) + " can be reported after its resolve time")
	}
	takeBond(cur, q.Bond)
	q.Reporter, q.Reported, q.ReportedAt = caller, o, now()
	chain.Emit("Reported", "id", strconv.Itoa(id), "reporter", caller.String(), "outcome", o.String())
}

// Challenge disputes a report within the challenge window, with an equal
// deposit and a different outcome. The jury then decides.
func Challenge(cur realm, id int, outcome string) {
	q := getQuestion(id)
	o := parseOutcome(outcome)
	caller := cur.Previous().Address()
	switch {
	case q.Final != None:
		panic("question #" + strconv.Itoa(id) + " is already settled")
	case q.Reporter == "":
		panic("question #" + strconv.Itoa(id) + " has not been reported")
	case q.Challenger != "":
		panic("question #" + strconv.Itoa(id) + " is already disputed")
	case now() >= q.ReportedAt+q.ChallengeSecs:
		panic("the challenge window for #" + strconv.Itoa(id) + " has closed")
	case caller == q.Reporter:
		panic("you cannot challenge your own report")
	case o == q.Reported:
		panic("a challenge must propose a different outcome")
	}
	takeBond(cur, q.Bond)
	q.Challenger, q.Challenged, q.ChallengedAt = caller, o, now()
	chain.Emit("Challenged", "id", strconv.Itoa(id), "challenger", caller.String(), "outcome", o.String())
}

// Vote is a juror's verdict on a disputed question. Votes are final.
func Vote(cur realm, id int, outcome string) {
	noCoins(cur)
	q := getQuestion(id)
	o := parseOutcome(outcome)
	caller := cur.Previous().Address()
	switch {
	case q.Final != None:
		panic("question #" + strconv.Itoa(id) + " is already settled")
	case q.Challenger == "":
		panic("question #" + strconv.Itoa(id) + " is not disputed")
	case now() >= q.ChallengedAt+q.VoteSecs:
		panic("voting on #" + strconv.Itoa(id) + " has closed")
	case q.votes.Has(caller.String()):
		panic("you already voted on #" + strconv.Itoa(id))
	case q.votes.Size() >= MaxJurors:
		panic("the jury for #" + strconv.Itoa(id) + " is full")
	}
	if ok, why := CanJudge(caller, id); !ok {
		panic("not eligible to judge #" + strconv.Itoa(id) + ": " + why)
	}
	q.votes.Set(caller.String(), o)
	chain.Emit("Voted", "id", strconv.Itoa(id), "juror", caller.String(), "outcome", o.String())
}

// CanJudge reports whether addr may vote on question id, and why not.
func CanJudge(addr address, id int) (bool, string) {
	q := getQuestion(id)
	switch {
	case addr == q.Host:
		return false, "the host cannot judge their own question"
	case addr == q.Reporter || addr == q.Challenger:
		return false, "parties to the dispute cannot judge it"
	case q.forecasts.Has(addr.String()):
		return false, "forecasters cannot judge a question they forecast"
	}
	p := getPlayer(addr)
	if p != nil && p.Honor < 0 {
		return false, "negative honor"
	}
	if isElder(addr) {
		return true, ""
	}
	if p == nil || score.Level(p.Rating) < params.JuryMinLevel {
		return false, "jurors need level " + strconv.Itoa(params.JuryMinLevel)
	}
	if params.RequireName && users.ResolveAddress(addr).IsDeleted() {
		return false, "jurors need a registered username"
	}
	return true, ""
}

// Finalize settles a question once it is ready:
//   - reported and not challenged in time: the report stands;
//   - disputed and the vote is over: the jury's majority decides
//     (no votes or a tie annuls the question and refunds both deposits);
//   - never reported, StaleSecs after its resolve time: annulled.
//
// YES and NO are scored; INVALID is not. Anyone can call it.
func Finalize(cur realm, id int) {
	noCoins(cur)
	q := getQuestion(id)
	t := now()
	switch {
	case q.Final != None:
		panic("question #" + strconv.Itoa(id) + " is already settled")
	case q.Challenger != "":
		if t < q.ChallengedAt+q.VoteSecs {
			panic("the jury is still voting on #" + strconv.Itoa(id))
		}
		judge(cur, q)
	case q.Reporter != "":
		if t < q.ReportedAt+q.ChallengeSecs {
			panic("the report on #" + strconv.Itoa(id) + " can still be challenged")
		}
		pay(cur, q.Reporter, q.Bond)
		honor(q.Reporter, 1)
		settle(q, q.Reported, "reported, unchallenged")
	default:
		if t < q.ResolveAt+q.StaleSecs {
			panic("question #" + strconv.Itoa(id) + " is waiting for a report")
		}
		settle(q, Invalid, "nobody reported it in time")
	}
}

// judge tallies a disputed question and pays out deposits:
//
//   - no votes or a tie: both deposits refunded, the question annulled;
//   - the jury sides with one party: it gets its deposit back plus half
//     the other's; the other half is shared by the majority jurors, and
//     rounding dust goes to the winning party;
//   - the jury picks the third outcome: both deposits are shared by the
//     majority jurors (dust to the first).
//
// Majority jurors and the winning party gain 1 honor; minority jurors and
// the losing party (or both parties) lose 1.
func judge(cur realm, q *Question) {
	var tally [4]int
	q.votes.Iterate("", "", func(_ string, v any) bool {
		tally[v.(Outcome)]++
		return false
	})
	verdict, best, tie := None, 0, false
	for o := Yes; o <= Invalid; o++ {
		switch {
		case tally[o] > best:
			verdict, best, tie = o, tally[o], false
		case tally[o] == best && best > 0:
			tie = true
		}
	}
	if best == 0 || tie {
		pay(cur, q.Reporter, q.Bond)
		pay(cur, q.Challenger, q.Bond)
		note := "the jury did not vote"
		if tie {
			note = "the jury was split"
		}
		settle(q, Invalid, note+"; deposits refunded")
		return
	}

	var majority, minority []address
	q.votes.Iterate("", "", func(k string, v any) bool {
		if v.(Outcome) == verdict {
			majority = append(majority, address(k))
		} else {
			minority = append(minority, address(k))
		}
		return false
	})
	for _, j := range majority {
		honor(j, 1)
	}
	for _, j := range minority {
		honor(j, -1)
	}

	// The loser's deposit: half to the winner, half to the majority
	// jurors. If neither party was right, both deposits go to the jurors.
	var winner, loser address
	switch verdict {
	case q.Reported:
		winner, loser = q.Reporter, q.Challenger
	case q.Challenged:
		winner, loser = q.Challenger, q.Reporter
	}
	jurorPot := 2 * q.Bond
	if winner != "" {
		toWinner := q.Bond + q.Bond/2
		jurorPot = 2*q.Bond - toWinner
		honor(winner, 1)
		honor(loser, -1)
		share := jurorPot / int64(len(majority))
		pay(cur, winner, toWinner+jurorPot-share*int64(len(majority)))
		for _, j := range majority {
			pay(cur, j, share)
		}
	} else {
		honor(q.Reporter, -1)
		honor(q.Challenger, -1)
		share := jurorPot / int64(len(majority))
		for i, j := range majority {
			amt := share
			if i == 0 {
				amt += jurorPot - share*int64(len(majority))
			}
			pay(cur, j, amt)
		}
	}
	settle(q, verdict, "decided by the jury ("+strconv.Itoa(best)+" of "+strconv.Itoa(q.votes.Size())+" votes)")
}

// settle records the outcome and scores the first batch of forecasts on
// YES or NO; Score grades the rest.
func settle(q *Question, o Outcome, note string) {
	q.Final, q.FinalAt, q.Note = o, now(), note
	chain.Emit("Settled", "id", strconv.Itoa(q.ID), "outcome", o.String())
	scoreBatch(q)
}

// Score grades the next batch of forecasts on a settled question. Anyone
// can call it until every forecast is scored (the question page shows when
// it is needed).
func Score(cur realm, id int) {
	noCoins(cur)
	q := getQuestion(id)
	if !q.needsScoring() {
		panic("question #" + strconv.Itoa(id) + " has nothing left to score")
	}
	scoreBatch(q)
}

// scoreBatch grades up to ScoreBatch forecasts on a settled YES/NO
// question, in address order, resuming after q.scoreAfter. Each forecaster
// is graded exactly once: their points are added to their rating (moving
// them on the leaderboard) and the result is added to their history.
// Emits Scored when the last forecast is graded.
func scoreBatch(q *Question) {
	if !q.needsScoring() {
		return
	}
	start := ""
	if q.scoreAfter != "" {
		start = q.scoreAfter + "\x00" // keys sort after the last one scored
	}
	n := 0
	q.forecasts.Iterate(start, "", func(k string, v any) bool {
		p := mustPlayer(address(k))
		prob := v.(int)
		pts := score.Points(prob, q.Final == Yes)
		addRating(p, pts)
		p.Scored++
		p.History = append(p.History, Result{QID: q.ID, Prob: prob, Outcome: q.Final, Points: pts})
		if len(p.History) > HistoryLen {
			p.History = p.History[len(p.History)-HistoryLen:]
		}
		q.scoreAfter = k
		q.scored++
		n++
		return n >= ScoreBatch
	})
	if !q.needsScoring() {
		chain.Emit("Scored", "id", strconv.Itoa(q.ID), "forecasts", strconv.Itoa(q.scored))
	}
}

// honor adds d (+1 or -1) to a's honor: right or wrong in a report, a
// challenge or a jury vote. Negative honor bars a player from juries.
func honor(a address, d int64) { mustPlayer(a).Honor += d }

// takeBond requires the exact deposit, attached directly by the caller's
// wallet: OriginSend only proves this realm received the coins when the
// previous realm is the user's own call (see r/sys/namereg).
func takeBond(cur realm, bond int64) {
	if !cur.Previous().IsUserCall() {
		panic("deposits must be sent directly from a wallet")
	}
	sent := unsafe.OriginSend()
	if bond == 0 {
		if !sent.IsZero() {
			panic("no deposit is required")
		}
		return
	}
	if len(sent) != 1 || sent.AmountOf("ugnot") != bond {
		panic("send exactly " + strconv.FormatInt(bond, 10) + "ugnot as the deposit")
	}
}

// pay sends amt ugnot from the realm to to. Zero or negative amounts are
// skipped.
func pay(cur realm, to address, amt int64) {
	if amt <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amt)})
}

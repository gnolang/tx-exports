package questboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

func PostQuest(cur realm, title, details string, days int) int {
	amount := receivedUgnot(cur)
	if amount < minReward {
		panic(ErrRewardTooSmall)
	}
	title = cleanText(title, maxTitleLen, ErrEmptyTitle, ErrTitleTooLong)
	details = cleanText(details, maxDetailsLen, nil, ErrDetailsTooLong)
	if days < minDays || days > maxDays {
		panic(ErrInvalidDays)
	}

	patron := cur.Previous().Address()
	now := time.Now()
	id := questIDs.Next()
	q := &Quest{
		ID:       id,
		Title:    title,
		Details:  details,
		Patron:   patron,
		Created:  now,
		Deadline: now.Add(time.Duration(days) * 24 * time.Hour),
		Status:   StatusOpen,
	}
	q.addBacking(patron, amount)
	quests.Set(questKey(id), q)
	escrowed += amount

	p := profileOf(patron)
	p.QuestsPosted++
	p.Backed += amount

	chain.Emit("QuestPosted", "id", strconv.Itoa(int(id)), "patron", patron.String(), "reward", strconv.FormatInt(amount, 10))
	return int(id)
}

func Fund(cur realm, id int) {
	amount := receivedUgnot(cur)
	if amount < minFunding {
		panic(ErrFundingTooSmall)
	}
	q := mustGetQuest(id)
	if q.PhaseAt(time.Now()) != PhaseOpen {
		panic(ErrQuestClosed)
	}
	backer := cur.Previous().Address()
	q.addBacking(backer, amount)
	escrowed += amount
	profileOf(backer).Backed += amount

	chain.Emit("QuestFunded", "id", strconv.Itoa(int(q.ID)), "backer", backer.String(), "amount", strconv.FormatInt(amount, 10))
}

func Submit(cur realm, id int, proof, note string) {
	q := mustGetQuest(id)
	if q.Status != StatusOpen {
		panic(ErrQuestClosed)
	}
	if !time.Now().Before(q.Deadline) {
		panic(ErrDeadlinePassed)
	}
	adventurer := cur.Previous().Address()
	if adventurer == q.Patron {
		panic(ErrPatronCannotEnter)
	}
	proof = cleanText(proof, maxProofLen, ErrEmptyProof, ErrProofTooLong)
	if !isWebLink(proof) {
		panic(ErrInvalidProof)
	}
	note = cleanText(note, maxNoteLen, nil, ErrNoteTooLong)

	entry := Submission{Adventurer: adventurer, Proof: proof, Note: note, At: time.Now()}
	if i := q.submissionIndex(adventurer); i >= 0 {
		q.Submissions[i] = entry
	} else {
		if len(q.Submissions) >= maxSubmissions {
			panic(ErrTooManyEntries)
		}
		q.Submissions = append(q.Submissions, entry)
		profileOf(adventurer).Entries++
	}

	chain.Emit("QuestEntry", "id", strconv.Itoa(int(q.ID)), "adventurer", adventurer.String())
}

func Award(cur realm, id int, adventurer address) {
	q := mustGetQuest(id)
	if cur.Previous().Address() != q.Patron {
		panic(ErrPatronOnly)
	}
	if q.Status != StatusOpen {
		panic(ErrQuestClosed)
	}
	if time.Now().After(q.Deadline.Add(awardGrace)) {
		panic(ErrAwardWindowOver)
	}
	if q.submissionIndex(adventurer) < 0 {
		panic(ErrNoSuchEntry)
	}

	pot := q.Pot
	q.Status = StatusAwarded
	q.Winner = adventurer
	q.ClosedAt = time.Now()
	escrowed -= pot
	paidOut += pot

	winner := profileOf(adventurer)
	winner.XP += winXP(pot)
	winner.QuestsWon++
	winner.Earned += pot
	for _, b := range q.Backings {
		profileOf(b.Backer).Renown += renownFor(b.Amount)
	}

	send(cur, adventurer, pot)
	chain.Emit("QuestAwarded", "id", strconv.Itoa(int(q.ID)), "winner", adventurer.String(), "amount", strconv.FormatInt(pot, 10))
}

func Cancel(cur realm, id int) {
	q := mustGetQuest(id)
	if cur.Previous().Address() != q.Patron {
		panic(ErrPatronOnly)
	}
	if q.Status != StatusOpen {
		panic(ErrQuestClosed)
	}
	if len(q.Submissions) > 0 {
		panic(ErrHasEntries)
	}
	q.Status = StatusCancelled
	refundBackers(cur, q)
	chain.Emit("QuestCancelled", "id", strconv.Itoa(int(q.ID)))
}

func Refund(cur realm, id int) {
	q := mustGetQuest(id)
	if q.PhaseAt(time.Now()) != PhaseRefundable {
		panic(ErrNotRefundable)
	}
	q.Status = StatusRefunded
	refundBackers(cur, q)
	chain.Emit("QuestRefunded", "id", strconv.Itoa(int(q.ID)))
}

func QuestCount() int {
	return quests.Size()
}

func QuestSummary(id int) (title string, patron address, pot int64, phase string, deadline int64, entries int) {
	q := mustGetQuest(id)
	return q.Title, q.Patron, q.Pot, string(q.PhaseAt(time.Now())), q.Deadline.Unix(), len(q.Submissions)
}

func ProfileSummary(who address) (xp int64, rankTitle string, questsWon int, earned int64, renown int64) {
	p, ok := peekProfile(who)
	if !ok {
		return 0, rankFor(0).Title, 0, 0, 0
	}
	return p.XP, rankFor(p.XP).Title, p.QuestsWon, p.Earned, p.Renown
}

func Totals() (escrowedUgnot, paidOutUgnot, refundedUgnot int64) {
	return escrowed, paidOut, refunded
}

func receivedUgnot(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallOnly)
	}
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		panic(ErrNothingToFund)
	}
	for _, c := range sent {
		if c.Denom != denom {
			panic(ErrOnlyUgnot)
		}
	}
	return sent.AmountOf(denom)
}

func refundBackers(cur realm, q *Quest) {
	q.ClosedAt = time.Now()
	escrowed -= q.Pot
	refunded += q.Pot
	for _, b := range q.Backings {
		profileOf(b.Backer).Backed -= b.Amount
		send(cur, b.Backer, b.Amount)
	}
}

func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func isWebLink(s string) bool {
	lower := strings.ToLower(s)
	if !strings.HasPrefix(lower, "https://") && !strings.HasPrefix(lower, "http://") {
		return false
	}
	return sanitize.URL(s) != ""
}

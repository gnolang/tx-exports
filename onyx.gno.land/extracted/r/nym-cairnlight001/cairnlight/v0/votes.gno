package cairnlight

import "chain"

// Vote records the caller's opinion of a card: up or down. One vote each, and
// calling again changes it. Authors cannot vote on their own cards. Votes are
// opinions and never change a card's status; only attestations do that.
func Vote(cur realm, cardID uint64, up bool) {
	vote(cur.Previous().Address(), cardID, up)
}

func vote(voter address, cardID uint64, up bool) {
	cv := cards.Get(idKey(cardID))
	if cv == nil {
		panic(fail("no such card"))
	}
	card := cv.(*Card)
	if voter == card.Author {
		panic(fail("you cannot vote on your own card"))
	}
	rateCheck(voter, "vote", 30)

	key := idKey(cardID) + "/" + voter.String()
	if prev := votes.Get(key); prev != nil {
		if prev.(bool) == up {
			return
		}
		if up {
			card.Down--
		} else {
			card.Up--
		}
	}
	votes.Set(key, up)
	if up {
		card.Up++
	} else {
		card.Down++
	}
	chain.Emit("Voted", "card", itoa(int(cardID)), "voter", voter.String(), "up", boolStr(up))
}

// Accept marks one of a question's linked cards as the answer. Only the person
// who asked can, and only once. The card's author earns a reputation point
// unless they are the asker.
func Accept(cur realm, questionID, cardID uint64) {
	accept(cur.Previous().Address(), questionID, cardID)
}

func accept(caller address, questionID, cardID uint64) {
	qv := questions.Get(idKey(questionID))
	if qv == nil {
		panic(fail("no such question"))
	}
	q := qv.(*Question)
	if caller != q.Author {
		panic(fail("only the asker can accept an answer"))
	}
	if q.Accepted != 0 {
		panic(fail("an answer is already accepted"))
	}
	linked := false
	for _, id := range q.CardIDs {
		if id == cardID {
			linked = true
		}
	}
	if !linked {
		panic(fail("that card is not linked to the question"))
	}
	q.Accepted = cardID
	card := cards.Get(idKey(cardID)).(*Card)
	if card.Author != caller {
		addRep(card.Author, 1)
	}
	chain.Emit("Accepted", "question", itoa(int(questionID)), "card", itoa(int(cardID)))
}

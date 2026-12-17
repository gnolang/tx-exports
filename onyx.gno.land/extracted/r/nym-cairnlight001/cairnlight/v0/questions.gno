package cairnlight

import (
	"chain"
	"chain/runtime"

	"gno.land/p/nym-cairnlight001/errfp/v0"
)

// Ask records an error nobody has covered yet. errText is the raw error output
// (at most 512 bytes; normalizing costs gas per byte): the realm normalizes it
// itself with errfp, so the browser form and the command-line tool store the
// same thing, and the same mistake on any machine gets the same hash.
// fingerprint is the errfp class key the caller worked out off-chain; it is
// optional, and the chain does not check it, because the template table that
// produces it is too large to keep here. tags is comma-separated.
func Ask(cur realm, title, body, errText, fingerprint, tags string) uint64 {
	return ask(cur.Previous().Address(), title, body, errText, fingerprint, tags)
}

func ask(author address, title, body, errText, fingerprint, tags string) uint64 {
	checkText("title", title, 1, maxTitle, false)
	checkText("body", body, 0, maxBody, true)
	checkText("errText", errText, 1, maxErrText, true)
	if fingerprint != "" {
		checkFingerprint(fingerprint)
	}
	tagList := parseList("tags", tags, maxTags, checkTag)
	rateCheck(author, "ask", 10)

	norm := errfp.Primary(errText)
	if norm == "" {
		panic(fail("errText has no error line in it (only build or test noise)"))
	}
	hash := errfp.Hash(norm)

	id := uint64(questionSeq.Next())
	q := &Question{
		ID:          id,
		Author:      author,
		Title:       title,
		Body:        body,
		Normalized:  norm,
		NormHash:    hash,
		Fingerprint: fingerprint,
		Tags:        tagList,
		Height:      runtime.ChainHeight(),
	}
	questions.Set(idKey(id), q)
	addIndex(questionByNorm, hash, id)
	if fingerprint != "" {
		addIndex(questionByFingerprint, fingerprint, id)
	}
	for _, t := range tagList {
		addIndex(questionByTag, t, id)
	}
	addIndex(questionByAuthor, author.String(), id)

	chain.Emit("QuestionAsked",
		"id", itoa(int(id)),
		"author", author.String(),
		"norm_hash", hash)
	return id
}

// LinkCard marks a card as an answer to a question. Only the person who asked
// the question, or the person who wrote the card, may link them.
func LinkCard(cur realm, questionID, cardID uint64) {
	linkCard(cur.Previous().Address(), questionID, cardID)
}

func linkCard(caller address, questionID, cardID uint64) {
	qv := questions.Get(idKey(questionID))
	if qv == nil {
		panic(fail("no such question"))
	}
	cv := cards.Get(idKey(cardID))
	if cv == nil {
		panic(fail("no such card"))
	}
	q := qv.(*Question)
	c := cv.(*Card)

	if caller != q.Author && caller != c.Author {
		panic(fail("only the asker or the card's author can link them"))
	}
	for _, have := range q.CardIDs {
		if have == cardID {
			panic(fail("that card is already linked to the question"))
		}
	}
	if len(q.CardIDs) >= maxLinksPerQuestion {
		panic(fail("a question can have at most " + itoa(maxLinksPerQuestion) + " linked cards"))
	}
	q.CardIDs = append(q.CardIDs, cardID)

	chain.Emit("CardLinked",
		"question", itoa(int(questionID)),
		"card", itoa(int(cardID)),
		"by", caller.String())
}

// GetQuestion returns a copy of a question.
func GetQuestion(id uint64) (Question, bool) {
	v := questions.Get(idKey(id))
	if v == nil {
		return Question{}, false
	}
	q := *(v.(*Question))
	q.Tags = append([]string(nil), q.Tags...)
	q.CardIDs = append([]uint64(nil), q.CardIDs...)
	return q, true
}

func QuestionIDsFor(fingerprint string, limit int) []uint64 {
	return idsFor(questionByFingerprint, fingerprint, limit)
}

// QuestionIDsByNorm lists questions whose normalized error hashes to norm: the
// exact-match lookup, which needs no template table.
func QuestionIDsByNorm(normHash string, limit int) []uint64 {
	return idsFor(questionByNorm, normHash, limit)
}

func QuestionIDsByTag(tag string, limit int) []uint64 { return idsFor(questionByTag, tag, limit) }

func QuestionIDsByAuthor(author address, limit int) []uint64 {
	return idsFor(questionByAuthor, author.String(), limit)
}

func QuestionCount() int { return questions.Size() }

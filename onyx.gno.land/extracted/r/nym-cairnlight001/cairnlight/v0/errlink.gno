package cairnlight

import (
	"chain"

	"gno.land/p/nym-cairnlight001/errfp/v0"
)

// AttachError tells the realm which error a card fixes: the raw output the
// broken code prints (at most 512 bytes). The realm normalizes it with errfp
// and indexes the card under the hash, so anyone who pastes the same error, on
// any machine, finds the card with no off-chain step. Only the card's author can
// do it, and only once. The text is not covered by the card's content hash.
func AttachError(cur realm, cardID uint64, errText string) {
	attachError(cur.Previous().Address(), cardID, errText)
}

func attachError(caller address, cardID uint64, errText string) {
	v := cards.Get(idKey(cardID))
	if v == nil {
		panic(fail("no such card"))
	}
	card := v.(*Card)
	if caller != card.Author {
		panic(fail("only the card's author can attach an error"))
	}
	if card.ErrHash != "" {
		panic(fail("this card already has an error attached"))
	}
	checkText("errText", errText, 1, maxErrText, true)
	norm := errfp.Primary(errText)
	if norm == "" {
		panic(fail("errText has no error line in it (only build or test noise)"))
	}
	card.ErrNorm = norm
	card.ErrHash = errfp.Hash(norm)
	addIndex(cardByNorm, card.ErrHash, cardID)
	chain.Emit("ErrorAttached", "card", itoa(int(cardID)), "norm_hash", card.ErrHash)
}

// CardIDsByNorm lists cards that fix the error with this normalized hash.
func CardIDsByNorm(normHash string, limit int) []uint64 {
	return idsFor(cardByNorm, normHash, limit)
}

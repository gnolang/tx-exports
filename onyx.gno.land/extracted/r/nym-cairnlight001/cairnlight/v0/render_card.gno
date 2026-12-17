package cairnlight

import (
	"strings"

	"gno.land/p/nym-cairnlight001/errfp/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

func cardPage(idText string) string {
	id, ok := parseID(idText)
	if !ok {
		return "# Not found\n\n" + link("Back to the front page", "") + "\n"
	}
	c, found := GetCard(id)
	if !found {
		return "# Not found\n\nThere is no such card. " + link("Back to the front page", "") + "\n"
	}
	return cardView(c) + "\n" + link("Back to the front page", "") + "\n"
}

// cardView is the whole card: the claim, the code, the test and the proof.
func cardView(c Card) string {
	out := "# " + inline(c.Title) + "\n\n"
	out += "**" + statusLabel(c) + "**\n\n"
	out += "Posted by " + link(c.Author.String(), "u/"+c.Author.String()) +
		" at block " + itoa(int(c.Height)) + ", written against " + inline(c.GnoVersion) +
		". Votes: " + itoa(c.Up) + " up, " + itoa(c.Down) + " down.\n\n"

	if c.ErrNorm != "" {
		out += "## The error it fixes\n\n" + fence("", c.ErrNorm) + "\n"
	}
	if c.Explanation != "" {
		out += "## What changed\n\n" + sanitize.Block(c.Explanation) + "\n"
	}
	out += "## Broken\n\n" + fence("go", c.Broken) + "\n"
	out += "## Fixed\n\n" + fence("go", c.Fixed) + "\n"
	out += "## Test\n\n" + fence("go", c.Test) + "\n"

	out += "## Proof\n\n"
	out += "Content hash `" + c.ContentHash + "`. An attestation counts only if it carries this hash. Stakes are in ugnot.\n\n"
	out += proofTable(c.ID)

	out += "\n## Filed under\n\n"
	for _, fp := range c.Fingerprints {
		out += "- " + link(inline(fp), fpPage(fp)) + "\n"
	}
	if len(c.Tags) > 0 {
		out += "\nTags: " + strings.Join(c.Tags, ", ") + "\n"
	}
	return out
}

// proofTable lists the newest attestations: who ran the card, on which release,
// what they saw, and what became of their stake.
func proofTable(cardID uint64) string {
	ids := AttestationIDsFor(cardID, 10)
	if len(ids) == 0 {
		return "No one has run this card yet.\n"
	}
	out := "| Verifier | Gno | Reproduced | Passed | Gas | Stake | Result |\n|---|---|---|---|---|---|---|\n"
	for _, id := range ids {
		a, ok := GetAttestation(id)
		if !ok {
			continue
		}
		out += "| " + a.Verifier.String() + " | " + inline(a.GnoVersion) + " | " + yesNo(a.Reproduces) + " | " + yesNo(a.Passes) +
			" | " + i64(a.GasUsed) + " | " + i64(a.Stake) + " | " + a.Outcome + " |\n"
	}
	return out
}

func yesNo(b bool) string {
	if b {
		return "yes"
	}
	return "no"
}

// searchPage takes whatever was typed in the box: a fingerprint (gno:...), an
// error pasted from the terminal, or a tag.
func searchPage(q string, page int) string {
	out := "# Search\n\n" + searchForm(q) + "\n"
	if strings.TrimSpace(q) == "" {
		return out + "Paste an error to find the card that fixes it.\n"
	}
	if len(q) > maxErrText {
		return out + "That is longer than " + itoa(maxErrText) + " bytes. Paste only the error line and the lines around it.\n"
	}

	// A fingerprint key.
	if strings.HasPrefix(q, "gno:") {
		return out + "Filed under " + link(inline(q), fpPage(q)) + ".\n\n" + listCards(CardIDsFor(q, maxListLimit), page, "search?q="+escapeQuery(q))
	}

	// A tag: lower-case letters, digits and '-', and at least one card has it.
	if tag := strings.ToLower(strings.TrimSpace(q)); validTag(tag) {
		if ids := CardIDsByTag(tag, maxListLimit); len(ids) > 0 {
			return out + "Cards tagged " + inline(tag) + ":\n\n" + listCards(ids, page, "search?q="+escapeQuery(q))
		}
	}

	// A pasted error: normalize it exactly as the realm does for cards and questions.
	if norm := errfp.Primary(q); norm != "" {
		hash := errfp.Hash(norm)
		out += "Looked up this error, with paths, line numbers and addresses removed:\n\n" + fence("", norm) + "\n"

		ids := CardIDsByNorm(hash, maxListLimit)
		for _, qid := range QuestionIDsByNorm(hash, maxListLimit) {
			if qu, ok := GetQuestion(qid); ok {
				for _, cid := range qu.CardIDs {
					ids = appendUnique(ids, cid)
				}
			}
		}
		asked := len(QuestionIDsByNorm(hash, maxListLimit))
		switch len(ids) {
		case 0:
			out += "No card fixes this error yet."
			if asked > 0 {
				out += " " + itoa(asked) + " " + plural(asked, "person has", "people have") + " asked about it."
			}
			out += " Ask it with `Ask` from the command line; a card linked to the question will show up here.\n"
		case 1:
			c, _ := GetCard(ids[0])
			return out + "One card matches.\n\n---\n\n" + cardView(c)
		default:
			out += itoa(len(ids)) + " cards match.\n\n" + listCards(ids, page, "search?q="+escapeQuery(q))
		}
		return out
	}

	return out + "No error line, fingerprint or tag found in that. Paste the part of the output that names the error.\n"
}

func validTag(s string) bool {
	if len(s) == 0 || len(s) > maxTagLen || s[0] == '-' {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return true
}

func listCards(ids []uint64, page int, route string) string {
	out := ""
	for _, id := range slice(ids, page) {
		out += cardRow(id)
	}
	if out == "" {
		out = "Nothing on this page.\n"
	}
	return out + pager(page, len(ids), route)
}

func appendUnique(ids []uint64, id uint64) []uint64 {
	for _, have := range ids {
		if have == id {
			return ids
		}
	}
	return append(ids, id)
}

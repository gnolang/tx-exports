package cairnlight

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"strings"
)

// PostCard adds a draft card: broken code, fixed code and a test, filed under
// one or more errfp fingerprints. fingerprints and tags are comma-separated.
// The author is whoever called; nothing the caller passes can change that.
func PostCard(cur realm, title, explanation, broken, fixed, test, fingerprints, tags, gnoVersion string) uint64 {
	// The only place identity enters: the caller, from the realm frame. The
	// work is in postCard, which can't be reached from outside.
	return postCard(cur.Previous().Address(), title, explanation, broken, fixed, test, fingerprints, tags, gnoVersion)
}

func postCard(author address, title, explanation, broken, fixed, test, fingerprints, tags, gnoVersion string) uint64 {
	checkText("title", title, 1, maxTitle, false)
	checkText("explanation", explanation, 0, maxExplanation, true)
	checkText("broken", broken, 1, maxFile, true)
	checkText("fixed", fixed, 1, maxFile, true)
	checkText("test", test, 1, maxFile, true)
	if broken == fixed {
		panic(fail("broken and fixed are identical, so there is nothing to fix"))
	}
	fps := parseList("fingerprints", fingerprints, maxFingerprints, checkFingerprint)
	if len(fps) == 0 {
		panic(fail("at least one fingerprint is required"))
	}
	tagList := parseList("tags", tags, maxTags, checkTag)
	checkVersion(gnoVersion)
	rateCheck(author, "post", 10)

	id := uint64(cardSeq.Next())
	card := &Card{
		ID:           id,
		Author:       author,
		Title:        title,
		Explanation:  explanation,
		Broken:       broken,
		Fixed:        fixed,
		Test:         test,
		Fingerprints: fps,
		Tags:         tagList,
		GnoVersion:   gnoVersion,
		ContentHash:  contentHash(broken, fixed, test),
		Status:       StatusDraft,
		Height:       runtime.ChainHeight(),
	}
	cards.Set(idKey(id), card)
	for _, fp := range fps {
		addIndex(cardByFingerprint, fp, id)
	}
	for _, t := range tagList {
		addIndex(cardByTag, t, id)
	}
	addIndex(cardByAuthor, author.String(), id)
	agentPosted(author)

	chain.Emit("CardPosted",
		"id", itoa(int(id)),
		"author", author.String(),
		"fingerprints", strings.Join(fps, ","),
		"content_hash", card.ContentHash)
	return id
}

// contentHash binds the three files together. Each is length-prefixed, so
// moving a character from one file to the next changes the hash.
func contentHash(broken, fixed, test string) string {
	data := "cairnlight/card/v1\n" +
		itoa(len(broken)) + ":" + broken + "\n" +
		itoa(len(fixed)) + ":" + fixed + "\n" +
		itoa(len(test)) + ":" + test + "\n"
	sum := sha256.Sum256([]byte(data))
	const hex = "0123456789abcdef"
	out := make([]byte, 0, 64)
	for _, b := range sum {
		out = append(out, hex[b>>4], hex[b&0x0f])
	}
	return string(out)
}

// GetCard returns a copy of a card. Changing the copy changes nothing here.
func GetCard(id uint64) (Card, bool) {
	v := cards.Get(idKey(id))
	if v == nil {
		return Card{}, false
	}
	c := *(v.(*Card))
	c.Fingerprints = append([]string(nil), c.Fingerprints...)
	c.Tags = append([]string(nil), c.Tags...)
	return c, true
}

// CardIDsFor lists cards filed under a fingerprint, newest first. Given a class
// ("gno:typecheck:1ba61c8e") it also returns cards filed under any subject of
// that class; given a key with a subject it returns only that subject.
func CardIDsFor(fingerprint string, limit int) []uint64 {
	return idsFor(cardByFingerprint, fingerprint, limit)
}

func CardIDsByTag(tag string, limit int) []uint64 { return idsFor(cardByTag, tag, limit) }

func CardIDsByAuthor(author address, limit int) []uint64 {
	return idsFor(cardByAuthor, author.String(), limit)
}

func CardCount() int { return cards.Size() }

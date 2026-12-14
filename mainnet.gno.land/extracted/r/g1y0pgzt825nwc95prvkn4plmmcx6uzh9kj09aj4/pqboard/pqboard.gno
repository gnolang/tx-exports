// Package pqboard is a message board whose authors need no account: a post
// is signed by a pqid identity's post-quantum key and anyone, for example a
// public relayer, submits it and pays the gas.
//
// Spam: an identity may post once every Cooldown blocks, checked before any
// signature work. That does not stop someone who registers many standalone
// identities; each registration and each post costs its submitter a full
// SLH-DSA verification (about 50 M gas), and a relayer should apply its own
// policy on top (see README).
package pqboard

import (
	"chain"
	"chain/runtime"
	"strconv"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1y0pgzt825nwc95prvkn4plmmcx6uzh9kj09aj4/pqid"
)

const (
	MaxText  = 280 // bytes
	Cooldown = 10  // blocks between two posts of one identity
)

// post keeps what pqid verified (nonce, epoch, key ID) and the deadline,
// so PostMessage can rebuild the signed bytes later; the signature itself
// is in the transaction, in the block at height.
type post struct {
	id       string
	key      string // pqid key ID that signed
	height   int64
	text     string
	nonce    uint64 // this realm's pqid nonce for id that the signature used
	epoch    uint64 // id's epoch when it signed
	deadline int64  // the signed deadline
}

var (
	selfPath string
	posts    *avl.Tree // seq -> *post
	lastPost *avl.Tree // id -> int64, height of the identity's last post
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	posts, lastPost = avl.NewTree(), avl.NewTree()
}

// Post publishes text as identity id. sig is by the identity's current key
// over DigestPost(id, text, deadline). Anyone may submit it.
func Post(cur realm, id string, text string, deadline int64, sig []byte) {
	payload := postPayload(text)
	h := runtime.ChainHeight()
	if next := NextPostAt(id); h < next {
		panic("pqboard: cooldown; " + id + " may post again at height " + strconv.FormatInt(next, 10))
	}
	nonce, epoch, key := pqid.Authorize(cross(cur), id, deadline, payload, sig)

	n := posts.Size()
	posts.Set(seqKey(n), &post{id: id, key: key, height: h, text: text, nonce: nonce, epoch: epoch, deadline: deadline})
	lastPost.Set(id, h)
	chain.Emit("PQPost", "n", strconv.Itoa(n), "id", id, "key", key)
}

// PostMessage returns, base64-encoded, the exact message the author's key
// signed for post n (0 for the first), rebuilt by pqid from the stored
// nonce, epoch, deadline and text, even after the author has rotated. With
// the signature from the post's transaction (in the block at the post's
// height), anyone can re-verify the post without encoding anything.
func PostMessage(n int) string {
	p, ok := posts.Get(seqKey(n)).(*post)
	if !ok {
		panic("pqboard: no post " + strconv.Itoa(n))
	}
	return pqid.AuthorizedMessage(selfPath, p.id, p.epoch, p.nonce, p.deadline, "post|"+p.text)
}

// PostCount returns the number of posts.
func PostCount() int { return posts.Size() }

// DigestPost returns the pqid message (base64) that id's key signs for
// Post(id, text, deadline).
func DigestPost(id string, text string, deadline int64) string {
	return pqid.DigestAuthorize(selfPath, id, deadline, postPayload(text))
}

// NextPostAt returns the first block height at which id may post.
func NextPostAt(id string) int64 {
	if last, ok := lastPost.Get(id).(int64); ok {
		return last + Cooldown
	}
	return 0
}

// postPayload returns "post|<text>" after checking the text: 1 to MaxText
// bytes of UTF-8 with no control characters (so no line breaks).
func postPayload(text string) string {
	if text == "" || len(text) > MaxText || !utf8.ValidString(text) {
		panic("pqboard: text must be 1 to " + strconv.Itoa(MaxText) + " bytes of valid UTF-8")
	}
	for _, r := range text {
		if r < 0x20 || r == 0x7f {
			panic("pqboard: text must not contain control characters or line breaks")
		}
	}
	return "post|" + text
}

func seqKey(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

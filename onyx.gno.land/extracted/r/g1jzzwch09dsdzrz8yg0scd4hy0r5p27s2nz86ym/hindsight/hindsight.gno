// Package hindsight lets anyone seal a prediction today and open it later,
// with proof that it was never changed.
//
// How it works:
//
//  1. Seal: you publish only a fingerprint, sha256(secret + ":" + text),
//     plus a public topic and an opening time. Nobody can read the
//     prediction, and you cannot change it later.
//  2. Open: after the opening time, you send the text and the secret. The
//     realm recomputes the fingerprint and only accepts an exact match.
//  3. Judge: other people mark an opened prediction "right" or "wrong".
//     With at least MinVotes votes, the majority decides: Called it, or Missed.
//
// Predictions left closed for more than OpenGrace after their opening time
// count as "Kept closed" on the board, so nobody can quietly hide misses.
package hindsight

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	MaxTopicLen     = 80
	MaxTextLen      = 280
	MinSecretLen    = 16
	MaxSecretLen    = 128
	MinVotes        = 3
	MaxOpenPerUser  = 50 // sealed and not yet opened, per author
	MinLeadTime     = 5 * time.Minute
	MaxLeadTime     = 5 * 365 * 24 * time.Hour
	OpenGrace       = 7 * 24 * time.Hour
	verdictRight    = "right"
	verdictWrong    = "wrong"
	fingerprintSize = 64
)

// Status of a prediction, always shown with an icon and words.
type Status int

const (
	StatusSealed     Status = iota // waiting for its opening time
	StatusReady                    // opening time passed, author may open it
	StatusKeptClosed               // not opened within OpenGrace
	StatusAwaiting                 // opened, fewer than MinVotes votes or a tie
	StatusCalledIt                 // opened, majority "right"
	StatusMissed                   // opened, majority "wrong"
)

func (s Status) Label() string {
	switch s {
	case StatusSealed:
		return "Sealed"
	case StatusReady:
		return "Ready to open"
	case StatusKeptClosed:
		return "Kept closed"
	case StatusAwaiting:
		return "Awaiting verdict"
	case StatusCalledIt:
		return "Called it"
	case StatusMissed:
		return "Missed"
	}
	return "Unknown"
}

// Icon is the status drawn as a small SVG (the only image type gnoweb
// allows), to sit beside the words. It matches the seal maker's icons.
func (s Status) Icon() string {
	const lock = "<rect x='5' y='11' width='14' height='10' rx='2'/><path d='M8 11V8a4 4 0 0 1 8 0v3'/>"
	switch s {
	case StatusSealed:
		return svgIcon("#3A4842", lock)
	case StatusReady:
		return svgIcon("#8A6410", "<rect x='5' y='11' width='14' height='10' rx='2'/><path d='M8 11V8a4 4 0 0 1 7.5-2'/>")
	case StatusKeptClosed:
		return svgIcon("#3A4842", "<path d='M3 12s3.5-6 9-6c1.6 0 3 .5 4.2 1.2M21 12s-3.5 6-9 6c-1.6 0-3-.5-4.2-1.2'/><path d='M4 20 20 4'/>")
	case StatusAwaiting:
		return svgIcon("#3A4842", "<circle cx='12' cy='12' r='9'/><path d='M12 7v5l3 2'/>")
	case StatusCalledIt:
		return svgIcon("#1E6B45", "<circle cx='12' cy='12' r='9'/><circle cx='12' cy='12' r='5'/><circle cx='12' cy='12' r='1.2'/>")
	case StatusMissed:
		return svgIcon("#A1281E", "<path d='M6 6l12 12M18 6L6 18'/>")
	}
	return ""
}

var svgEscape = strings.NewReplacer("<", "%3C", ">", "%3E", "#", "%23", " ", "%20", "'", "%27", "(", "%28", ")", "%29", "\"", "%22")

func svgIcon(color, body string) string {
	svg := "<svg xmlns='http://www.w3.org/2000/svg' width='18' height='18' viewBox='0 0 24 24' fill='none' stroke='" + color +
		"' stroke-width='2.2' stroke-linecap='round' stroke-linejoin='round'>" + body + "</svg>"
	return "![](data:image/svg+xml," + svgEscape.Replace(svg) + ")"
}

type Prediction struct {
	ID          int
	Author      address
	Topic       string
	Fingerprint string
	SealedAt    time.Time
	OpensAt     time.Time

	Opened   bool
	OpenedAt time.Time
	Text     string

	Right  int
	Wrong  int
	voters *avl.Tree // address string -> verdict string
}

// StatusAt works out the status at time now.
func (p *Prediction) StatusAt(now time.Time) Status {
	if !p.Opened {
		if now.Before(p.OpensAt) {
			return StatusSealed
		}
		if now.After(p.OpensAt.Add(OpenGrace)) {
			return StatusKeptClosed
		}
		return StatusReady
	}
	if p.Right+p.Wrong < MinVotes || p.Right == p.Wrong {
		return StatusAwaiting
	}
	if p.Right > p.Wrong {
		return StatusCalledIt
	}
	return StatusMissed
}

func (p *Prediction) Status() Status { return p.StatusAt(time.Now()) }

// VoteOf returns "right", "wrong" or "" for the given voter.
func (p *Prediction) VoteOf(voter address) string {
	v := p.voters.Get(voter.String())
	if v == nil {
		return ""
	}
	return v.(string)
}

var (
	nextID      = 1
	predictions = avl.NewTree() // padded id -> *Prediction
	byAuthor    = avl.NewTree() // address -> *avl.Tree (padded id -> *Prediction)
	// fingerprint -> *Prediction, so Open needs only the text and secret
	byFingerprint = avl.NewTree()
)

// Seal stores a new sealed prediction and returns its id.
//
// fingerprint: hex sha256 of secret + ":" + text (64 lowercase hex chars).
// topic: what the prediction is about, shown publicly (for example "Bitcoin price").
// opensAt: when it may be opened, as Unix seconds (UTC).
func Seal(cur realm, fingerprint string, topic string, opensAt int64) int {
	author := cur.Previous().Address()
	now := time.Now()

	fingerprint = strings.ToLower(strings.TrimSpace(fingerprint))
	if !isHex(fingerprint, fingerprintSize) {
		panic("fingerprint must be 64 hex characters (a sha256)")
	}
	topic = cleanLine(topic)
	if topic == "" {
		panic("topic is required, for example: Bitcoin price at the end of 2027")
	}
	if len(topic) > MaxTopicLen {
		panic("topic is too long, keep it under " + strconv.Itoa(MaxTopicLen) + " characters")
	}
	opens := time.Unix(opensAt, 0).UTC()
	if opens.Before(now.Add(MinLeadTime)) {
		panic("opening time must be at least 5 minutes from now")
	}
	if opens.After(now.Add(MaxLeadTime)) {
		panic("opening time must be within 5 years")
	}
	if byFingerprint.Has(fingerprint) {
		panic("this fingerprint is already sealed, use a new secret")
	}
	if countUnopened(author) >= MaxOpenPerUser {
		panic("you already have " + strconv.Itoa(MaxOpenPerUser) + " sealed predictions, open some first")
	}

	p := &Prediction{
		ID:          nextID,
		Author:      author,
		Topic:       topic,
		Fingerprint: fingerprint,
		SealedAt:    now,
		OpensAt:     opens,
		voters:      avl.NewTree(),
	}
	nextID++

	key := padID(p.ID)
	predictions.Set(key, p)
	mine := authorTree(author, true)
	mine.Set(key, p)
	byFingerprint.Set(fingerprint, p)
	return p.ID
}

// Open reveals a sealed prediction and returns its id. The text and secret
// find the prediction by its fingerprint, so you do not need to remember the
// id. Only the author can open it, and only after its opening time.
func Open(cur realm, text string, secret string) int {
	caller := cur.Previous().Address()
	if len(secret) < MinSecretLen || len(secret) > MaxSecretLen {
		panic("secret must be between 16 and 128 characters")
	}
	if len(text) == 0 || len(text) > MaxTextLen {
		panic("text must be between 1 and 280 characters")
	}
	v := byFingerprint.Get(Fingerprint(text, secret))
	if v == nil {
		panic("no sealed prediction matches this text and secret")
	}
	p := v.(*Prediction)
	if p.Author != caller {
		panic("only the author can open this prediction")
	}
	if p.Opened {
		panic("this prediction is already open")
	}
	now := time.Now()
	if now.Before(p.OpensAt) {
		panic("too early: this prediction opens on " + FormatTime(p.OpensAt))
	}
	p.Opened = true
	p.OpenedAt = now
	p.Text = text
	return p.ID
}

// Judge records your verdict on an opened prediction: "right" or "wrong".
// You cannot judge your own prediction, and you can vote once.
func Judge(cur realm, id int, verdict string) {
	voter := cur.Previous().Address()
	p := mustGet(id)
	if !p.Opened {
		panic("only opened predictions can be judged")
	}
	if p.Author == voter {
		panic("you cannot judge your own prediction")
	}
	verdict = strings.ToLower(strings.TrimSpace(verdict))
	if verdict != verdictRight && verdict != verdictWrong {
		panic(`verdict must be "right" or "wrong"`)
	}
	if p.voters.Has(voter.String()) {
		panic("you already judged this prediction")
	}
	p.voters.Set(voter.String(), verdict)
	if verdict == verdictRight {
		p.Right++
	} else {
		p.Wrong++
	}
}

// Fingerprint returns hex(sha256(secret + ":" + text)). It is the same value
// the seal maker page computes in your browser. Calling it on a node sends
// your text to that node, so prefer computing it locally.
func Fingerprint(text, secret string) string {
	sum := sha256.Sum256([]byte(secret + ":" + text))
	return hex.EncodeToString(sum[:])
}

// Count returns how many predictions were sealed.
func Count() int { return predictions.Size() }

// Get returns a copy of the public fields of a prediction, or false.
func Get(id int) (Prediction, bool) {
	v := predictions.Get(padID(id))
	if v == nil {
		return Prediction{}, false
	}
	p := v.(*Prediction)
	return Prediction{
		ID: p.ID, Author: p.Author, Topic: p.Topic, Fingerprint: p.Fingerprint,
		SealedAt: p.SealedAt, OpensAt: p.OpensAt, Opened: p.Opened,
		OpenedAt: p.OpenedAt, Text: p.Text, Right: p.Right, Wrong: p.Wrong,
	}, true
}

func mustGet(id int) *Prediction {
	v := predictions.Get(padID(id))
	if v == nil {
		panic("no prediction with id " + strconv.Itoa(id))
	}
	return v.(*Prediction)
}

func authorTree(a address, create bool) *avl.Tree {
	v := byAuthor.Get(a.String())
	if v != nil {
		return v.(*avl.Tree)
	}
	if !create {
		return nil
	}
	t := avl.NewTree()
	byAuthor.Set(a.String(), t)
	return t
}

func countUnopened(a address) int {
	t := authorTree(a, false)
	if t == nil {
		return 0
	}
	n := 0
	t.Iterate("", "", func(_ string, v any) bool {
		if !v.(*Prediction).Opened {
			n++
		}
		return false
	})
	return n
}

// padID keeps ids in numeric order inside the AVL trees.
func padID(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func isHex(s string, n int) bool {
	if len(s) != n {
		return false
	}
	for _, c := range s {
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

// cleanLine trims a string and folds any line breaks or tabs into spaces.
func cleanLine(s string) string {
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\t", " ")
	return strings.TrimSpace(s)
}

// FormatTime shows times in UTC, for example "31 Dec 2027, 23:00 UTC".
func FormatTime(t time.Time) string {
	return t.UTC().Format("2 Jan 2006, 15:04") + " UTC"
}

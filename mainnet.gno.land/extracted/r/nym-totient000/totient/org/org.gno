// Package org runs private votes for a company, club or team. The organiser
// opens a vote and hands out one invite link per person. A person votes by
// signing in with any Google account and using their link once.
//
// Only the Merkle root of the invite keys is stored, so a vote for 1,000
// people costs the same as a vote for 10. A link's key signs the identity
// that uses it, so nobody who sees a vote in flight can take the invite.
//
// Votes are public: anyone can see which identity chose what, and an
// organiser who remembers who got which link can tell how that person voted.
// The organiser's name is text they typed. The chain does not prove it.
package org

import (
	"chain"
	"chain/runtime"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/nt/markdown/sanitize/v0"
	totient "gno.land/r/nym-totient000/totient/v2"
)

const (
	MinInvites        = 2
	MaxInvites        = 1024
	MaxDuration int64 = 30 * 24 * 3600
)

// Ballot is one vote. It is kept flat, because each slice or tree would cost
// its own storage deposit.
type Ballot struct {
	ID       int
	Org      string
	Question string
	Options  string // separated by "|"
	Invites  int
	Root     string // hex
	Creator  string // identity
	Closes   int64
	votes    string // one record per vote: see record
}

var ballots []*Ballot

// CreateAction is what the organiser's session key signs. It commits to
// every argument of Create.
func CreateAction(name, question, options, rootHex string, invites int, durationSec int64) string {
	var buf []byte
	for _, s := range []string{name, question, options, rootHex, strconv.Itoa(invites), strconv.FormatInt(durationSec, 10)} {
		buf = appendField(buf, s)
	}
	sum := sha256.Sum256(buf)
	return "org:create:" + hex.EncodeToString(sum[:])
}

// Create opens a vote for the holders of invites links. options are
// separated by "|". rootHex is the Merkle root of the invite keys.
func Create(cur realm, name, question, options, rootHex string, invites int, durationSec int64, sessionPubHex string, seq int64, sigHex string) int {
	mustText("organiser", name, 60)
	mustText("question", question, 200)
	opts := strings.Split(options, "|")
	if len(opts) < 2 || len(opts) > 8 {
		panic("org: need 2 to 8 options")
	}
	for _, o := range opts {
		mustText("option", o, 80)
	}
	root, err := hex.DecodeString(rootHex)
	if err != nil || len(root) != 32 {
		panic("org: root must be 32 bytes of hex")
	}
	if invites < MinInvites || invites > MaxInvites {
		panic("org: need 2 to 1024 invites")
	}
	if durationSec < 60 || durationSec > MaxDuration {
		panic("org: duration must be 1 minute to 30 days")
	}
	id := totient.Authorize(cross(cur), sessionPubHex, CreateAction(name, question, options, rootHex, invites, durationSec), seq, sigHex)
	now := time.Now().Unix()
	b := &Ballot{
		ID: len(ballots) + 1, Org: name, Question: question, Options: options,
		Invites: invites, Root: hex.EncodeToString(root), Creator: id, Closes: now + durationSec,
	}
	ballots = append(ballots, b)
	chain.Emit("OrgVoteCreated", "id", strconv.Itoa(b.ID), "by", id, "invites", strconv.Itoa(invites))
	return b.ID
}

// VoteAction is what a voter's session key signs.
func VoteAction(ballotID, option, index int) string {
	return "org:vote:" + strconv.Itoa(ballotID) + ":" + strconv.Itoa(option) + ":" + strconv.Itoa(index)
}

// InviteMessage is what an invite's key signs: this invite is used in this
// vote, on this chain and realm, by this identity.
func InviteMessage(chainID, orgRealm string, ballotID, index int, identity string) []byte {
	var buf []byte
	for _, s := range []string{"totient/org/invite", chainID, orgRealm, strconv.Itoa(ballotID), strconv.Itoa(index), identity} {
		buf = appendField(buf, s)
	}
	return buf
}

// Vote counts one vote for the Google identity behind the session. The invite
// is number index, with key invitePubHex. proofHex holds the Merkle siblings,
// leaf first. Each invite and each identity votes once.
func Vote(cur realm, ballotID, option, index int, invitePubHex, proofHex, inviteSigHex, sessionPubHex string, seq int64, sigHex string) string {
	b := get(ballotID)
	if time.Now().Unix() >= b.Closes {
		panic("org: this vote is closed")
	}
	if option < 0 || option >= len(strings.Split(b.Options, "|")) {
		panic("org: no such option")
	}
	root, err := hex.DecodeString(b.Root)
	if err != nil {
		panic(err.Error())
	}
	pub, err := hex.DecodeString(invitePubHex)
	if err != nil || len(pub) != 32 || !Invited(root, b.Invites, index, pub, proofHex) {
		panic("org: this invite is not for this vote")
	}
	if b.has(0, number(index)) {
		panic("org: this invite was already used")
	}
	id := totient.Authorize(cross(cur), sessionPubHex, VoteAction(ballotID, option, index), seq, sigHex)
	sig, err := hex.DecodeString(inviteSigHex)
	if err != nil || len(sig) != 64 || !ed25519.Verify(pub, InviteMessage(runtime.ChainID(), cur.PkgPath(), ballotID, index, id), sig) {
		panic("org: the invite key did not sign for this account")
	}
	if b.has(4, id[:32]) {
		panic("org: this Google account already voted")
	}
	b.votes += number(index) + id[:32] + strconv.Itoa(option)
	chain.Emit("OrgVoted", "id", strconv.Itoa(ballotID), "option", strconv.Itoa(option), "identity", id)
	return id
}

// Invited reports whether pub is invite number index under root. The tree
// has the next power of two of leaves; the missing ones are zero. A leaf is
// SHA-256(0x00 || key), a node SHA-256(0x01 || left || right).
func Invited(root []byte, invites, index int, pub []byte, proofHex string) bool {
	if index < 0 || index >= invites {
		return false
	}
	proof, err := hex.DecodeString(proofHex)
	if err != nil {
		return false
	}
	h := sha256.Sum256(append([]byte{0}, pub...))
	for width := 1; width < invites; width *= 2 {
		if len(proof) < 32 {
			return false
		}
		node := []byte{1}
		if index%2 == 0 {
			node = append(append(node, h[:]...), proof[:32]...)
		} else {
			node = append(append(node, proof[:32]...), h[:]...)
		}
		h = sha256.Sum256(node)
		proof = proof[32:]
		index /= 2
	}
	return len(proof) == 0 && string(h[:]) == string(root)
}

// HasVoted reports whether identity voted in a ballot.
func HasVoted(ballotID int, identity string) bool {
	return len(identity) == 64 && get(ballotID).has(4, identity[:32])
}

// InviteUsed reports whether invite number index was used.
func InviteUsed(ballotID, index int) bool { return get(ballotID).has(0, number(index)) }

// Count is the number of votes; IDs run from 1 to Count().
func Count() int { return len(ballots) }

// JSON describes one vote for apps.
func JSON(ballotID int) string {
	b := get(ballotID)
	opts, counts := "", ""
	tally := b.Counts()
	for i, o := range strings.Split(b.Options, "|") {
		if i > 0 {
			opts += ","
			counts += ","
		}
		opts += quote(o)
		counts += strconv.Itoa(tally[i])
	}
	return `{"id":` + strconv.Itoa(b.ID) + `,"org":` + quote(b.Org) + `,"question":` + quote(b.Question) +
		`,"options":[` + opts + `],"counts":[` + counts + `],"invites":` + strconv.Itoa(b.Invites) +
		`,"root":"` + b.Root + `","creator":"` + b.Creator +
		`","closes":` + strconv.FormatInt(b.Closes, 10) + `,"open":` + strconv.FormatBool(time.Now().Unix() < b.Closes) + `}`
}

// Render lists the newest votes.
func Render(_ string) string {
	out := "# Totient company votes\n\nInvite-only votes. Each invite link and each Google account votes once, and this realm checks both. " +
		"The organiser's name is text they typed.\n\n"
	if len(ballots) == 0 {
		return out + "No votes yet.\n"
	}
	for i := len(ballots) - 1; i >= 0 && len(ballots)-i <= 20; i-- {
		b := ballots[i]
		state := "open"
		if time.Now().Unix() >= b.Closes {
			state = "closed"
		}
		out += "## " + strconv.Itoa(b.ID) + ". " + sanitize.InlineText(b.Question) + " (" + state + ")\n\nOrganiser: " +
			sanitize.InlineText(b.Org) + ". " + strconv.Itoa(len(b.votes)/record) + " of " + strconv.Itoa(b.Invites) +
			" invites used.\n\n| Option | Votes |\n| --- | --- |\n"
		tally := b.Counts()
		for j, o := range strings.Split(b.Options, "|") {
			out += "| " + sanitize.TableCell(o) + " | " + strconv.Itoa(tally[j]) + " |\n"
		}
		out += "\n"
	}
	return out
}

// record is one vote in Ballot.votes: the invite number in 4 digits, the first
// 128 bits of the identity in hex, then the option.
const record = 4 + 32 + 1

// Counts is the number of votes for each option.
func (b *Ballot) Counts() []int {
	out := make([]int, strings.Count(b.Options, "|")+1)
	for i := record - 1; i < len(b.votes); i += record {
		out[b.votes[i]-'0']++
	}
	return out
}

// has reports whether a record holds v at offset.
func (b *Ballot) has(offset int, v string) bool {
	for i := offset; i < len(b.votes); i += record {
		if b.votes[i:i+len(v)] == v {
			return true
		}
	}
	return false
}

func number(index int) string {
	s := strconv.Itoa(index)
	return "0000"[:4-len(s)] + s
}

func get(id int) *Ballot {
	if id < 1 || id > len(ballots) {
		panic("org: no such vote")
	}
	return ballots[id-1]
}

// mustText refuses empty, padded or too long text, invalid UTF-8, and
// characters that do not print (controls, bidi overrides, zero-width).
func mustText(what, s string, max int) {
	if s == "" || len(s) > max || strings.TrimSpace(s) != s || !utf8.ValidString(s) {
		panic("org: " + what + " must be 1 to " + strconv.Itoa(max) + " bytes of trimmed text")
	}
	for _, c := range s {
		if !strconv.IsPrint(c) {
			panic("org: " + what + " has a character that does not print")
		}
	}
}

// quote is safe for JSON because mustText leaves only printable characters.
func quote(s string) string {
	return `"` + strings.ReplaceAll(strings.ReplaceAll(s, `\`, `\\`), `"`, `\"`) + `"`
}

func appendField(buf []byte, s string) []byte {
	var l [2]byte
	binary.BigEndian.PutUint16(l[:], uint16(len(s)))
	return append(append(buf, l[:]...), s...)
}

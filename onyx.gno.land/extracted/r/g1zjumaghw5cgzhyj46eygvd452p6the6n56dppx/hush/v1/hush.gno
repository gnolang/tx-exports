// Package hush runs anonymous polls on gno.land.
//
// A group is a list of Semaphore identity commitments, kept as a Merkle tree on chain. A poll
// takes a snapshot of its group's root when it opens. To vote, a member proves with Semaphore that
// their commitment is in that snapshot, without saying which one, and sends a nullifier that is the
// same every time the same identity votes in the same poll. The realm counts the vote and records
// the nullifier, so nobody votes twice and nobody can tell who voted for what.
//
// Proofs are made off chain, in the browser or with the Semaphore tooling; see the Hush client.
package hush

import (
	"chain"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/hush/leanimt/v1"
	"gno.land/p/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/hush/semaphore/v1"
)

const (
	MaxNameLen     = 80
	MaxQuestionLen = 280
	MaxOptionLen   = 80
	MaxOptions     = 10
	MinDuration    = 5 * time.Minute
	MaxDuration    = 90 * 24 * time.Hour
)

type group struct {
	id     uint64
	name   string
	admin  address
	open   bool // anyone may join, once per address; otherwise only the admin adds members
	tree   leanimt.Tree
	joined avl.Tree // address -> true
	polls  []uint64
}

type poll struct {
	id         uint64
	group      uint64
	question   string
	options    []string
	creator    address
	root       []byte // the group's root when the poll opened
	members    int    // the group's size then
	depth      int    // the tree depth every proof must be made for: max(1, the group's depth then)
	scope      []byte
	ends       time.Time
	tally      []int
	nullifiers avl.Tree // nullifier -> true
}

var (
	groups []*group
	polls  []*poll
)

var selfPath string // this realm's package path

func init(cur realm) { selfPath = cur.PkgPath() }

func getGroup(id uint64) *group {
	if id == 0 || id > uint64(len(groups)) {
		panic("no such group")
	}
	return groups[id-1]
}

func getPoll(id uint64) *poll {
	if id == 0 || id > uint64(len(polls)) {
		panic("no such poll")
	}
	return polls[id-1]
}

func checkText(what, s string, max int) {
	if strings.TrimSpace(s) == "" {
		panic(what + " is empty")
	}
	if len(s) > max {
		panic(what + " is longer than " + strconv.Itoa(max) + " bytes")
	}
	if !utf8.ValidString(s) {
		panic(what + " is not valid UTF-8")
	}
	for _, r := range s {
		if !unicode.IsPrint(r) {
			panic(what + " must be one line of printable text")
		}
	}
}

// CreateGroup creates a group and returns its id. The caller is its admin. In an open group
// anyone may join (one commitment per address) and create polls; in a closed group only the
// admin adds members and creates polls.
func CreateGroup(cur realm, name string, open bool) uint64 {
	checkText("name", name, MaxNameLen)
	g := &group{id: uint64(len(groups) + 1), name: name, admin: cur.Previous().Address(), open: open}
	groups = append(groups, g)
	chain.Emit("GroupCreated", "group", utoa(g.id), "admin", g.admin.String(), "open", strconv.FormatBool(open))
	return g.id
}

func addMember(g *group, commitment string) {
	c, err := semaphore.Decode32(commitment)
	if err != nil {
		panic("commitment must be 32 bytes in hex")
	}
	index := g.tree.Insert(c)
	chain.Emit("MemberAdded", "group", utoa(g.id), "index", strconv.Itoa(index), "commitment", hex.EncodeToString(c),
		"root", hex.EncodeToString(g.tree.Root()))
}

// Join adds the caller's identity commitment (64 hex digits) to an open group. Each address joins
// a group once.
func Join(cur realm, groupID uint64, commitment string) {
	g := getGroup(groupID)
	if !g.open {
		panic("this group is closed: ask its admin to add you")
	}
	caller := cur.Previous().Address()
	if g.joined.Has(caller.String()) {
		panic("this address has already joined")
	}
	addMember(g, commitment)
	g.joined.Set(caller.String(), true)
}

// AddMember adds an identity commitment to a group. Only the group's admin may call it.
func AddMember(cur realm, groupID uint64, commitment string) {
	g := getGroup(groupID)
	if cur.Previous().Address() != g.admin {
		panic("only the group admin adds members")
	}
	addMember(g, commitment)
}

// CreatePoll opens a poll for the members a group has now and returns its id. options are
// separated by "|". The poll closes after minutes minutes.
func CreatePoll(cur realm, groupID uint64, question, options string, minutes int64) uint64 {
	g := getGroup(groupID)
	caller := cur.Previous().Address()
	if !g.open && caller != g.admin {
		panic("only the group admin opens polls in a closed group")
	}
	if g.tree.Size() == 0 {
		panic("the group has no members yet")
	}
	checkText("question", question, MaxQuestionLen)
	opts := strings.Split(options, "|")
	if len(opts) < 2 || len(opts) > MaxOptions {
		panic("a poll needs 2 to " + strconv.Itoa(MaxOptions) + " options, separated by |")
	}
	for i := range opts {
		opts[i] = strings.TrimSpace(opts[i])
		checkText("option", opts[i], MaxOptionLen)
	}
	d := time.Duration(minutes) * time.Minute
	if d < MinDuration || d > MaxDuration {
		panic("a poll runs from 5 minutes to 90 days")
	}
	id := uint64(len(polls) + 1)
	depth := g.tree.Depth()
	if depth < 1 {
		depth = 1
	}
	p := &poll{id: id, group: g.id, question: question, options: opts, creator: caller,
		root: g.tree.Root(), members: g.tree.Size(), depth: depth, scope: Scope(id), ends: time.Now().Add(d),
		tally: make([]int, len(opts))}
	polls = append(polls, p)
	g.polls = append(g.polls, id)
	chain.Emit("PollCreated", "poll", utoa(id), "group", utoa(g.id), "root", hex.EncodeToString(p.root),
		"members", strconv.Itoa(p.members))
	return id
}

// Scope is the Semaphore scope of a poll: sha256 of this realm's path, "/poll/" and the poll id.
// A member's nullifier differs in every poll, so votes in two polls cannot be linked.
func Scope(pollID uint64) []byte {
	h := sha256.Sum256([]byte(selfPath + "/poll/" + utoa(pollID)))
	return h[:]
}

// Message is the Semaphore message of a vote for an option: the option index as a 32-byte number.
func Message(option int) []byte {
	m := make([]byte, 32)
	m[30], m[31] = byte(option>>8), byte(option)
	return m
}

// Vote counts an anonymous vote. nullifier and points come from the Semaphore proof, made for the
// poll's root (the group as it was when the poll opened) at the poll's tree depth, the poll's
// Scope and the option's Message. Every proof for a poll uses the same depth, so the proof says
// nothing about where in the tree the voter is. Anyone may send the transaction: the proof, not
// the sender, says the voter is a member, so a voter who wants to hide even their address can
// have someone else send it.
func Vote(cur realm, pollID uint64, option int, nullifier, points string) {
	p := getPoll(pollID)
	if !time.Now().Before(p.ends) {
		panic("the poll is closed")
	}
	if option < 0 || option >= len(p.options) {
		panic("no such option")
	}
	n, err := semaphore.Decode32(nullifier)
	if err != nil {
		panic("nullifier must be 32 bytes in hex")
	}
	if p.nullifiers.Has(string(n)) {
		panic("this identity has already voted in this poll")
	}
	pts, err := semaphore.ParsePoints(points)
	if err != nil {
		panic("points must be 8 comma-separated 32-byte hex values")
	}
	proof := semaphore.Proof{Depth: p.depth, Root: p.root, Nullifier: n, Message: Message(option), Scope: p.scope, Points: pts}
	if err := semaphore.Verify(proof); err != nil {
		panic("the proof is not valid for this poll and option")
	}
	p.nullifiers.Set(string(n), true)
	p.tally[option]++
	chain.Emit("Voted", "poll", utoa(pollID), "option", strconv.Itoa(option), "nullifier", hex.EncodeToString(n))
}

func utoa(n uint64) string { return strconv.FormatUint(n, 10) }

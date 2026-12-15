// Package hush runs anonymous polls on gno.land.
//
// A group is a list of Semaphore identity commitments, kept as a Merkle tree that the realm builds
// on chain: nobody publishes the root, so nobody has to be trusted with it. A poll is open to the
// members who joined its group before the poll started, now or at a time set in advance. To vote, a
// member proves with Semaphore that their commitment is in that snapshot of the tree, without
// saying which one, and sends a nullifier that is the same every time the same identity votes in
// the same poll. The realm counts the vote and records the nullifier, so nobody votes twice and
// nobody can tell who voted for what.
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

	"gno.land/p/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/hush/leanimt/v1"
	"gno.land/p/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/hush/semaphore/v1"
	"gno.land/p/nt/avl/v0"
)

const (
	MaxNameLen     = 80
	MaxQuestionLen = 280
	MaxOptionLen   = 80
	MaxOptions     = 10
	MinMinutes     = 5         // the shortest poll
	MaxMinutes     = 90 * 1440 // the longest poll, and the furthest ahead a poll may start
)

type group struct {
	id      uint64
	name    string
	admin   address
	open    bool // anyone may join, once per address; otherwise only the admin adds members
	tree    leanimt.Tree
	history avl.Tree // member index -> *mark: when each member joined and the root it made
	joined  avl.Tree // address -> true
	polls   []uint64
}

// mark records the group right after a member joined.
type mark struct {
	at   time.Time
	root []byte
}

type poll struct {
	id         uint64
	group      uint64
	question   string
	options    []string
	creator    address
	starts     time.Time // voting opens; the poll is for the members as of then
	ends       time.Time
	root       []byte // the snapshot: the group's root when the poll started; nil until taken
	members    int    // the group's size then
	depth      int    // the tree depth every proof must use: max(1, the group's depth then)
	scope      []byte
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

func checkText(what, s string, limit int) {
	if strings.TrimSpace(s) == "" {
		panic(what + " is empty")
	}
	if len(s) > limit {
		panic(what + " is longer than " + strconv.Itoa(limit) + " bytes")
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
	root := g.tree.Root()
	g.history.Set(indexKey(index), &mark{at: time.Now(), root: root})
	chain.Emit("MemberAdded", "group", utoa(g.id), "index", strconv.Itoa(index), "commitment", hex.EncodeToString(c),
		"root", hex.EncodeToString(root))
}

func indexKey(i int) string {
	s := strconv.Itoa(i)
	return strings.Repeat("0", 10-len(s)) + s
}

// before returns how many members had joined g before t and the root they made (nil for none).
// Members join in time order, so this is a binary search over the group's history.
func (g *group) before(t time.Time) (int, []byte) {
	at := func(i int) *mark {
		return g.history.Get(indexKey(i)).(*mark)
	}
	lo, hi := 0, g.tree.Size()
	for lo < hi {
		mid := (lo + hi) / 2
		if at(mid).at.Before(t) {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo == 0 {
		return 0, nil
	}
	return lo, at(lo - 1).root
}

// depthFor is the tree depth of a group of n members, at least 1: the depth every proof for a poll
// on those members is made at.
func depthFor(n int) int {
	d := 1
	for (1 << d) < n {
		d++
	}
	return d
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

// CreatePoll creates a poll and returns its id. options are separated by "|". The poll starts in
// startsIn minutes (0 for now) and runs for minutes minutes. It is for the group's members as of
// its start: for a poll that starts now, the members so far; for one set to start later, those who
// joined in a block before its start time. So a poll set to start later lets people join first,
// and nobody can join to stuff a poll once it has started.
func CreatePoll(cur realm, groupID uint64, question, options string, startsIn, minutes int64) uint64 {
	g := getGroup(groupID)
	caller := cur.Previous().Address()
	if !g.open && caller != g.admin {
		panic("only the group admin opens polls in a closed group")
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
	if minutes < MinMinutes || minutes > MaxMinutes {
		panic("a poll runs from 5 minutes to 90 days")
	}
	if startsIn < 0 || startsIn > MaxMinutes {
		panic("a poll starts now (0) or within 90 days")
	}
	if startsIn == 0 && g.tree.Size() == 0 {
		panic("the group has no members yet: start the poll later, once they have joined")
	}
	id := uint64(len(polls) + 1)
	now := time.Now()
	starts := now.Add(time.Duration(startsIn) * time.Minute)
	p := &poll{id: id, group: g.id, question: question, options: opts, creator: caller, scope: Scope(id),
		starts: starts, ends: starts.Add(time.Duration(minutes) * time.Minute), tally: make([]int, len(opts))}
	if startsIn == 0 {
		p.root, p.members, p.depth = g.tree.Root(), g.tree.Size(), depthFor(g.tree.Size())
	}
	polls = append(polls, p)
	g.polls = append(g.polls, id)
	chain.Emit("PollCreated", "poll", utoa(id), "group", utoa(g.id), "starts", strconv.FormatInt(starts.Unix(), 10),
		"ends", strconv.FormatInt(p.ends.Unix(), 10))
	return id
}

// snapshot returns the members a poll is for: their root, their number and the depth proofs use.
// started is false before the poll starts, when the snapshot does not exist yet.
func (p *poll) snapshot() (root []byte, members, depth int, started bool) {
	if p.root != nil {
		return p.root, p.members, p.depth, true
	}
	if time.Now().Before(p.starts) {
		return nil, 0, 0, false
	}
	members, root = groups[p.group-1].before(p.starts)
	return root, members, depthFor(members), true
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
// poll's snapshot root at the poll's tree depth (see PollJSON), the poll's Scope and the option's
// Message. Every proof for a poll uses the same depth, so the proof says nothing about where in the
// tree the voter is. Anyone may send the transaction: the proof, not the sender, says the voter is
// a member, so a voter who wants to hide even their address can have someone else send it.
func Vote(cur realm, pollID uint64, option int, nullifier, points string) {
	p := getPoll(pollID)
	root, members, depth, started := p.snapshot()
	if !started {
		panic("the poll starts at " + stamp(p.starts))
	}
	if !time.Now().Before(p.ends) {
		panic("the poll is closed")
	}
	if members == 0 {
		panic("nobody had joined the group when the poll started")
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
	proof := semaphore.Proof{Depth: depth, Root: root, Nullifier: n, Message: Message(option), Scope: p.scope, Points: pts}
	if err := semaphore.Verify(proof); err != nil {
		panic("the proof is not valid for this poll and option")
	}
	if p.root == nil { // the first vote of a poll that started later keeps its snapshot
		p.root, p.members, p.depth = root, members, depth
	}
	p.nullifiers.Set(string(n), true)
	p.tally[option]++
	chain.Emit("Voted", "poll", utoa(pollID), "option", strconv.Itoa(option), "nullifier", hex.EncodeToString(n))
}

func stamp(t time.Time) string { return t.UTC().Format("2006-01-02 15:04 UTC") }

func utoa(n uint64) string { return strconv.FormatUint(n, 10) }

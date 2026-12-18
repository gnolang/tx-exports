// Package world is the Warren: a persistent, shared text-and-pixel world in
// which every room is a realm that some player deployed. Players walk, talk
// and play through one entry point, Do; the world finds the room they stand
// in and, for any verb it does not handle itself, calls that room's handler
// as foreign code under the room's own authority. Rooms reach the world only
// through the kit contract (gno.land/p/nym-warren001/kit/v1): the world
// builds every kit.Ctx from its own records, checks every kit.Reply, and
// copies what it keeps.
//
// Play at /r/nym-warren001/world/v1.
package world

import (
	"chain"
	"chain/markdown"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"unicode"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nym-warren001/grammar/v1"
	"gno.land/p/nym-warren001/kit/v1"
	"gno.land/p/nym-warren001/scene/v1"
)

// docs/design-core.md §9 is the contract this package implements. (Kept
// out of the package documentation, which gnoweb shows on every action
// page a player opens, Join and Do included.)
//
// Storage and gas notes. On this VM every struct, array and heap pointer
// is an object of its own, stored with its type information: a struct in a
// slice costs about 800 bytes, an entry in an avl tree about 2 KB, a string
// in a slice about 60 bytes plus its length. Every object a transaction
// changes is serialized again. Interpreted code costs a few thousand gas per
// statement, and scanning a string byte by byte as much per byte. So the
// world keeps rooms, slugs and map cells, which only builders add, in avl
// trees; players in two hash tables of sorted slices (Player index,
// below), which cost a newcomer a few hundred bytes instead of two trees'
// 4 KB; and everything that grows with play in slices of strings or plain
// values: presence and the room log are bounded rings, progress is a
// per-player slice with an index for the room the player stands in, and
// items are values in the inventory or on the floor that holds them.
// Nothing a command does walks all the players or all the rooms.
//
// Code shape. On gno.land a transaction pays, on chain, for the code it
// loads, not only for what it runs (measured on gnodev; design-core §9.7):
//
//   - each source file whose code runs: some 70k gas for its file block;
//   - the package block, every time: each function of the package is a slot
//     in it (some 300 bytes, its signature), and a stored object of its own
//     (some 500 bytes of storage deposit, paid by the deployer, and 70k gas
//     to load when a transaction first calls it);
//   - every type the package declares, every time, with all its methods
//     (some 15k gas a method).
//
// A closure is code: it costs none of these. So everything a command runs
// (Join, Do and what they call) is in this one file, the builders' and the
// government's calls in build.gno, and what only queries run (the JSON
// reads, the pages) in reads.gno and render.gno. A helper that most
// commands call is a method (of core, turn, room or player); one that a few
// call is a function; one that a single function calls is a closure in it
// or written out where it is used. Measured on gnodev before and after:
// merging ten files into this one took 0.38M gas off a look and 0.59M off
// a move; writing thirteen seldom-called methods out where they are used
// took 0.21M off every transaction; in all, a look went from 7.48M gas to
// 6.70M, a move from 9.12M to 8.14M, a Join from 9.69M to 8.26M, and the
// deployment from 146 KB of storage to 118 KB.

// Limits the world keeps to, so that no command's cost grows without bound.
const (
	MaxInventory = 24   // items a player holds
	MaxFloor     = 32   // items on a room's floor; the oldest is burned beyond
	MaxExits     = 12   // exits per room
	LogSize      = 16   // room log ring
	JournalSize  = 64   // world journal ring of building changes (the journal, below)
	RulingsSize  = 16   // world journal ring of governance changes (the journal, below)
	FlagRing     = 32   // flags kept per room (the count goes on)
	MaxFirst     = 10   // first solvers remembered per room
	MaxTrail     = 32   // steps in a player's trail (slugs, and "" where the player was carried, not walked)
	ActiveBlocks = 1800 // a player who acted within this many blocks is "here" (some 1.75 hours at 3.5 s a block)
	MinName      = 3
	MaxName      = 16
	MaxSlug      = 24
	MaxReason    = 140 // bytes of a flag's reason
	MaxResident  = 48  // bytes of a resident's model or operator
)

// movedTo starts the refusal of a call that would change this world after
// a successor has taken over (SetSuccessor).
const movedTo = "warren: the Warren has moved to "

// defaultScene is drawn for rooms that register without one.
const defaultScene = "bg=stone;floor=wood;light=torch@2,0;light=t2:torch@9,0"

// A room is a registered realm, or the Threshold. Exits are parallel
// slices rather than a slice of structs: a struct in a slice is an object of
// its own (some 800 bytes of storage), and every look reads every exit. The
// log and the presence list are rings of strings for the same reason. An
// exit's destination is held as the room itself (to): finding a room by
// path in the rooms tree cost every move some 1.7M gas on chain, most of it
// loading the tree's package. A room that an exit leads to is then held
// twice (escaped), so the first player to walk in no longer rewrites the
// tree's path to it. (The destination's path is not kept beside it: a
// slice of paths cost some 380 bytes of storage an exit for what
// to[i].path says.)
type room struct {
	path, slug, title, blurb, scene string
	verbs                           []string
	owner                           address
	heir                            address // the account TransferRoom offered the room to, until it accepts
	describe                        DescribeFn
	handle                          VerbFn
	exits                           []string // exit names, in the order they were dug
	to                              []*room  // to[i] is the room exits[i] leads to (rooms are never removed), see above
	diggers                         []string // diggers[i] is the address that dug exits[i] (Dig)
	state                           []string // scene state, "prop=state" pairs
	listed, open                    bool
	x, y                            int
	placed                          bool
	floor                           []item   // oldest first
	log                             []string // ring of LogSize entries, see logLine
	logs                            int      // entries ever written; the next goes to log[logs%LogSize]
	here                            []string // presence ring, see arrive
	visits, uniques, solves         int64
	tips                            int64 // ugnot ever tipped (Tip); the jar holds what is unclaimed
	firstSolvers                    []string
	flaggers                        []string // addresses that have flagged the room (Flag), sorted; len is the count
	flagLog                         []string // ring of FlagRing reports, see Flag; nil until the first flag
	registered                      int64
}

// A player is one account that joined. Progress is kept per room visited
// in two aligned slices instead of a tree: an entry in a tree costs two
// nodes of about a kilobyte each, and a player visits many rooms.
type player struct {
	addr                   address
	name                   string
	at                     *room // the room they stand in (rooms are never removed); see Do
	cur                    int   // index in prog of that room
	heard                  int   // at.logs when their last command ended: what they have heard there (room.heard)
	inv                    []item
	prog                   []string   // per room visited: path + visits (4 bytes) + solved (1 byte), see Progress, below
	progFlags              [][]string // progFlags[i] are the flags in room prog[i]; may be shorter than prog
	trail                  []string   // slugs, at most MaxTrail, no two equal in a row; "" before a room reached by home (enterRoom)
	joined, last, commands int64
	solves                 int
	seen                   int64     // height of this player's presence entry
	resident               *resident // nil unless declared (DeclareResident)
}

// A resident marks a player as a declared AI agent (DeclareResident).
type resident struct {
	kind, model, operator string
	session               address // the session key the agent signs with; may be empty
	declared              int64   // height of the first declaration
}

// An item is minted by a room for a player and kept by value in the
// inventory or on the floor where it is: provenance (issuer) is stamped by
// the world at mint and travels with it, so no registry is needed, and none
// is kept (one would cost two tree nodes, about 2 KB, per item).
type item struct {
	serial           uint64
	issuer           string // package path of the room that minted it
	kind, name, note string
	noun             string // matching hint, see nounOf
}

var (
	self      string  // this realm's package path, also the Threshold's
	admin     address // the publisher; governs until a policy realm exists (govern, build.gno)
	policy    string  // path of the policy realm, "" before one is set
	spawn     string  // path of the room newcomers arrive in
	successor string  // path of the world that replaces this one, set once; then this one stands still (SetSuccessor)
	locked    bool    // set while a room's code runs
	// spawnAt is the room at spawn, held directly (set with spawn, in init
	// and SetSpawn; rooms are never removed): finding it in the rooms tree
	// cost Join and home some 1.7M gas on chain, most of it loading the
	// tree's package.
	spawnAt *room
	// escapes holds a second reference to each variable that commands or
	// Join change, which makes it an object of its own with two owners
	// (escaped): changing it then rewrites that small object alone rather
	// than the package block, which every change to a plain package
	// variable rewrites whole (some 0.8M gas on chain, measured on gnodev):
	// the lock, set and cleared around every call into room code; the item
	// counters; and the player index (index below). It is never read. One
	// array holds them all, an object of its own too, so that the package
	// block, which every transaction reads, holds one slot for them.
	escapes = [...]any{&locked, &counts, &addrPlayers, &addrKeys, &nameKeys, &nplayer}

	rooms avl.Tree // path → *room
	slugs avl.Tree // slug → path
	cells avl.Tree // "x,y" → path

	// counts are the item counters, held twice like locked (escapes), so
	// that minting or burning an item rewrites this
	// small object and not the package block: 0.8M gas less a grant. kids
	// rides here for the same reason (Player index, below), as a pointer that stays
	// nil until a shelf first splits: 32 empty slots would make every
	// grant some 2.4k gas dearer.
	counts struct {
		serials seqid.ID          // last item serial minted
		alive   int64             // items in existence
		kids    *[2 * shelves]any // the children of the player index's split roots (Player index, below)
	}
)

func init(cur realm) {
	self = cur.PkgPath()
	// During addpkg the previous realm is the publishing account.
	admin = cur.Previous().Address()
	spawn = self
	// The built-in room, the world's first spawn (§9.1). In the launch world
	// it is the crossroads at the heart of the map, its doors leading to the
	// launch rooms, but not the spawn: newcomers arrive in the commons
	// (SetSpawn), so the blurb does not say that travellers arrive here, and
	// names no room that governance could move. It is closed to builders
	// after launch, who dig from the portal hall instead. It has no code, so
	// its noticeboard and signpost are only pictures. (Its words are local:
	// a package-level constant sits in the package block, which every
	// transaction reads.)
	t := &room{
		path:  self,
		slug:  "threshold",
		title: "The Threshold",
		blurb: "A wide hall of worn stone, warm with torchlight: the crossroads at the heart of the Warren. " +
			"Its doors lead to the first rooms; builders open new ways in from the portal hall. " +
			"Type look to see where you are, 'hello to greet whoever is here, and help for everything else.",
		scene: "bg=stone;floor=stone;light=torch@2,0;light=t2:torch@9,0;prop=banner@4,0;prop=b2:banner@7,0;" +
			"prop=signpost@4,3;prop=fountain@7,3;prop=rug@5,5;prop=r2:rug@6,5;prop=plant@0,1;prop=p2:plant@11,1;" +
			"prop=noticeboard@2,2;prop=barrel@11,6;prop=crate@0,6;light=lantern@9,2",
		owner:      admin,
		listed:     true,
		open:       true,
		placed:     true,
		registered: runtime.ChainHeight(),
		log:        make([]string, 0, LogSize),
		here:       make([]string, 0, hereRing),
	}
	rooms.Set(self, t)
	spawnAt = t
	slugs.Set(t.slug, self)
	cells.Set(cellKey(0, 0), self)
	// Made at full size now, so that no builder pays for the rings.
	journal = make([]string, 0, JournalSize)
	rulings = make([]string, 0, RulingsSize)
	// Every shelf of the player index (Player index, below), empty, at deployment
	// (some 15 KB, paid once by the deployer). A Join that found its shelf
	// nil would store a new array and a new reference to it in the shelf
	// table for each of the three indexes, about 1 KB on top of its own
	// record (measured on gnodev: 3.47 KB for the first Joins, against
	// 2.52 KB), past the 3 KB budget (§9.6). Spare capacity would buy almost
	// nothing more: growing an existing array stores only the difference.
	for s := 0; s < shelves; s++ {
		addrKeys[s] = make([]string, 0)
		addrPlayers[s] = make([]*player, 0)
		nameKeys[s] = make([]string, 0)
	}
}

// roomAt returns the room at path, or nil.
func roomAt(path string) *room {
	if r, ok := rooms.Get(path).(*room); ok {
		return r
	}
	return nil
}

// findRoom resolves a path or a slug.
func findRoom(ref string) *room {
	if r := roomAt(ref); r != nil {
		return r
	}
	if path, ok := slugs.Get(ref).(string); ok {
		return roomAt(path)
	}
	return nil
}

func (r *room) exitIndex(dir string) int {
	for i, e := range r.exits {
		if e == dir {
			return i
		}
	}
	return -1
}

func (r *room) hasVerb(v string) bool {
	for _, x := range r.verbs {
		if x == v {
			return true
		}
	}
	return false
}

// reachable reports whether players may be in the room: listed, or spawn.
func (r *room) reachable() bool { return r.listed || r.path == spawn }

// core carries the world's most called helpers as methods, called through
// wd, a constant of this zero-size type (`wd.user(cur, true, false)`,
// `wd.join(xs, ", ")`); helpers that act on a turn, a room or a player
// are methods of that type instead (`t.lookLines(cur, r)`,
// `r.heard(p, n, h)`). This is for gas.
// On gno.land every package-level function is a stored object of its own,
// and a transaction loads each one it calls, ~70k gas apiece on chain;
// methods are stored with their type, and every type a package declares is
// loaded with it, ~15k gas a method on every transaction. So a helper pays
// for being a method once it runs in more than about a fifth of all
// transactions: those here run in a quarter to all of them (measured on
// gnodev, they take some 0.5M gas off a look and 1M off a move). Helpers
// that only some commands, builders or the pages use stay functions.
// A constant costs nothing to load.
type core int

const wd core = 0

// user is the gate of every user entry point (§2, §9.2). It returns the
// caller's address, which comes from cur.Previous() and nowhere else.
//
// IsUserCall is true only for a MsgCall straight from a wallet, never for a
// call made by code, so a room cannot re-enter a user entry point while its
// handler runs. Hence a user call is always the outermost frame, and a lock
// still set at that point is stale: a test's revive skips the world's
// deferred unlock when a room panics. The lock is cleared here, and written
// only when it is set, so an ordinary command does not dirty the package.
//
// master refuses a transaction signed by a session key. The caller is still
// the master account in that case (cur.Previous().Address()), so the gate
// has to ask the chain; it lives here alone so that one integration test on
// Onyx covers every master-only path (gno test cannot fake a session). Do
// lets a session key act, and asks again (turn.session) for give and drop.
//
// Every entry point but Tip refuses coins attached to the call (coins
// false): they would land at the world's address, which nothing pays out,
// so a client that sent them by mistake would lose them. Refusing aborts
// the transaction, which returns them. (unsafe.OriginSend describes coins
// that reached this realm only for a user call, so it is read after that
// check.)
func (core) user(cur realm, master, coins bool) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("warren: call directly from a wallet")
	}
	if locked {
		locked = false
	}
	if !coins && len(unsafe.OriginSend()) > 0 {
		panic("warren: this call takes no coins; only Tip does")
	}
	if master {
		if _, _, _, isSession := runtime.GetSessionInfo(); isSession {
			panic("warren: a session key cannot do this; sign with your main key")
		}
	}
	return prev.Address()
}

// mustPlayer returns the player of the account addr, which came from
// cur.Previous(), or refuses.
func (core) mustPlayer(addr address) *player {
	p := wd.playerOf(addr)
	if p == nil {
		panic("warren: join first")
	}
	return p
}

// Player indexes. Players are found by address on every command and by name
// now and then. Both indexes are hash tables of shelves shelves, each the
// root of a small B+ tree whose nodes hold at most shelfCap keys:
//
//   - by address: addrKeys[s] is sorted, and addrPlayers[s][i] is the player
//     at addrKeys[s][i];
//   - by name: nameKeys[s] is sorted, each entry name + "\x00" + address
//     ("\x00" sorts before every name byte, so a name's entry is where the
//     name itself would be).
//
// Measured on this VM, an avl insertion stores two new nodes and their heap
// items, about 2.1 KB, so two avl trees would cost a newcomer over 4 KB; and
// a lookup in a tree of n players loads about 2·log2(n) objects, each 59k
// gas on chain before its bytes. Here a newcomer adds three slice elements
// (some 300 bytes), and a lookup in a shelf of up to shelfCap entries (up
// to about a thousand players in all, when keys spread evenly) loads four
// objects: the two shelf tables and the shelf's two arrays.
//
// Why trees under the shelves: a shelf is chosen by a public hash
// (shelfOf), which anyone can aim at. Someone who joined thousands of
// accounts whose addresses they had ground to land on one shelf made every
// lookup of every player there load, and every Join there rewrite, the
// whole shelf: some 2.7k gas on chain per extra entry, +13M a command at
// 2,000. So a shelf that outgrows shelfCap splits: its root keeps only the
// bounds between its children (kids), and the children, nodes of at most
// shelfCap keys in key order, split in turn. However addresses are spread,
// a lookup loads one bounded node a level, and the levels grow with the
// base-shelfCap logarithm of the entries the shelf has held: two levels up
// to 4,096 (measured on gnodev with 600 and 2,000 entries, a lookup costs
// 1.1M to 1.3M gas more than on a shelf that is a single root), three up
// to 262,144. Every shelf an honest world fills stays a single root, laid
// out as before, so a command costs what it did. Nodes are never merged:
// Leave empties a slot and keeps the shape, so churn cannot shrink a tree
// into a costlier one.
//
// A node below a root is a []any{keys, below}: keys sorted, and below
// either its kids, a []any of nodes (kids[i] holds the keys k with
// keys[i-1] <= k < keys[i]), or, in a leaf of an address tree, its players
// (a []*player, players[i] the player at keys[i]); a name leaf has nothing
// below, its keys being the entries. A root with kids keeps its bounds
// where it kept its keys and its kids in counts.kids (world.gno: s by
// address, shelves+s by name); it has no players, and a name root's bounds
// end in a zero byte, which no entry does. A name tree's bounds are a name
// and its zero byte only (addPlayer), so no bound falls between "name\x00"
// and the entry it starts. A key that a Leave removed may stay as a bound;
// it is still a true bound. Nodes are not structs because every
// transaction loads every type the realm declares: one more would cost
// every command some 67k gas on chain.
const (
	shelves  = 16 // hash shelves of each index
	shelfCap = 64 // most keys a node of a shelf's tree holds
)

var (
	addrKeys    [shelves][]string
	addrPlayers [shelves][]*player
	nameKeys    [shelves][]string
	nplayer     int // players in the Warren
	// All four are escaped (escapes): a command that changes its player's
	// record (every Do does) rewrites the record, its shelf and the table
	// and stops there, and a Join or a Leave the tables and the count,
	// rather than also rewriting the package block (some 0.8M gas on chain).
)

// shelfOf is a cheap shelf number for key, mixing its length and its first
// and last two bytes (an interpreted loop over a 40-byte address would cost
// about 100k gas). Addresses end in a bech32 checksum, so honest ones
// spread evenly, and names spread well enough. It is public and cheap to
// aim at (an address's shelf rests on its last two characters, a name's is
// chosen outright), which the trees make harmless: see above.
func (core) shelfOf(key string) int {
	n := len(key)
	if n < 2 {
		return 0
	}
	h := int(key[0])*7 + int(key[n-1])*31 + int(key[n-2])*131 + n
	return h % shelves
}

// search returns where key is or belongs in the sorted keys.
func (core) search(keys []string, key string) int {
	lo, hi := 0, len(keys)
	for lo < hi {
		m := (lo + hi) / 2
		if keys[m] < key {
			lo = m + 1
		} else {
			hi = m
		}
	}
	return lo
}

// playerOf returns the player at addr, or nil. A shelf that is a single
// root (every shelf an honest world fills) is searched as it is, and a
// player found there costs nothing more; a root with kids has no players
// (nil, where a leaf root's are never nil), and the walk goes down to the
// leaf where addr is or belongs.
func (core) playerOf(addr address) *player {
	key := string(addr)
	s := wd.shelfOf(key)
	keys, ps := addrKeys[s], addrPlayers[s]
	i := wd.search(keys, key)
	if i < len(ps) && keys[i] == key {
		return ps[i]
	}
	if ps != nil || counts.kids == nil {
		return nil
	}
	for ks, _ := counts.kids[s].([]any); ks != nil; {
		if i < len(keys) && keys[i] == key {
			i++
		}
		n := ks[i].([]any)
		keys = n[0].([]string)
		ks, _ = n[1].([]any)
		ps, _ = n[1].([]*player)
		i = wd.search(keys, key)
	}
	if i < len(ps) && keys[i] == key {
		return ps[i]
	}
	return nil
}

// playerNamed returns the player called name, or nil. Its entry is the
// first key from name + "\x00" on.
func playerNamed(name string) *player {
	at := name + "\x00"
	s := wd.shelfOf(name)
	keys := nameKeys[s]
	if len(keys) > 0 && keys[0][len(keys[0])-1] == 0 {
		for ks := counts.kids[shelves+s].([]any); ks != nil; {
			i := wd.search(keys, at)
			if i < len(keys) && keys[i] == at {
				i++
			}
			n := ks[i].([]any)
			keys = n[0].([]string)
			ks, _ = n[1].([]any)
		}
	}
	if i := wd.search(keys, at); i < len(keys) && len(keys[i]) > len(at) && keys[i][:len(at)] == at {
		return wd.playerOf(address(keys[i][len(at):]))
	}
	return nil
}

// addPlayer files a new player under its address and its name; neither may
// be filed yet. Each root is filed into as a node of its own tree, and put
// back; one that split stays as the left child under a new root of one
// bound.
//
// fileIn puts key into the tree at root, with p, the player at key, by
// address. It goes down from the root, noting each inner node and the kid
// it took, puts key in the leaf, then goes back up that path. A node that
// outgrows shelfCap splits: its upper half moves into a new node, which
// its parent takes in with the key that bounds it from below; in a name
// tree, the name of that node's first entry and its zero byte, which every
// key on the left, an entry of another name, sorts below too. A root that
// splits is returned the same way, for addPlayer to put under a new root.
// Both halves get fresh arrays (a slice cut short keeps storing its whole
// array). fileIn is not a function of its own, which would be one more for
// every transaction to load, and it walks with loops, not by calling itself.
func addPlayer(p *player) {
	fileIn := func(root []any, key string, p *player) (string, []any) {
		var path [][]any // the inner nodes passed, root first
		var took []int   // the kid taken in each
		n := root
		for {
			kids, inner := n[1].([]any)
			if !inner {
				break
			}
			keys := n[0].([]string)
			i := wd.search(keys, key)
			if i < len(keys) && keys[i] == key {
				i++
			}
			path, took = append(path, n), append(took, i)
			n = kids[i].([]any)
		}

		keys := n[0].([]string)
		i := wd.search(keys, key)
		n[0] = insertS(keys, i, key)
		if p != nil {
			ps := append(n[1].([]*player), nil)
			copy(ps[i+1:], ps[i:])
			ps[i] = p
			n[1] = ps
		}
		keys = n[0].([]string)
		if len(keys) <= shelfCap {
			return "", nil
		}
		m := len(keys) / 2
		right := []any{wd.cloneS(keys[m:]), nil}
		n[0] = wd.cloneS(keys[:m])
		sep := keys[m]
		if p != nil {
			ps := n[1].([]*player)
			rp := make([]*player, len(ps)-m)
			copy(rp, ps[m:])
			left := make([]*player, m)
			copy(left, ps[:m])
			n[1], right[1] = left, rp
		} else {
			for j := 0; j < len(sep); j++ {
				if sep[j] == 0 {
					sep = sep[:j+1]
					break
				}
			}
		}

		for d := len(path) - 1; d >= 0; d-- {
			n, i = path[d], took[d]
			kids := n[1].([]any)
			n[0] = insertS(n[0].([]string), i, sep)
			kids = append(kids, nil)
			copy(kids[i+2:], kids[i+1:])
			kids[i+1] = right
			n[1] = kids
			keys = n[0].([]string)
			if len(keys) <= shelfCap {
				return "", nil
			}
			// An inner node: the middle key moves up, between the halves.
			m = len(keys) / 2
			r := make([]any, len(kids)-m-1)
			copy(r, kids[m+1:])
			left := make([]any, m+1)
			copy(left, kids[:m+1])
			n[0], n[1] = wd.cloneS(keys[:m]), left
			sep, right = keys[m], []any{wd.cloneS(keys[m+1:]), r}
		}
		return sep, right
	}

	key := string(p.addr)
	s := wd.shelfOf(key)
	root := []any{addrKeys[s], addrPlayers[s]}
	if len(addrPlayers[s]) != len(addrKeys[s]) {
		root[1] = counts.kids[s]
	}
	if sep, right := fileIn(root, key, p); right != nil {
		if counts.kids == nil {
			counts.kids = new([2 * shelves]any) // the first split in the world
		}
		addrKeys[s], addrPlayers[s], counts.kids[s] = []string{sep}, nil, []any{root, right}
	} else if ps, leaf := root[1].([]*player); leaf {
		addrKeys[s], addrPlayers[s] = root[0].([]string), ps
	} else if k := root[0].([]string); len(k) != len(addrKeys[s]) {
		addrKeys[s], counts.kids[s] = k, root[1] // a child split
	}

	entry := p.name + "\x00" + key
	s = wd.shelfOf(p.name)
	root = []any{nameKeys[s], nil}
	if k := nameKeys[s]; len(k) > 0 && k[0][len(k[0])-1] == 0 {
		root[1] = counts.kids[shelves+s]
	}
	if sep, right := fileIn(root, entry, nil); right != nil {
		if counts.kids == nil {
			counts.kids = new([2 * shelves]any)
		}
		nameKeys[s], counts.kids[shelves+s] = []string{sep}, []any{root, right}
	} else if root[1] == nil {
		nameKeys[s] = root[0].([]string)
	} else if k := root[0].([]string); len(k) != len(nameKeys[s]) {
		nameKeys[s], counts.kids[shelves+s] = k, root[1]
	}
	nplayer++
}

// removePlayer unfiles p (for Leave). Nodes are never merged (see above):
// a leaf may be left empty.
func removePlayer(p *player) {
	key := string(p.addr)
	s := wd.shelfOf(key)
	keys, ps := addrKeys[s], addrPlayers[s]
	var leaf []any // nil while at the root
	if len(ps) != len(keys) {
		for ks := counts.kids[s].([]any); ks != nil; {
			i := wd.search(keys, key)
			if i < len(keys) && keys[i] == key {
				i++
			}
			leaf = ks[i].([]any)
			keys = leaf[0].([]string)
			ks, _ = leaf[1].([]any)
			ps, _ = leaf[1].([]*player)
		}
	}
	if i := wd.search(keys, key); i < len(keys) && keys[i] == key {
		keys = deleteS(keys, i)
		n := len(ps) - 1
		copy(ps[i:], ps[i+1:])
		ps[n] = nil
		if leaf == nil {
			addrKeys[s], addrPlayers[s] = keys, ps[:n]
		} else {
			leaf[0], leaf[1] = keys, ps[:n]
		}
		nplayer--
	}

	at := p.name + "\x00" + key
	s = wd.shelfOf(p.name)
	keys, leaf = nameKeys[s], nil
	if len(keys) > 0 && keys[0][len(keys[0])-1] == 0 {
		for ks := counts.kids[shelves+s].([]any); ks != nil; {
			i := wd.search(keys, at)
			if i < len(keys) && keys[i] == at {
				i++
			}
			leaf = ks[i].([]any)
			keys = leaf[0].([]string)
			ks, _ = leaf[1].([]any)
		}
	}
	if i := wd.search(keys, at); i < len(keys) && keys[i] == at {
		if leaf == nil {
			nameKeys[s] = deleteS(keys, i)
		} else {
			leaf[0] = deleteS(keys, i)
		}
	}
}

// insertS returns xs with x inserted at i.
func insertS(xs []string, i int, x string) []string {
	xs = append(xs, "")
	copy(xs[i+1:], xs[i:])
	xs[i] = x
	return xs
}

// deleteS returns xs without xs[i], in place.
func deleteS(xs []string, i int) []string {
	n := len(xs) - 1
	copy(xs[i:], xs[i+1:])
	xs[n] = ""
	return xs[:n]
}

// Join makes the calling account a player called name, standing in the
// spawn room, and returns a welcome and the spawn's look. One player per
// account; names are [a-z][a-z0-9_-]{2,15}, unique and not reserved (input
// is trimmed and lowercased first). Master only.
func Join(cur realm, name string) string {
	caller := wd.user(cur, true, false)
	if successor != "" {
		panic(movedTo + successor + ": join there")
	}
	name = strings.ToLower(strings.TrimSpace(name))
	if why := nameProblem(name); why != "" {
		panic("warren: " + why)
	}
	if q := wd.playerOf(caller); q != nil {
		panic("warren: this account has already joined, as " + q.name)
	}
	if playerNamed(name) != nil {
		panic("warren: the name " + name + " is taken")
	}
	h := runtime.ChainHeight()
	p := &player{addr: caller, name: name, joined: h, last: h}
	addPlayer(p)
	wd.event("Join", "name", name)

	_, _, _, isSession := runtime.GetSessionInfo()
	t := &turn{p: p, cmd: grammar.Cmd{Verb: "look", Raw: "look"}, h: h, session: isSession}
	sp := spawnAt
	t.r = sp
	t.enterRoom(sp, nil)
	t.say("Welcome to the Warren, " + name + "!")
	t.say(t.arrivalLines(cur, sp)...)
	p.heard = sp.logs
	return wd.join(t.out, "\n")
}

// A turn is one command being carried out. It lives only for the call.
type turn struct {
	p       *player
	r       *room // the room the player stands in
	cmd     grammar.Cmd
	h       int64
	session bool
	out     []string
}

func (t *turn) say(lines ...string) { t.out = append(t.out, lines...) }

// Do carries out one command for the calling player and returns what they
// see: first what others in the room said and did since the player's last
// command, then the command's own output. A session key may sign it, but
// give and drop need the main key.
func Do(cur realm, command string) string {
	caller := wd.user(cur, false, false)
	if successor != "" {
		// This world stands still once a successor has taken over
		// (SetSuccessor): every command gets where to go, and changes
		// nothing.
		return "The Warren has moved to " + successor + ": play on there. This world keeps its pages and records, and takes no more commands."
	}
	p := wd.mustPlayer(caller)
	_, _, _, isSession := runtime.GetSessionInfo()
	cmd := grammar.Parse(command)
	if cmd.Verb == "" {
		return "Type a command: look, n/s/e/w to walk, 'hello to talk, or help."
	}
	h := runtime.ChainHeight()
	p.last = h
	p.commands++
	t := &turn{p: p, cmd: cmd, h: h, session: isSession}

	// The player holds their room itself, not its path: finding it by path
	// in the rooms tree would cost every command some 1.5M gas on chain,
	// most of it loading the tree's package.
	r := p.at
	if r == nil || !r.reachable() {
		sp := spawnAt
		t.say("The way you came has closed behind you. You find yourself in " + sp.title + ".")
		if r != nil {
			r.depart(p)
			// Carried, not walked: the journey map lifts its pen here.
			if len(p.trail) == 0 {
				p.trail = []string{r.slug}
			}
			p.trail = append(p.trail, "")
		}
		t.r = sp
		t.enterRoom(sp, r)
	} else {
		t.r = r
		// Presence is renewed when it has grown old (refreshBlocks).
		if h-p.seen >= refreshBlocks {
			r.arrive(p, h)
		}
		if r.logs != p.heard {
			t.say(r.heard(p, p.heard, h)...)
		}
	}
	t.dispatch(cur)
	if p.heard != t.r.logs {
		p.heard = t.r.logs
	}
	return wd.join(t.out, "\n")
}

// dispatch routes a command to a built-in or to the room (§9.3 step 4).
// The built-ins are written out here, case by case, rather than called:
// each function of the package is a stored object that a transaction pays
// some 70k gas to load, and its signature makes the package block, which
// every transaction reads, some 300 bytes longer.
func (t *turn) dispatch(cur realm) {
	args := t.cmd.Args
	p, r := t.p, t.r
	// issuerTitle is the title of the room that minted an item, or its
	// path if that room is gone. An unlisted room's own words are withheld
	// everywhere the world shows them (its slug stands in), so that
	// unlisting takes a room's text off every page and every command's
	// output.
	issuerTitle := func(path string) string {
		if r := roomAt(path); r != nil {
			if r.reachable() {
				return r.title
			}
			return r.slug + " (unlisted)"
		}
		return path
	}
	// ask hands the command to the room's handler, if the room has one and
	// is listed, and reports whether it did.
	ask := func(verb string, args []string) bool {
		if r.handle == nil || !r.listed {
			return false
		}
		t.callRoom(cur, r, verb, args)
		return true
	}
	switch verb := t.cmd.Verb; verb {
	case "look", "examine":
		if verb == "look" {
			if len(args) == 0 {
				t.say(t.lookLines(cur, r)...)
				return
			}
			// "look at lectern" reads as "examine lectern".
			if args[0] == "at" {
				args = args[1:]
			}
			// "look around" is a look, not an examine.
			if len(args) == 1 && (args[0] == "around" || args[0] == "here" || args[0] == "room") {
				t.say(t.lookLines(cur, r)...)
				return
			}
		}
		// examine: the world describes an item in reach the command names;
		// anything else is the room's to describe.
		if len(args) == 0 {
			t.say("Examine what?")
			return
		}
		reach := append(append([]item{}, p.inv...), r.floor...)
		hits := wd.mentioned(args, reach)
		if len(hits) == 0 {
			if !ask("examine", args) {
				t.say("You see nothing special.")
			}
			return
		}
		at, which := pick(args, reach, hits)
		if at < 0 {
			t.say(which)
			return
		}
		it := reach[at]
		line := it.name + " — " + it.kind + " #" + strconv.FormatUint(it.serial, 10) +
			", made by " + issuerTitle(it.issuer) + " (" + it.issuer + ")."
		if it.note != "" {
			line += " " + it.note
		}
		t.say(line)
	case "go":
		switch {
		case len(args) == 0:
			t.say("Go where?")
		case r.hasVerb("go") && ask("go", args):
		case r.exitIndex(args[0]) < 0:
			t.say("You can't go that way.")
		default:
			t.travel(cur, r.exitIndex(args[0]))
		}
	case "say", "emote":
		text := oneLine(t.cmd.Text)
		switch {
		case text == "" && verb == "say":
			t.say("Say what?")
		case text == "":
			t.say("Emote what?")
		case verb == "say":
			r.logLine(t.h, p, logSay, text)
			wd.event("Say", "room", r.path, "name", p.name, "text", text)
			t.say("You say: " + text)
		default:
			r.logLine(t.h, p, logEmote, text)
			wd.event("Emote", "room", r.path, "name", p.name, "text", text)
			t.say(sentence(p.name + " " + text))
		}
	case "who":
		// Who is here with the player, and how many players there are.
		labels, others, more := r.present(t.h, p.name, maxHere)
		if len(labels) == 0 {
			t.say("Here: just you.")
		} else {
			t.say("Here: you, " + wd.people(labels, others, more) + ".")
		}
		t.say(plural(nplayer, "player", "players") + " in the Warren.")
	case "inventory":
		inv := p.inv
		if len(inv) == 0 {
			t.say("You carry nothing.")
			return
		}
		titles := map[string]string{}
		parts := make([]string, len(inv))
		for i, it := range inv {
			title, ok := titles[it.issuer]
			if !ok {
				title = issuerTitle(it.issuer)
				titles[it.issuer] = title
			}
			parts[i] = it.name + " (" + it.kind + ", from " + title + ")"
		}
		t.say("You carry: " + wd.join(parts, ", ") + ".")
	case "take":
		// The world picks up a floor item the command names. "take coin
		// from chest", and anything that names no floor item, are the
		// room's.
		if len(args) == 0 {
			t.say("Take what?")
			return
		}
		var hits []int
		if !hasS(args, "from") {
			hits = wd.mentioned(args, r.floor)
		}
		if len(hits) == 0 {
			if !ask("take", args) {
				t.say("You don't see that here.")
			}
			return
		}
		at, which := pick(args, r.floor, hits)
		if at < 0 {
			t.say(which)
			return
		}
		if len(p.inv) >= MaxInventory {
			t.say("Your hands are full.")
			return
		}
		it := r.floor[at]
		r.floor = removeAt(r.floor, at)
		p.inv = append(p.inv, it)
		t.say("You take the " + it.name + ".")
	case "drop", "give":
		// Master only: anyone in the room may take what lies on the floor,
		// so a session key that could drop could give away what the
		// account holds after all, and one that could give would give it
		// away outright.
		if t.session {
			panic("warren: a session key cannot do this; sign with your main key")
		}
		what, to := args, -1
		if verb == "give" {
			// "give brass key to bob" hands a held item to a player
			// standing in the same room.
			for i, a := range args {
				if a == "to" {
					to = i
				}
			}
			if to <= 0 || to != len(args)-2 {
				t.say("Give what to whom? Try: give <thing> to <player>.")
				return
			}
			what = args[:to]
		} else if len(args) == 0 {
			t.say("Drop what?")
			return
		}
		hits := wd.mentioned(what, p.inv)
		if len(hits) == 0 {
			t.say("You don't have that.")
			return
		}
		at, which := pick(what, p.inv, hits)
		if at < 0 {
			t.say(which)
			return
		}
		it := p.inv[at]
		if verb == "drop" {
			p.inv = removeAt(p.inv, at)
			toFloor(r, it)
			t.say("You drop the " + it.name + ".")
			return
		}
		name := args[to+1]
		q := playerNamed(name)
		if q == nil || q.at != r {
			t.say("There is nobody called " + name + " here.")
			return
		}
		if q == p {
			t.say("You already have it.")
			return
		}
		if len(q.inv) >= MaxInventory {
			t.say(q.name + "'s hands are full.")
			return
		}
		p.inv = removeAt(p.inv, at)
		q.inv = append(q.inv, it)
		// Into the room's log, as an emote: the recipient (and anyone else
		// here) hears it before the output of their next command, as with
		// say.
		r.logLine(t.h, p, logEmote, "gives the "+it.name+" to "+q.name)
		t.say("You give the " + it.name + " to " + q.name + ".")
	case "home":
		// Back to the spawn, where newcomers arrive, from wherever.
		sp := spawnAt
		if r == sp {
			t.say(t.lookLines(cur, sp)...)
			return
		}
		r.depart(p)
		t.r = sp
		// Not walked: the journey map lifts its pen here.
		if len(p.trail) == 0 {
			p.trail = []string{r.slug}
		}
		p.trail = append(p.trail, "")
		t.enterRoom(sp, r)
		t.say(t.arrivalLines(cur, sp)...)
	case "help":
		// The world's commands, a line for each kind, then the room's own
		// verbs (those it declared that are not the world's), when it has
		// a handler to answer them.
		t.say("Move: n, s, e, w, ne, nw, se, sw, u, d, in, out (or go <exit>); home takes you back to where newcomers arrive.",
			"Look: look, examine <thing>, inventory (or i), who.",
			"Talk: 'words to speak, :action to emote (or say <words>, emote <action>).",
			"Things: take <thing>, drop <thing>, give <thing> to <player>.",
			"World: @exits (where each exit leads), @source (this room's code), @whoami.")
		if r.handle == nil || !r.listed {
			return
		}
		var own []string
		for _, v := range r.verbs {
			if !grammar.Builtin(v) {
				own = append(own, v)
			}
		}
		if len(own) > 0 {
			t.say("This room: " + wd.join(own, ", ") + ".")
		}
	case "@source":
		// Where to read the room's code on gnoweb, for the chains Warren
		// knows.
		link := r.path + "$source"
		switch runtime.ChainID() {
		case "onyx-1":
			link = "https://onyx.testnets.gno.land" + strings.TrimPrefix(link, "gno.land")
		case "gnoland-1":
			link = "https://gno.land" + strings.TrimPrefix(link, "gno.land")
		}
		t.say("This room is " + r.path + " — read its code at " + link)
	case "@exits":
		if len(r.exits) == 0 {
			t.say("There are no exits.")
			return
		}
		for i, e := range r.exits {
			if d := r.to[i]; d.reachable() {
				t.say(e + " → " + d.title + " (" + d.slug + ")")
			} else {
				t.say(e + " → " + d.slug + " (unlisted), closed")
			}
		}
	case "@whoami":
		t.say("You are " + p.name + " (" + p.addr.String() + "), in " + r.title + ".")
		if t.session {
			t.say("This command was signed with a session key.")
		} else {
			t.say("This command was signed with your main key.")
		}
		if p.resident != nil {
			t.say("You are a declared AI resident (" + p.resident.kind + ").")
		}
	default:
		// The @-commands are always the world's.
		if strings.HasPrefix(verb, "@") || !ask(verb, args) {
			t.say(unknownVerb(t, verb))
		}
	}
}

// unknownVerb answers a verb that neither the world nor the room knows: in
// a room without a handler, or when the room's handler answers with
// kit.Unknown (callRoom), and an @-command that is not the world's (dispatch).
// When the verb is one edit from a word that works
// here (a byte inserted, deleted or replaced, or two neighbouring bytes
// swapped), it says which: the room's own verbs first ("red" is the
// library's read), then the built-ins, then the ways out, which go takes
// (`"nroth" is not a command here. Did you mean go north?`).
//
// Only this answer pays for the guess: a few comparisons a word, no table
// and one call (len), some 15k gas a word on chain (an unknown verb at the
// Threshold, 14 words, costs 0.3M more than the plain answer did); words
// whose length is more than a byte off are skipped unread, and there are
// at most kit.MaxVerbs + 12 + MaxExits words. nearest is a closure rather
// than a function of its own, here or in grammar: each function makes the
// package block, which every transaction reads, some 200 bytes longer.
func unknownVerb(t *turn, verb string) string {
	// nearest returns w itself if it is one of words, or else the first
	// word one edit from w, or else "". Past their common start, the first
	// byte that differs must be replaced, swapped with the next, deleted
	// or inserted, and the rest then be equal.
	nearest := func(w string, words []string) string {
		n, best := len(w), ""
		for _, c := range words {
			if c == w {
				return c
			}
			if best != "" || c == "" {
				continue
			}
			d := len(c) - n // +1: c has a byte more, -1: a byte less
			if d < -1 || d > 1 {
				continue
			}
			k := n // the common start is at most the shorter word
			if d < 0 {
				k = n - 1
			}
			i := 0
			for i < k && w[i] == c[i] {
				i++
			}
			if (d == 0 && (w[i+1:] == c[i+1:] || (i+1 < n && w[i] == c[i+1] && w[i+1] == c[i] && w[i+2:] == c[i+2:]))) ||
				(d > 0 && w[i:] == c[i+1:]) || (d < 0 && w[i+1:] == c[i:]) {
				best = c
			}
		}
		return best
	}
	if verb != "" && verb[0] == '@' {
		// From dispatch: the world's own @-commands.
		if near := nearest(verb, []string{"@exits", "@source", "@whoami"}); near != "" {
			return "Unknown command " + verb + ". Did you mean " + near + "?"
		}
		return "Unknown command " + verb + ". Try help."
	}
	r := t.r
	near := ""
	if r.handle != nil && r.listed {
		near = nearest(verb, r.verbs)
	}
	if near == "" {
		near = nearest(verb, []string{"look", "go", "say", "emote", "who", "inventory", "examine", "take", "drop", "give", "home", "help"})
	}
	if near == "" {
		if near = nearest(verb, r.exits); near != "" {
			near = "go " + near
		}
	}
	if near != "" {
		return quote(verb) + " is not a command here. Did you mean " + near + "?"
	}
	return quote(verb) + " is not a command here. Type help to see what you can do."
}

// travel moves the player through exit i of the room they stand in.
func (t *turn) travel(cur realm, i int) {
	from := t.r
	dest := from.to[i]
	if dest == nil || !dest.reachable() {
		t.say("That way is closed.")
		return
	}
	from.depart(t.p)
	t.r = dest
	t.enterRoom(dest, from)
	t.say(t.arrivalLines(cur, dest)...)
}

// enterRoom records the player's arrival in r (§9.3 step 7): presence, the
// player's visits and trail, the room's visits and uniques. The caller has
// already taken the player out of the room they left (from, nil when they
// were nowhere: a new player), and, when the player did not walk from
// there (home, or the world moving them out of a room that closed), ended
// the trail with an empty step, where a journey map lifts its pen instead
// of drawing a line across the map.
func (t *turn) enterRoom(r *room, from *room) {
	p := t.p
	p.at = r
	r.arrive(p, t.h)
	i := p.progIndex(r.path)
	if i < 0 {
		i = p.addProg(r.path)
	}
	// A unique visitor is counted on the first visit, not when the record
	// is made (see Progress, below).
	v := p.visitsAt(i)
	if v == 0 {
		r.uniques++
	}
	p.cur = i
	p.setProg(i, v+1, p.marksAt(i))
	r.visits++
	// The trail starts with the first move, so that joining writes no trail.
	if from != nil {
		if len(p.trail) == 0 {
			p.trail = []string{from.slug}
		}
		if n := len(p.trail); p.trail[n-1] != r.slug {
			if n >= MaxTrail {
				p.trail = append(wd.cloneS(p.trail[n-MaxTrail+1:]), r.slug)
			} else {
				p.trail = append(p.trail, r.slug)
			}
		}
	}
	fromPath := ""
	if from != nil {
		fromPath = from.path
	}
	wd.event("Enter", "room", r.path, "name", p.name, "from", fromPath)
}

// Log entries are strings: heightKey(h), a kind byte (logSay, logEmote,
// logSolved, logEcho), 1 for a declared AI resident, the length of the name
// in one byte, the name, and the text. Slicing decodes them without
// scanning.
//
// An echo (kit.Reply.Echo) is the room's words, not the player's: the name
// is that of the player whose command made the room say them, so that they
// do not hear their own echo back (as with what they say), and every
// reader shows the text as the room's, never under that name (heard,
// RoomJSON, Render); its agent byte means nothing.
const (
	logSay    = 's'
	logEmote  = 'e'
	logSolved = 'v'
	logEcho   = 'r'
)

// logLine writes one entry into a room's log ring.
func (r *room) logLine(h int64, p *player, kind byte, text string) {
	agent := byte(0)
	if p.resident != nil {
		agent = 1
	}
	e := wd.heightKey(h) + string([]byte{kind, agent, byte(len(p.name))}) + p.name + text
	if len(r.log) < LogSize {
		r.log = append(r.log, e)
	} else {
		r.log[r.logs%LogSize] = e
	}
	r.logs++
}

// maxHere is how many other players a look names before "and N others".
const maxHere = 8

// lookLines is what a player sees of r (§9.3 output formats):
//
//	== Dusty Study ==
//	A cramped study. Dust motes drift in a beam of light.
//	<describe lines, if any>
//	Exits: north, down
//	You see: brass key, old map.
//	Here: alice, bob [AI].
func (t *turn) lookLines(cur realm, r *room) []string {
	lines := []string{"== " + r.title + " =="}
	if r.blurb != "" {
		lines = append(lines, r.blurb)
	}
	if r.describe != nil && r.listed {
		// The room's describe func (§9.3 step 7) runs as foreign code
		// (§9.4) under the lock, which is held for exactly the duration of
		// the call: a panic inside aborts the transaction, and the next
		// user call clears it (see user). Its text is kept as at most
		// kit.MaxLines clean lines.
		locked = true
		s := r.describe(cross(cur), t.newCtx(r, "look", nil, nil))
		locked = false
		if len(s) > kit.MaxDescribe {
			panic("warren: room " + r.slug + ": describe returned more than " + strconv.Itoa(kit.MaxDescribe) + " bytes")
		}
		if wd.plain(s, kit.MaxLineLen) {
			// One clean line: nothing to split.
			lines = append(lines, s)
		} else {
			n := 0
			for _, l := range strings.Split(s, "\n") {
				if l = clean(l, kit.MaxLineLen); l != "" && n < kit.MaxLines {
					lines = append(lines, l)
					n++
				}
			}
		}
	}
	if len(r.exits) == 0 {
		lines = append(lines, "Exits: none")
	} else {
		lines = append(lines, "Exits: "+wd.join(r.exits, ", "))
	}
	if len(r.floor) > 0 {
		names := make([]string, len(r.floor))
		for i, it := range r.floor {
			names[i] = it.name
		}
		lines = append(lines, "You see: "+wd.join(names, ", ")+".")
	}
	// The other active players: "Here: alice, bob [AI]." with at most
	// maxHere names and "and N others".
	if labels, others, more := r.present(t.h, t.p.name, maxHere); len(labels) > 0 {
		lines = append(lines, "Here: "+wd.people(labels, others, more)+".")
	}
	return lines
}

// people formats labels and a count of the rest; more marks a count that
// is only a lower bound (the presence ring is full of active players).
func (core) people(labels []string, others int, more bool) string {
	names := make([]string, len(labels))
	for i, l := range labels {
		// A label is "bob", or "+bob" for a declared AI: "bob [AI]".
		if len(l) > 0 && l[0] == '+' {
			l = l[1:] + " [AI]"
		}
		names[i] = l
	}
	s := wd.join(names, ", ")
	switch {
	case more:
		s += " and " + strconv.Itoa(others) + " or more others"
	case others > 0:
		s += " and " + plural(others, "other", "others")
	}
	return s
}

// mentioned returns the indices of the items in its that args mention, by
// grammar.Mentions, in order. The noun hint (nounOf) skips the items that
// cannot be mentioned without calling Mentions, which costs about 100k gas
// for an item it rejects.
func (core) mentioned(args []string, its []item) []int {
	var hits []int
	for i, it := range its {
		if it.noun != "" && !hasS(args, it.noun) && !hasS(args, it.kind) {
			continue
		}
		if grammar.Mentions(args, it.name, it.kind) {
			hits = append(hits, i)
		}
	}
	return hits
}

// pick chooses among the items of its that a command mentions (hits, in
// order, at least one): it returns the index in its of the item to use, or
// -1 and a question to ask instead.
//
// Items are told apart only by what a command can say about them: the
// words of the name as the parser reads them (readName) and the kind. Two
// items that read the same are the same to pick from, and the first will
// do; otherwise a room could make a player's own item unusable by handing
// out lookalikes ("Silver Feather", "silver feather!"), since no command
// could ever choose between them. A command that says exactly an item's
// name, else exactly its kind, else its name and then its kind, narrows the
// choice to the items it says that of. So every item stays within reach:
// the one whose name-and-kind is longest can always be named alone, and,
// once dropped, the next can.
func pick(args []string, its []item, hits []int) (int, string) {
	first := its[hits[0]]
	same := true
	for _, i := range hits[1:] {
		if its[i].name != first.name || its[i].kind != first.kind {
			same = false
			break
		}
	}
	if same {
		return hits[0], ""
	}
	if len(args) > 1 && args[0] == "my" {
		args = args[1:]
	}
	said := wd.join(args, " ")
	names := make([]string, len(hits))
	for j, i := range hits {
		names[j] = readName(its[i].name)
	}
	var sel []int // positions in hits
	for tier := 0; tier < 3 && len(sel) == 0; tier++ {
		for j, i := range hits {
			k := its[i].kind
			if (tier == 0 && names[j] == said) || (tier == 1 && k == said) ||
				(tier == 2 && strings.TrimPrefix(names[j]+" "+k, " ") == said) {
				sel = append(sel, j)
			}
		}
	}
	if len(sel) == 0 {
		for j := range hits {
			sel = append(sel, j)
		}
	}
	// One option per way of reading: name and kind.
	var opts []int
	for _, j := range sel {
		dup := false
		for _, o := range opts {
			if names[o] == names[j] && its[hits[o]].kind == its[hits[j]].kind {
				dup = true
				break
			}
		}
		if !dup {
			opts = append(opts, j)
		}
	}
	if len(opts) == 1 {
		return hits[opts[0]], ""
	}
	// Options whose names read the same are told apart by kind.
	labels := make([]string, len(opts))
	for x, j := range opts {
		it := its[hits[j]]
		labels[x] = it.name
		for _, o := range opts {
			if o != j && names[o] == names[j] {
				labels[x] += " (" + it.kind + ")"
				break
			}
		}
	}
	last := len(labels) - 1
	return -1, "Which do you mean: the " + wd.join(labels[:last], ", the ") + " or the " + labels[last] + "?"
}

// removeAt returns its without its[i], in a fresh slice.
func removeAt(its []item, i int) []item {
	out := make([]item, 0, len(its)-1)
	out = append(out, its[:i]...)
	return append(out, its[i+1:]...)
}

// toFloor lays an item on r's floor, burning the oldest when it is full.
func toFloor(r *room, it item) {
	if len(r.floor) >= MaxFloor {
		r.floor = removeAt(r.floor, 0)
		counts.alive--
	}
	r.floor = append(r.floor, it)
}

// newCtx builds the kit.Ctx for a call into r, the room the player stands
// in. Every slice in it is a fresh copy: the room may keep or scribble on
// what it is given, and none of it is the world's.
func (t *turn) newCtx(r *room, verb string, args []string, named []kit.ItemRef) kit.Ctx {
	p := t.p
	ctx := kit.Ctx{
		World:   self,
		Room:    r.path,
		Actor:   p.addr,
		Name:    p.name,
		Verb:    verb,
		Args:    wd.cloneS(args),
		Raw:     t.cmd.Raw,
		Scene:   wd.cloneS(r.state),
		Exits:   wd.cloneS(r.exits),
		Height:  t.h,
		Agent:   p.resident != nil,
		Session: t.session,
	}
	if len(p.inv) > 0 {
		ctx.Held = make([]kit.ItemRef, len(p.inv))
		for i, it := range p.inv {
			ctx.Held[i] = kit.ItemRef{Serial: it.serial, Issuer: it.issuer, Kind: it.kind, Name: it.name}
		}
	}
	if len(named) > 0 {
		ctx.Items = make([]kit.ItemRef, len(named))
		copy(ctx.Items, named)
	}
	if i := p.progIndex(r.path); i >= 0 {
		ctx.Flags = wd.cloneS(p.flagsAt(i))
		ctx.Visits = p.visitsAt(i)
	}
	return ctx
}

// callRoom hands a command to r's handler and applies its reply (§9.3
// steps 5-7).
func (t *turn) callRoom(cur realm, r *room, verb string, args []string) {
	p := t.p
	var named []kit.ItemRef
	if len(args) > 0 {
		for _, i := range wd.mentioned(args, p.inv) {
			it := p.inv[i]
			named = append(named, kit.ItemRef{Serial: it.serial, Issuer: it.issuer, Kind: it.kind, Name: it.name})
		}
	}
	// Under the lock, as in describe.
	locked = true
	rep := r.handle(cross(cur), t.newCtx(r, verb, args, named))
	locked = false

	// Judge the reply against the world's own records, never against the
	// ctx the room was handed. Everything is checked before anything is
	// applied.
	if why := kit.Validate(rep, kit.Ctx{Exits: r.exits, Items: named}); why != "" {
		panic("warren: room " + r.slug + ": " + why)
	}
	for _, g := range rep.Grants {
		// The parser drops articles from every command, so an item of
		// kind "a", "an" or "the" could only ever be named by its noun,
		// and one called "the" by nothing at all: it could never be
		// dropped, given or examined, and would fill a slot for good.
		if g.Kind == "a" || g.Kind == "an" || g.Kind == "the" {
			panic("warren: room " + r.slug + ": bad item kind " + quote(g.Kind))
		}
	}
	for _, s := range rep.Scene {
		prop, state, _ := strings.Cut(s, "=")
		if !scene.ValidState(r.scene, prop, state) {
			panic("warren: room " + r.slug + ": bad scene state " + quote(s))
		}
	}
	at := p.progIndex(r.path)
	var flags []string
	if len(rep.Flags) > 0 {
		if at >= 0 {
			flags = p.flagsAt(at)
		}
		flags = merge(flags, rep.Flags)
		if len(flags) > kit.MaxFlags {
			panic("warren: room " + r.slug + ": more than " + strconv.Itoa(kit.MaxFlags) + " flags for one player")
		}
	}

	// kit.Unknown's "You can't <verb> here." is a room saying it has no
	// answer; the world gives its own instead, the one a room without a
	// handler gives, so that "I don't follow" sounds the same everywhere.
	lines := rep.Lines
	if len(rep.Lines) == 1 && rep.Lines[0] == "You can't "+verb+" here." &&
		len(rep.Echoes) == 0 && rep.Move == "" && len(rep.Grants) == 0 && len(rep.Takes) == 0 &&
		len(rep.Flags) == 0 && len(rep.Scene) == 0 && !rep.Solved {
		// What the world says for its own verbs, or for a verb nobody
		// knows, or, for a verb the room declared, that its object is wrong
		// or missing. (The steps below are written out here rather than
		// called: each function of the package is a stored object that a
		// transaction pays some 70k gas to load, and its signature makes
		// the package block, which every transaction reads, longer.)
		l := ""
		switch {
		case verb == "go":
			l = "You can't go that way."
		case verb == "examine":
			l = "You see nothing special."
		case verb == "take":
			l = "You don't see that here."
			if hits := wd.mentioned(args, p.inv); len(hits) > 0 {
				l = "You already have the " + p.inv[hits[0]].name + "."
			}
		case !r.hasVerb(verb):
			l = unknownVerb(t, verb)
		case len(args) > 0:
			l = "You can't " + verb + " that here."
		case verb[0] >= 'a' && verb[0] <= 'z':
			l = string(verb[0]-'a'+'A') + verb[1:] + " what?"
		default:
			l = verb + " what?"
		}
		lines = []string{l}
	}

	// Apply (§9.3 step 6): lines, echoes, takes, grants, flags, scene,
	// solved, move.
	//
	// replyLine cleans one line of a room's reply (or an echo, which is
	// then cut shorter). A line break inside it becomes a space, as in a
	// blurb, rather than vanishing between two words (kit.Clean deletes
	// control characters); a reply is never split into more lines than it
	// has.
	replyLine := func(l string) string {
		if wd.plain(l, kit.MaxLineLen) || tidy(l, kit.MaxLineLen) {
			return l
		}
		return clean(strings.ReplaceAll(l, "\n", " "), kit.MaxLineLen)
	}
	for _, l := range lines {
		if l = replyLine(l); l != "" {
			t.say(l)
		}
	}
	// Echoes go into the room's log, for the others here to hear before
	// their next command (room.heard), as the room's words. The ring bounds
	// what they cost the player who acted: kit.MaxEchoes entries of at most
	// kit.MaxEchoLen bytes, overwriting the oldest.
	for _, e := range rep.Echoes {
		if e = replyLine(e); len(e) > kit.MaxEchoLen {
			e = clean(e, kit.MaxEchoLen)
		}
		if e != "" {
			r.logLine(t.h, p, logEcho, e)
		}
	}
	// Takes destroy items the player holds.
	for _, serial := range rep.Takes {
		for i, it := range p.inv {
			if it.serial == serial {
				p.inv = removeAt(p.inv, i)
				counts.alive--
				break
			}
		}
	}
	// Grants mint new items for the player, issued by r. The room announces
	// its own rewards; the world speaks only when the item cannot be
	// carried.
	for _, g := range rep.Grants {
		id := counts.serials.Next()
		// kit.Validate has checked that name and note are clean; on one
		// line too (oneLine), since both are printed in commands' output.
		name := oneLine(g.Name)
		it := item{serial: uint64(id), issuer: r.path, kind: g.Kind, name: name, note: oneLine(g.Note), noun: nounOf(name)}
		counts.alive++
		if len(p.inv) >= MaxInventory {
			toFloor(t.r, it)
			t.say("Your hands are full: the " + it.name + " falls to the floor.")
		} else {
			p.inv = append(p.inv, it)
		}
		wd.event("Grant", "room", r.path, "name", p.name, "serial", strconv.FormatUint(it.serial, 10), "kind", it.kind, "item", it.name)
	}
	if len(rep.Flags) > 0 || rep.Solved {
		if at < 0 {
			// Only possible for a player moved here by the world itself.
			at = p.addProg(r.path)
		}
	}
	if len(rep.Flags) > 0 {
		// The player's flags in this room; progFlags grows only for some.
		if at >= len(p.progFlags) && len(flags) > 0 {
			grown := make([][]string, at+1)
			copy(grown, p.progFlags)
			p.progFlags = grown
		}
		if at < len(p.progFlags) {
			p.progFlags[at] = flags
		}
	}
	if len(rep.Scene) > 0 {
		r.state = merge(r.state, rep.Scene)
	}
	// The first time the player solves r.
	if rep.Solved && p.marksAt(at)&markSolved == 0 {
		p.setProg(at, p.visitsAt(at), p.marksAt(at)|markSolved)
		p.solves++
		r.solves++
		// The solved mark is the player's, and Leave deletes the player, so
		// an account that leaves and joins again can solve again: the list
		// names each name once, or one account could fill it alone.
		if len(r.firstSolvers) < MaxFirst && !hasS(r.firstSolvers, p.name) {
			r.firstSolvers = append(r.firstSolvers, p.name)
		}
		r.logLine(t.h, p, logSolved, "")
		wd.event("Solved", "room", r.path, "name", p.name)
	}
	if rep.Move != "" {
		t.travel(cur, r.exitIndex(rep.Move))
	}
}

// merge applies "key=value" changes to kvs, in a fresh slice: a change
// replaces the pair with its key, and "key=" removes it.
func merge(kvs, changes []string) []string {
	out := wd.cloneS(kvs)
	for _, ch := range changes {
		k, v, _ := strings.Cut(ch, "=")
		kept := make([]string, 0, len(out)+1)
		for _, kv := range out {
			if kk, _, _ := strings.Cut(kv, "="); kk != k {
				kept = append(kept, kv)
			}
		}
		if v != "" {
			kept = append(kept, k+"="+v)
		}
		out = kept
	}
	return out
}

// Hearing. What players say and do goes into the room's log (logLine), and
// a command's output is the only thing a player sees, so the world tells
// each player what the others in their room said and did since that
// player's last command, before the command's own output; and someone who
// walks into a room hears its last few lines after its look, under
// "Earlier here:", so that a line said an hour ago does not read as said
// now. Without this, two players in one room never saw each other speak.
//
// A player keeps one number for it, heard: how many entries the log of the
// room they stand in held when their last command ended. A command reads
// the log only when that room's count has moved past it, so a quiet room
// costs nothing to listen to.

// maxHeard is how many lines a command repeats from the log at most: the
// newest. RoomJSON and the ghost page show the whole log.
const maxHeard = 4

// echoMark starts every line a room's echo (kit.Reply.Echo) puts in front
// of the others in the room: what players say and do starts with their
// name, and none of the world's own lines starts with it.
const echoMark = "» "

// heard formats what players other than p said and did in r, and what the
// room echoed when they acted (not p's own echoes, as not p's words): the
// log entries numbered from on (r.logs counts them all), at most maxHeard
// of the newest, oldest first, and none older than ActiveBlocks before h.
func (r *room) heard(p *player, from int, h int64) []string {
	if from >= r.logs {
		return nil // nothing new: the common case, kept cheap
	}
	if old := r.logs - len(r.log); from < old {
		from = old // fallen out of the ring
	}
	since := wd.heightKey(h - ActiveBlocks)
	var rev []string
	for i := r.logs - 1; i >= from && len(rev) < maxHeard; i-- {
		e := r.log[i%LogSize]
		if e[:8] < since {
			break
		}
		end := 11 + int(e[10])
		name, text := e[11:end], e[end:]
		if name == p.name {
			continue
		}
		if e[9] == 1 {
			name += " [AI]"
		}
		switch e[8] {
		case logEcho:
			// The room's words: marked as such, and under no name, so
			// that a room cannot pass them off as a player's or the
			// world's (no line of either starts with the mark).
			rev = append(rev, echoMark+text)
		case logEmote:
			rev = append(rev, sentence(name+" "+text))
		case logSolved:
			// The room by name: a player hears it on their next command,
			// which may be in another room.
			rev = append(rev, name+" solved "+r.title+".")
		default:
			rev = append(rev, name+" says: "+text)
		}
	}
	out := make([]string, len(rev))
	for i, l := range rev {
		out[len(rev)-1-i] = l
	}
	return out
}

// arrivalLines is what a player who has just walked into r sees: its look,
// then its last few lines of talk, marked as past.
func (t *turn) arrivalLines(cur realm, r *room) []string {
	lines := t.lookLines(cur, r)
	if lately := r.heard(t.p, 0, t.h); len(lately) > 0 {
		lines = append(append(lines, "Earlier here:"), lately...)
	}
	return lines
}

// Presence. Each room keeps the players who most recently arrived or acted
// in it, at most hereRing of them, oldest first, as strings: heightKey(seen)
// followed by the player's label (see label). A look reads it from the
// newest end and stops at the first entry older than ActiveBlocks, so it
// costs the same in an empty room and in a crowded one; players who have
// gone idle fall out of the ring as others act. A tree would answer "how
// many are active" exactly for any crowd, but each entry would cost a
// newcomer about 2 KB of storage; a ring entry costs some 60 bytes.
//
// A player's entry is renewed when it is refreshBlocks old, not on every
// command: renewing rewrites the ring, and the difference is a few minutes
// at the edge of a window of ActiveBlocks (some 1.75 hours at mainnet's
// 3.5 s blocks).
const (
	hereRing      = 32
	refreshBlocks = 60
)

// label is p's presence label: the name, prefixed by "+" for a declared AI
// resident. Names never start with "+".
func (p *player) label() string {
	if p.resident != nil {
		return "+" + p.name
	}
	return p.name
}

// arrive puts p into r's presence at height h, newest. The ring is
// changed in place, so that a move rewrites its strings but allocates
// nothing new.
func (r *room) arrive(p *player, h int64) {
	r.depart(p)
	if r.here == nil {
		r.here = make([]string, 0, hereRing)
	}
	if n := len(r.here) - 1; n >= hereRing-1 {
		// The ring is full: the oldest entry goes, in place.
		copy(r.here, r.here[1:])
		r.here[n] = "" // the slot past the end is still stored
		r.here = r.here[:n]
	}
	r.here = append(r.here, wd.heightKey(h)+p.label())
	p.seen = h
}

// depart takes p out of r's presence.
func (r *room) depart(p *player) {
	for i, e := range r.here {
		if l := e[8:]; l == p.name || (len(l) == len(p.name)+1 && l[0] == '+' && l[1:] == p.name) {
			n := len(r.here) - 1
			copy(r.here[i:], r.here[i+1:])
			r.here[n] = "" // the slot past the end is still stored
			r.here = r.here[:n]
			return
		}
	}
}

// present returns the labels of at most max players active in r at height
// h, most recent first, leaving out the player called skip; how many other
// active players the ring holds beyond those; and whether the ring is full
// of active players, so that there may be more than it knows.
func (r *room) present(h int64, skip string, max int) (labels []string, others int, more bool) {
	from := wd.heightKey(h - ActiveBlocks)
	i := len(r.here) - 1
	for ; i >= 0; i-- {
		e := r.here[i]
		if e[:8] < from {
			break
		}
		l := e[8:]
		switch {
		case wd.nameOf(l) == skip:
		case len(labels) < max:
			labels = append(labels, l)
		default:
			others++
		}
	}
	return labels, others, i < 0 && len(r.here) == hereRing
}

// nameOf strips a label to the bare name.
func (core) nameOf(l string) string {
	if len(l) > 0 && l[0] == '+' {
		return l[1:]
	}
	return l
}

// Progress. A player's record of a room is one string, the room's path
// followed by five bytes: the visit count (4 bytes, big-endian) and a byte of
// marks (markSolved). Their flags in that room are progFlags[i]. Records are
// only appended (in the order the rooms were first entered), so an index
// stays valid, and p.cur points at the room the player stands in: the hot
// path reads it directly, and only a move scans the slice, from its newest
// end.
//
// A room counts a unique visitor when a record's visits go from 0 to 1, not
// when the record is made, so that a record made for any other reason can
// never count one twice.

const progTail = 5

// Marks in the last byte of a progress record.
const markSolved byte = 1 // the player solved the room

// progIndex returns the index of p's record of the room at path, or -1.
func (p *player) progIndex(path string) int {
	n := len(path) + progTail
	if i := p.cur; i < len(p.prog) && len(p.prog[i]) == n && p.prog[i][:len(path)] == path {
		return i
	}
	for i := len(p.prog) - 1; i >= 0; i-- {
		if e := p.prog[i]; len(e) == n && e[:len(path)] == path {
			return i
		}
	}
	return -1
}

// visitsAt and marksAt decode record i.
func (p *player) visitsAt(i int) int {
	e := p.prog[i]
	t := len(e) - progTail
	return int(e[t])<<24 | int(e[t+1])<<16 | int(e[t+2])<<8 | int(e[t+3])
}

func (p *player) marksAt(i int) byte { return p.prog[i][len(p.prog[i])-1] }

// setProg rewrites record i.
func (p *player) setProg(i, visits int, marks byte) {
	e := p.prog[i]
	path := e[:len(e)-progTail]
	p.prog[i] = path + wd.progBytes(visits, marks)
}

// addProg appends a record of the room at path and returns its index.
func (p *player) addProg(path string) int {
	p.prog = append(p.prog, path+wd.progBytes(0, 0))
	return len(p.prog) - 1
}

func (core) progBytes(visits int, marks byte) string {
	if visits > 0x7fffffff {
		visits = 0x7fffffff
	}
	return string([]byte{byte(visits >> 24), byte(visits >> 16), byte(visits >> 8), byte(visits), marks})
}

// flagsAt returns p's flags in room i (the world's own slice: copy it
// before handing it to a room).
func (p *player) flagsAt(i int) []string {
	if i < 0 || i >= len(p.progFlags) {
		return nil
	}
	return p.progFlags[i]
}

// The journal (§9.1) is the world's changelog, for Render's changelog and
// for clients: how the world is built and how it is governed. It records
// none of what players do by playing (those are chain events only, and
// room logs): a player's command never writes to it, so it costs players
// nothing.
//
// It is two rings of strings, like a room log, both made at full size in
// init: the last JournalSize changes to the world's shape (journal:
// Register, Dig, Undig, Transfer), which any builder makes, and the last
// RulingsSize acts of government (rulings: Listed, PolicyOffer, Policy,
// Spawn, SuccessorOffer, Successor), which only governance makes. Kept
// apart, so that a builder digging and undigging between two rooms of
// their own cannot push the record of an unlisting or a change of policy
// out of sight. An entry is heightKey(h), a four-byte sequence number
// shared by both rings (so they merge back in order), the event type, then
// each attribute key and value, all separated by sep. Journaled attributes
// are package paths, slugs, exit names, addresses and booleans, which
// never contain sep.
const sep = "\x1f"

var (
	journal  []string // building ring: the next entry goes to journal[built%JournalSize]
	rulings  []string // governance ring: the next entry goes to rulings[ruled%RulingsSize]
	built    int      // entries ever written to journal
	ruled    int      // entries ever written to rulings
	journals int      // entries ever written to either: the sequence number of the next
)

// event emits a world event. Every event the world emits goes through
// here, and the journaled ones are recorded too.
func (core) event(typ string, attrs ...string) {
	chain.Emit(typ, attrs...)
	switch typ {
	case "Register", "Dig", "Undig", "Transfer":
		record(runtime.ChainHeight(), typ, attrs, false)
	case "Listed", "PolicyOffer", "Policy", "Spawn", "SuccessorOffer", "Successor":
		record(runtime.ChainHeight(), typ, attrs, true)
	}
}

// record writes one entry into the building ring, or the governance ring.
func record(h int64, typ string, attrs []string, gov bool) {
	// "+" rather than strings.Join: Join's builder is interpreted byte by
	// byte, concatenation is native.
	n := uint32(journals)
	e := wd.heightKey(h) + string([]byte{byte(n >> 24), byte(n >> 16), byte(n >> 8), byte(n)}) + typ
	for _, a := range attrs {
		e += sep + a
	}
	switch {
	case gov && len(rulings) < RulingsSize:
		rulings = append(rulings, e)
	case gov:
		rulings[ruled%RulingsSize] = e
	case len(journal) < JournalSize:
		journal = append(journal, e)
	default:
		journal[built%JournalSize] = e
	}
	if gov {
		ruled++
	} else {
		built++
	}
	journals++
}

// changes returns both rings' entries merged, oldest first.
func changes() []string {
	nj, nr := len(journal), len(rulings)
	out := make([]string, 0, nj+nr)
	i, j := 0, 0
	for i < nj || j < nr {
		var a, b string
		if i < nj {
			a = journal[(built-nj+i)%JournalSize]
		}
		if j < nr {
			b = rulings[(ruled-nr+j)%RulingsSize]
		}
		// The sequence number, bytes 8 to 12, orders them.
		if b == "" || (a != "" && a[8:12] < b[8:12]) {
			out = append(out, a)
			i++
		} else {
			out = append(out, b)
			j++
		}
	}
	return out
}

// JournalJSON is the journal, both rings merged, oldest first:
// [{"h":12,"type":"Dig","attrs":{"from":"...","dir":"east","to":"..."}}, ...].
func JournalJSON() string {
	all := changes()
	out := make([]string, len(all))
	for i, e := range all {
		parts := splitSep(e[12:])
		kv := make([]string, 0, len(parts)-1)
		for k := 1; k+1 < len(parts); k += 2 {
			kv = append(kv, parts[k], jstr(parts[k+1]))
		}
		out[i] = obj("h", jint(heightOf(e)), "type", jstr(parts[0]), "attrs", obj(kv...))
	}
	return arr(out)
}

// Character classes for markdown.MatchCharsetN, a native byte-class matcher.
// Each class is two 64-bit maps: lo bit i stands for byte i (0-63), hi bit i
// for byte 64+i. Interpreted loops cost thousands of gas per byte on this
// VM, and rebuilding a string in kit.Clean about 30k per byte, so text the
// world checks often (reply lines, names, words) takes this native test first.
const (
	printLo uint64 = 0xffffffff00000000 // ' ' .. '?'
	printHi uint64 = 0x7fffffffffffffff // '@' .. '~'
	graphLo uint64 = 0xfffffffe00000000 // '!' .. '?'

	digitLo uint64 = 0x03ff000000000000 // '0' .. '9'
	lowerHi uint64 = 0x07fffffe00000000 // 'a' .. 'z'
	dashLo  uint64 = 1 << 45            // '-'
	dotLo   uint64 = 1 << 46            // '.'
	slashLo uint64 = 1 << 47            // '/'
	underHi uint64 = 1 << 31            // '_'

	// JSON-safe: printable ASCII without '"' and '\', nor '<', '>' and '&',
	// which jstr writes as \u003c, \u003e and \u0026 (as Go's encoding/json
	// does), so that a client can put the JSON inside an HTML <script>.
	jsonLo uint64 = printLo &^ (1<<'"' | 1<<'&' | 1<<'<' | 1<<'>')
	jsonHi uint64 = printHi &^ (1 << ('\\' - 64))
)

// clean is kit.Clean(oneLine(s), max) with two fast paths for text that is
// clean already, by far the common case: printable ASCII (plain), and other
// clean text (tidy). Anything else takes kit.Clean itself.
func clean(s string, max int) string {
	if s == "" || wd.plain(s, max) || tidy(s, max) {
		return s
	}
	return kit.Clean(oneLine(s), max)
}

// tidy reports whether kit.Clean(oneLine(s), max) returns s. kit.Clean
// has the same fast path, but a line that is not plain ASCII would reach it
// only through oneLine, whose searches for U+2028 and U+2029 are
// interpreted loops of their own (strings.Contains is not native here), so
// the world asks first: s must be valid UTF-8 (the VM's own conversion
// turns each bad byte into U+FFFD, as kit.Clean would), have no space at
// either end, and hold no rune that kit.Clean drops (C0, DEL, C1, bidi
// controls, the byte order mark) or that oneLine replaces. The loop only
// looks, some 2.5k gas a rune on chain against some 30k a byte for
// cleaning: a 180-byte reply with one em dash in it cost its player 6M gas.
func tidy(s string, max int) bool {
	if len(s) > max || string([]rune(s)) != s || strings.TrimSpace(s) != s {
		return false
	}
	for _, r := range s {
		if r >= ' ' && r < 0x7f {
			continue
		}
		if r < 0xa0 || r == 0xfeff || (r >= 0x2028 && r <= 0x202e) || (r >= 0x2066 && r <= 0x2069) {
			return false
		}
	}
	return true
}

// oneLine turns the line and paragraph separators U+2028 and U+2029, which
// kit.Clean keeps, into spaces. Every text the world prints is one line of
// a command's output, and a client that broke the line there would show a
// line its author made up (a room could fake "== The Threshold ==" in the
// middle of its reply). Printable ASCII, the common case, is checked
// natively and returned as it is.
func oneLine(s string) string {
	if markdown.MatchCharsetN(s, printLo, printHi, printLo, printHi, 0, len(s)) ||
		(!strings.Contains(s, "\u2028") && !strings.Contains(s, "\u2029")) {
		return s
	}
	return strings.ReplaceAll(strings.ReplaceAll(s, "\u2028", " "), "\u2029", " ")
}

// plain reports whether s is 1..max bytes of printable ASCII with no space
// at either end: text that kit.Clean(s, max) returns unchanged.
func (core) plain(s string, max int) bool {
	return len(s) > 0 && len(s) <= max && s[len(s)-1] != ' ' &&
		markdown.MatchCharsetN(s, graphLo, printHi, printLo, printHi, 1, max)
}

// isWord is kit.IsWord(s, max): 1..max bytes of [a-z0-9_-] starting with a
// letter or digit.
func isWord(s string, max int) bool {
	return markdown.MatchCharsetN(s, digitLo, lowerHi, digitLo|dashLo, lowerHi|underHi, 1, max)
}

// validAddr reports whether a is a valid address spelled the one way a
// signer ever is: address.IsValid also accepts the upper-case bech32
// spelling, but no wallet signs as it, so an owner or a session key given
// that way could never act (bech32 is never mixed-case, and the world's
// addresses are lower case).
func validAddr(a address) bool {
	return a.IsValid() && markdown.MatchCharsetN(string(a), digitLo, lowerHi, digitLo, lowerHi, 1, len(a))
}

// nameProblem returns why name is not a valid player name, or "".
// A name is [a-z][a-z0-9_-]{2,15} and not reserved: words that would let a
// player speak, in a room's log or a look, as the world, its government or
// its launch rooms ("stewards: this room is closed"). (A switch, where a
// package-level slice of them cost 1.7 KB of storage and a slot in the
// package block, which every transaction reads.)
func nameProblem(name string) string {
	if !markdown.MatchCharsetN(name, 0, lowerHi, digitLo|dashLo, lowerHi|underHi, MinName, MaxName) {
		return "a name is 3 to 16 of a-z, 0-9, _ and -, starting with a letter"
	}
	switch name {
	case "all", "commons", "everyone", "ghost", "library", "me", "mod", "moderator", "observatory",
		"policy", "portalhall", "threshold", "tinker", "world", "you":
		return "the name " + name + " is reserved"
	}
	// Nor anything that starts with the world's name or a word of its
	// government's ("warren-team", "stewards2"): a builder's name is shown
	// as the author of their rooms. (Compared in place: six calls of
	// strings.HasPrefix cost every Join some 50k gas, strings.Contains more.)
	if n := len(name); n >= 5 && name[:5] == "admin" ||
		n >= 6 && (name[:6] == "warren" || name[:6] == "warden" || name[:6] == "system") ||
		n >= 7 && name[:7] == "steward" || n >= 8 && name[:8] == "official" {
		return "the name " + name + " is reserved"
	}
	return ""
}

// visibleTitle reports whether title has a letter or a digit in it, so a
// room cannot hide behind a title of zero-width or ideographic spaces.
// (grammar already imports unicode, so using it here loads nothing new.)
func visibleTitle(title string) bool {
	for _, r := range title {
		if r < 0x80 {
			if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') {
				return true
			}
			continue
		}
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			return true
		}
	}
	return false
}

// join is strings.Join without its per-element cost.
func (core) join(xs []string, sep string) string {
	out := ""
	for i, x := range xs {
		if i > 0 {
			out += sep
		}
		out += x
	}
	return out
}

// sentence ends s with a full stop unless it already ends a sentence.
func sentence(s string) string {
	if s == "" {
		return s
	}
	switch s[len(s)-1] {
	case '.', '!', '?', '"', '\'', ')':
		return s
	}
	return s + "."
}

// plural formats "1 player" / "2 players".
func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}

// heightKey encodes h in 8 big-endian bytes, so keys sort by height.
func (core) heightKey(h int64) string {
	if h < 0 {
		h = 0
	}
	u := uint64(h)
	return string([]byte{
		byte(u >> 56), byte(u >> 48), byte(u >> 40), byte(u >> 32),
		byte(u >> 24), byte(u >> 16), byte(u >> 8), byte(u),
	})
}

// heightOf decodes a heightKey at the start of s.
func heightOf(s string) int64 {
	var u uint64
	for i := 0; i < 8; i++ {
		u = u<<8 | uint64(s[i])
	}
	return int64(u)
}

// cellKey is the key of a map cell in cells.
func cellKey(x, y int) string { return strconv.Itoa(x) + "," + strconv.Itoa(y) }

// nounOf is a matching hint for an item called name: the word that
// grammar.Mentions reads as its noun, or "" when that cannot be told by a
// quick look at the end of the name (non-ASCII, an article, trailing
// punctuation alone). grammar.Mentions can only be true when the command
// contains the item's noun or its kind, so the world asks it only about
// items that pass that test, and asks about every item whose hint is "".
func nounOf(name string) string {
	if !markdown.MatchCharsetN(name, printLo, printHi, printLo, printHi, 1, kit.MaxItemName) {
		return ""
	}
	i := strings.LastIndexByte(name, ' ')
	w := name[i+1:]
	j := len(w)
	for j > 0 && (w[j-1] == '.' || w[j-1] == ',' || w[j-1] == '!' || w[j-1] == '?' || w[j-1] == ';' || w[j-1] == ':') {
		j--
	}
	w = strings.ToLower(w[:j])
	if w == "" || w == "a" || w == "an" || w == "the" {
		return ""
	}
	return w
}

// readName is an item's name as a command can say it, the way the parser
// reads a command (grammar's words): lowercased, split on white space,
// trailing punctuation (.,!?;:) cut from each word, articles and words of
// bare punctuation dropped, joined by single spaces. "The Silver Feather!"
// reads "silver feather". Item names are clean (kit.Validate), so they
// hold no control characters that the parser would read as spaces.
func readName(name string) string {
	out := ""
	for _, w := range strings.Fields(strings.ToLower(name)) {
		j := len(w)
		for j > 0 && (w[j-1] == '.' || w[j-1] == ',' || w[j-1] == '!' || w[j-1] == '?' || w[j-1] == ';' || w[j-1] == ':') {
			j--
		}
		if w = w[:j]; w == "" || w == "a" || w == "an" || w == "the" { // the parser drops articles
			continue
		}
		if out != "" {
			out += " "
		}
		out += w
	}
	return out
}

// quote puts s in double quotes, cut to at most 64 bytes on a rune
// boundary, for a message.
func quote(s string) string {
	if len(s) > 64 {
		n := 64
		for n > 0 && s[n]&0xc0 == 0x80 { // a continuation byte: step back to the rune's start
			n--
		}
		s = s[:n] + "..."
	}
	return "\"" + s + "\""
}

// cloneS returns a fresh copy of xs, so the world never hands a room a slice
// it keeps, nor keeps one a room handed it.
func (core) cloneS(xs []string) []string {
	if len(xs) == 0 {
		return nil
	}
	out := make([]string, len(xs))
	copy(out, xs)
	return out
}

func hasS(xs []string, x string) bool {
	for _, y := range xs {
		if y == x {
			return true
		}
	}
	return false
}

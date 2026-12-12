// Package tinker is a proof-of-ship registry for Gno builders.
//
// Builders join small squads, post one log a day, and keep a personal and a
// shared streak. A log can carry a deploy (a verified log), which becomes a
// confirmed ship in the registry once squadmates confirm it. Other realms read
// the registry through the plain functions in read.gno.
package tinker

import (
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// Limits and rules. Kept as consts so they are easy to find and change.
const (
	MaxMembers       = 5
	MinSquadNameLen  = 3
	MaxSquadNameLen  = 32
	MaxTextLen       = 280
	HopCooldownDays  = 7
	RecencyWindow    = 100_800 // blocks, about 7 days at 6s blocks
	MaxLinesChanged  = 100_000
	MaxStakeUgnot    = 100_000_000 // 100 GNOT
	codeHashHexLen   = 64
	secondsPerDay    = 86400
	feedPageSize     = 20
	topStreaksOnHome = 10
)

// Builder is everything Tinker knows about one address.
type Builder struct {
	Addr         address
	SquadID      seqid.ID // 0 = none
	Streak       int      // personal, counts on post
	BestStreak   int
	LastLogDay   int64
	Ships        int   // confirmed ships only
	LastShipH    int64 // deploy height of the last confirmed ship
	PassLevel    int   // 0 = no pass yet
	LeftSquadDay int64 // for the hop cooldown, -1 = never left
}

// Squad is a group of 1 to MaxMembers builders with a shared streak.
type Squad struct {
	ID          seqid.ID
	Name        string
	Owner       address
	Members     []address // owner included, oldest first
	CodeHash    string    // sha256 hex of the invite code
	Streak      int       // shared: days where every member logged
	BestStreak  int
	LastFullDay int64
	StakeUgnot  int64 // 0 = stakes off; fixed at creation
	CreatedDay  int64
}

// Log is one builder's post for one UTC day.
type Log struct {
	ID         seqid.ID
	Author     address
	SquadID    seqid.ID
	Day        int64
	Text       string
	ShipID     seqid.ID  // 0 = normal log
	Confirmers *avl.Tree // address -> true
	Reactions  *avl.Tree // address -> uint8 kind
	Comments   int
	Height     int64
}

// Ship is a deploy claimed by a verified log.
type Ship struct {
	ID           seqid.ID
	Builder      address
	LogID        seqid.ID
	PkgPath      string
	PrevPath     string // "" for a first version
	DeployHeight int64  // from the deploy's gnomod.toml, read by the client
	Added        int
	Removed      int
	Pending      bool // still in the approval queue
	Confirmed    bool
}

// LogComment is a short reply under a log. (Spec named it Comment, which clashes with the Comment write function.)
type LogComment struct {
	Author address
	Text   string
	Height int64
}

var (
	builders   *avl.Tree // address -> *Builder
	squads     *avl.Tree // squadID key -> *Squad
	logs       *avl.Tree // logID key -> *Log
	logByDay   *avl.Tree // "addr:day" -> logID (one log per address per day)
	squadFeed  *avl.Tree // "squadKey:logKey" -> logID
	userLogs   *avl.Tree // "addr:logKey" -> logID
	ships      *avl.Tree // shipID key -> *Ship
	shipByPath *avl.Tree // pkgPath -> shipID (one ship per deploy, ever)
	userShips  *avl.Tree // "addr:shipKey" -> shipID
	confirmed  *avl.Tree // shipKey -> shipID, confirmed ships in confirm order
	comments   *avl.Tree // "logKey:seq" -> *LogComment
	commentDay *avl.Tree // "addr:day" -> int, comments per author per day

	squadIDs   seqid.ID
	logIDs     seqid.ID
	shipIDs    seqid.ID
	confirmSeq seqid.ID

	totalShips int

	// realmLink is the gnoweb path of this realm, like "/r/g1.../tinker".
	realmLink string
)

func init(cur realm) {
	resetState()
	realmLink = strings.TrimPrefix(cur.PkgPath(), "gno.land")
	newPass(0, cur)
}

// resetState empties every store. Called from init and from tests.
func resetState() {
	builders = avl.NewTree()
	squads = avl.NewTree()
	logs = avl.NewTree()
	logByDay = avl.NewTree()
	squadFeed = avl.NewTree()
	userLogs = avl.NewTree()
	ships = avl.NewTree()
	shipByPath = avl.NewTree()
	userShips = avl.NewTree()
	confirmed = avl.NewTree()
	comments = avl.NewTree()
	commentDay = avl.NewTree()
	squadIDs = 0
	logIDs = 0
	shipIDs = 0
	confirmSeq = 0
	totalShips = 0
}

// today is the current UTC day number. Days roll over at 00:00 UTC.
func today() int64 {
	return time.Now().Unix() / secondsPerDay
}

func dayKey(addr address, day int64) string {
	return addr.String() + ":" + itoa64(day)
}

func idKey(id seqid.ID) string { return id.String() }

func getBuilder(addr address) (*Builder, bool) {
	v := builders.Get(addr.String())
	if v == nil {
		return nil, false
	}
	return v.(*Builder), true
}

func getOrCreateBuilder(addr address) *Builder {
	if b, ok := getBuilder(addr); ok {
		return b
	}
	b := &Builder{Addr: addr, LeftSquadDay: -1}
	builders.Set(addr.String(), b)
	return b
}

func getSquad(id seqid.ID) (*Squad, bool) {
	v := squads.Get(idKey(id))
	if v == nil {
		return nil, false
	}
	return v.(*Squad), true
}

func mustGetSquad(id seqid.ID) *Squad {
	s, ok := getSquad(id)
	if !ok {
		panic(ErrSquadNotFound)
	}
	return s
}

func getLog(id seqid.ID) (*Log, bool) {
	v := logs.Get(idKey(id))
	if v == nil {
		return nil, false
	}
	return v.(*Log), true
}

func mustGetLog(id seqid.ID) *Log {
	l, ok := getLog(id)
	if !ok {
		panic(ErrLogNotFound)
	}
	return l
}

func getShip(id seqid.ID) (*Ship, bool) {
	v := ships.Get(idKey(id))
	if v == nil {
		return nil, false
	}
	return v.(*Ship), true
}

func (s *Squad) isMember(addr address) bool {
	for _, m := range s.Members {
		if m == addr {
			return true
		}
	}
	return false
}

func (s *Squad) removeMember(addr address) {
	out := make([]address, 0, len(s.Members))
	for _, m := range s.Members {
		if m != addr {
			out = append(out, m)
		}
	}
	s.Members = out
}

func itoa64(n int64) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var buf [20]byte
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}

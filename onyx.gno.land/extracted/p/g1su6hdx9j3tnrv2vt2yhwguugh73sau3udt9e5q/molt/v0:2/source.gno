package molt

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"
)

// Exporter is the view of a realm's state that its Source hands over. The
// realm implements it over its own storage.
type Exporter interface {
	// Len is the number of records. It is read once, when the Source freezes.
	Len() int
	// At returns the i-th record. The order must not change while frozen.
	At(i int) (key, value string)
	// Escrow is the ugnot the realm holds for its users. Seal sends exactly
	// this amount to the successor.
	Escrow() int64
}

// State is where a Source is in its life.
type State int

const (
	Live State = iota
	Announced
	Frozen
	Moved
)

func (s State) String() string {
	switch s {
	case Live:
		return "live"
	case Announced:
		return "announced"
	case Frozen:
		return "frozen"
	case Moved:
		return "moved"
	}
	return "unknown"
}

// Source is the old version's half of a migration. Create it in the realm's
// init and keep it in a package variable. Who may Announce and Cancel is the
// realm's decision: check it before calling those methods.
type Source struct {
	home     string
	exp      Exporter
	prev     *Sink
	notice   int64
	deadline int64

	state       State
	successor   string
	note        string
	announcedAt int64
	checkedInAt int64
	frozenAt    int64
	movedAt     int64
	total       int
	cursor      int
	digest      string
	coins       int64
	burned      []string
}

// NewSource creates the Source for the realm whose cur is rlm. Export opens
// notice blocks after the successor checks in. If the successor has not
// sealed deadline blocks after the freeze (plus one per MaxBatch records),
// anyone can Thaw.
//
// prev is the realm's own Sink if it took over an older version, or nil.
// While prev is not open, Announce is refused: a realm that has not finished
// moving in must not start moving out, or the coins still on their way in
// would arrive in a realm that has already moved on.
func NewSource(_ int, rlm realm, exp Exporter, prev *Sink, notice, deadline int64) *Source {
	if !rlm.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	if exp == nil || notice < 1 || deadline < 1 || notice > MaxWait || deadline > MaxWait {
		panic(ErrBadConfig)
	}
	if prev != nil && prev.home != rlm.PkgPath() {
		panic(ErrBadConfig)
	}
	return &Source{home: rlm.PkgPath(), exp: exp, prev: prev, notice: notice, deadline: deadline}
}

// Announce names the successor and starts the notice period. note says what
// changes, for users deciding whether to stay.
func (s *Source) Announce(_ int, rlm realm, successor, note string) {
	mustHome(s.home, rlm)
	if s.state != Live {
		panic(ErrState)
	}
	if s.prev != nil && s.prev.state != Open {
		panic(ErrNotLive)
	}
	if !validPath(successor) || successor == s.home {
		panic(ErrBadSuccessor)
	}
	for _, b := range s.burned {
		if b == successor {
			panic(ErrBurned)
		}
	}
	if len(note) > MaxNote {
		panic(ErrNoteTooLong)
	}
	s.state = Announced
	s.successor = successor
	s.note = note
	s.announcedAt = runtime.ChainHeight()
	chain.Emit("MoltAnnounced", "successor", successor)
}

// CheckIn is called by the announced successor, from its own code. A realm
// that is not private cannot change once deployed, so from the check-in on,
// the code users review is the code that will run. The notice period starts
// here, not at Announce.
func (s *Source) CheckIn(_ int, rlm realm) {
	mustHome(s.home, rlm)
	s.mustSuccessor(rlm.Previous().PkgPath())
	if s.state != Announced || s.checkedInAt != 0 {
		panic(ErrState)
	}
	s.checkedInAt = runtime.ChainHeight()
	chain.Emit("MoltCheckedIn",
		"successor", s.successor,
		"exportFrom", strconv.FormatInt(s.ExportFrom(), 10))
}

// Cancel withdraws the announcement. Called while frozen, it also unfreezes
// the realm and burns the successor, which already holds part of the copy.
func (s *Source) Cancel(_ int, rlm realm) {
	mustHome(s.home, rlm)
	switch s.state {
	case Announced:
	case Frozen:
		s.burned = append(s.burned, s.successor)
	default:
		panic(ErrState)
	}
	chain.Emit("MoltCancelled", "successor", s.successor)
	s.reset()
}

// Export hands the next records, at most max, to the announced successor.
// The first call freezes the realm. Only the successor realm can call it.
func (s *Source) Export(_ int, rlm realm, max int) string {
	mustHome(s.home, rlm)
	s.mustSuccessor(rlm.Previous().PkgPath())
	h := runtime.ChainHeight()
	if s.state == Announced {
		if s.checkedInAt == 0 {
			panic(ErrNotCheckedIn)
		}
		if h < s.ExportFrom() {
			panic(ErrNoticeRunning)
		}
		s.state = Frozen
		s.frozenAt = h
		s.total = s.exp.Len()
		s.cursor = 0
		s.digest = seed(s.home, s.successor)
		chain.Emit("MoltFrozen",
			"successor", s.successor,
			"records", strconv.Itoa(s.total))
	}
	if s.state != Frozen {
		panic(ErrState)
	}
	if h >= s.ThawFrom() {
		panic(ErrExpired)
	}
	if max < 1 || max > MaxBatch {
		panic(ErrBadBatchSize)
	}
	end := s.cursor + max
	if end > s.total {
		end = s.total
	}
	var b strings.Builder
	for i := s.cursor; i < end; i++ {
		key, value := s.exp.At(i)
		s.digest = fold(s.digest, key, value)
		writeRecord(&b, key, value)
	}
	s.cursor = end
	return b.String()
}

// Seal ends the migration once every record is exported. It sends the
// escrow to the successor and returns what the successor must have received:
// the record count, the digest (hex) and the coins.
func (s *Source) Seal(_ int, rlm realm) (count int, digest string, coins int64) {
	mustHome(s.home, rlm)
	s.mustSuccessor(rlm.Previous().PkgPath())
	if s.state != Frozen {
		panic(ErrState)
	}
	h := runtime.ChainHeight()
	if h >= s.ThawFrom() {
		panic(ErrExpired)
	}
	if s.cursor != s.total {
		panic(ErrNotExported)
	}
	coins = s.exp.Escrow()
	if coins < 0 {
		panic(ErrBadConfig)
	}
	if coins > 0 {
		to := chain.PackageAddress(s.successor)
		banker.NewBanker(banker.BankerTypeRealmSend, rlm).
			SendCoins(rlm.Address(), to, chain.Coins{{Denom, coins}})
	}
	s.state = Moved
	s.movedAt = h
	s.coins = coins
	chain.Emit("MoltMoved",
		"successor", s.successor,
		"records", strconv.Itoa(s.total),
		"digest", hexOf(s.digest),
		"coins", strconv.FormatInt(coins, 10))
	return s.total, hexOf(s.digest), coins
}

// Thaw returns a stalled migration to Live once the deadline has passed.
// Anyone can call it. The stalled successor is burned.
func (s *Source) Thaw(_ int, rlm realm) {
	mustHome(s.home, rlm)
	if s.state != Frozen {
		panic(ErrState)
	}
	if runtime.ChainHeight() < s.ThawFrom() {
		panic(ErrNotExpired)
	}
	s.burned = append(s.burned, s.successor)
	chain.Emit("MoltThawed", "successor", s.successor)
	s.reset()
}

// AssertWritable panics once the realm is frozen or moved. Call it at the
// top of every function that changes state.
func (s *Source) AssertWritable() {
	switch s.state {
	case Frozen:
		panic(ErrFrozen)
	case Moved:
		panic(ErrMoved)
	}
}

// mustSuccessor checks the caller's package path against the announced
// successor.
func (s *Source) mustSuccessor(caller string) {
	if s.state != Announced && s.state != Frozen {
		panic(ErrState)
	}
	if caller != s.successor {
		panic(ErrNotSuccessor)
	}
}

func (s *Source) reset() {
	s.state = Live
	s.successor = ""
	s.note = ""
	s.announcedAt = 0
	s.checkedInAt = 0
	s.frozenAt = 0
	s.total = 0
	s.cursor = 0
	s.digest = ""
}

func (s *Source) State() State       { return s.state }
func (s *Source) Successor() string  { return s.successor }
func (s *Source) Note() string       { return s.note }
func (s *Source) Notice() int64      { return s.notice }
func (s *Source) AnnouncedAt() int64 { return s.announcedAt }
func (s *Source) CheckedInAt() int64 { return s.checkedInAt }
func (s *Source) FrozenAt() int64    { return s.frozenAt }
func (s *Source) MovedAt() int64     { return s.movedAt }
func (s *Source) Coins() int64       { return s.coins }
func (s *Source) Total() int         { return s.total }
func (s *Source) Cursor() int        { return s.cursor }

// Digest is the running digest in hex, empty before the freeze.
func (s *Source) Digest() string {
	if s.digest == "" {
		return ""
	}
	return hexOf(s.digest)
}

// ExportFrom is the first height at which the successor can export, or 0
// until it has checked in.
func (s *Source) ExportFrom() int64 {
	if s.checkedInAt == 0 {
		return 0
	}
	return s.checkedInAt + s.notice
}

// ThawFrom is the first height at which anyone can thaw a frozen migration.
// The deadline grows by one block per full batch, so opening many small
// records during the notice can't make the copy too long to finish.
func (s *Source) ThawFrom() int64 {
	return s.frozenAt + s.deadline + int64(s.total/MaxBatch) + 1
}

// Burned lists successors that can no longer be announced.
func (s *Source) Burned() []string {
	return append([]string(nil), s.burned...)
}

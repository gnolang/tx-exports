package chapter

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"

	el "gno.land/p/g1knxnvg0h96mzt62n3j75tmja2gx0njj04ua4mp/electionlogic"
)

// All state lives in unexported variables and unexported types. Nothing
// outside this file's package can get a pointer to it. Getters in
// getters.gno return value copies only.

// orgs maps an organisation slug to *org.
var orgs avl.Tree

type org struct {
	slug      string
	name      string
	founder   address // also the officer of every election in this org
	createdAt int64
	nextID    seqid.ID
	elections avl.Tree // seqid key -> *election
	offices   avl.Tree // office slug -> *office
}

type office struct {
	name  string
	terms []term // append only, oldest first
}

type term struct {
	holder     address
	electionID string
	from       int64
}

type candidate struct {
	addr       address
	name       string // set by the officer, shown to voters
	addedAt    int64
	attested   bool
	attestedAt int64
}

type election struct {
	id        string
	orgSlug   string
	office    string
	officer   address
	tt        el.Timetable
	quorum    int
	createdAt int64

	// roll maps each voter address to that voter's ballot record. One tree
	// per election keeps storage low: sealing and opening a vote only update
	// the record, they do not insert into another tree.
	roll       avl.Tree // address -> *ballot
	rollHash   string   // set once, at or after NominationStart
	rollFrozen bool

	candidates avl.Tree // address -> *candidate
	counts     avl.Tree // candidate address -> int
	sealed     int      // ballots with a commitment
	opened     int      // ballots successfully revealed

	cancelled    bool
	cancelReason string
	cancelledAt  int64

	certified bool
	result    result
}

// ballot is one voter's record. Empty commitment means no sealed vote yet;
// empty choice means not opened yet.
type ballot struct {
	commitment string
	choice     string
}

type result struct {
	status      el.Status
	winner      address
	tied        []address
	reason      string
	topVotes    int
	committed   int
	revealed    int
	certifiedAt int64
	rollHash    string
}

// electionKey turns a user-facing decimal ID ("1", "2", ...) into the
// sortable AVL key used by seqid.
func electionKey(id string) (string, bool) {
	if id == "" || len(id) > 19 || (len(id) > 1 && id[0] == '0') {
		return "", false
	}
	n, err := strconv.ParseUint(id, 10, 64)
	if err != nil || n == 0 {
		return "", false
	}
	return seqid.ID(n).String(), true
}

func getOrg(slug string) (*org, bool) {
	v := orgs.Get(slug)
	if v == nil {
		return nil, false
	}
	return v.(*org), true
}

func mustOrg(slug string) *org {
	o, ok := getOrg(slug)
	if !ok {
		panic(ErrOrgNotFound)
	}
	return o
}

func getElection(slug, id string) (*election, bool) {
	o, ok := getOrg(slug)
	if !ok {
		return nil, false
	}
	key, ok := electionKey(id)
	if !ok {
		return nil, false
	}
	v := o.elections.Get(key)
	if v == nil {
		return nil, false
	}
	return v.(*election), true
}

func mustElection(slug, id string) *election {
	mustOrg(slug)
	e, ok := getElection(slug, id)
	if !ok {
		panic(ErrElectionNotFound)
	}
	return e
}

// phaseOf derives the phase from block time. Never stored.
func phaseOf(e *election, now int64) el.Phase {
	return el.PhaseAt(e.tt, now, e.cancelled, e.certified)
}

// rollAddresses returns the roll in sorted order. AVL iteration is in key
// order, so no sort call is needed.
func rollAddresses(e *election) []string {
	addrs := make([]string, 0, e.roll.Size())
	e.roll.Iterate("", "", func(key string, _ any) bool {
		addrs = append(addrs, key)
		return false
	})
	return addrs
}

func computeRollHash(e *election) string {
	h, err := el.RollHash(rollAddresses(e))
	if err != nil {
		// Unreachable: AVL keys are sorted and unique.
		panic(err.Error())
	}
	return h
}

// currentRollHash is the stored hash, or the hash the roll will have once it
// is frozen. Before NominationStart the roll can still change, so it is "".
func currentRollHash(e *election, now int64) string {
	if e.rollFrozen {
		return e.rollHash
	}
	if now < e.tt.NominationStart {
		return ""
	}
	return computeRollHash(e)
}

// freezeRoll stores the roll hash the first time any write happens at or
// after NominationStart. It is idempotent. After NominationStart the roll
// cannot change anyway (AddVoters and RemoveVoter check the phase), so
// freezing late gives the same hash as freezing on time.
func freezeRoll(e *election, now int64) bool {
	if e.rollFrozen || now < e.tt.NominationStart {
		return false
	}
	e.rollHash = computeRollHash(e)
	e.rollFrozen = true
	return true
}

package michihack

import (
	kit "gno.land/p/g1plfqzv45fsjy0dklunm8efmvr87afwtelg822v/michikit/v1"
	"gno.land/p/nt/avl/v0"
)

// Rules that are the same for every hackathon. They are constants so nobody,
// not even the admin, can change them while money is at stake.
const (
	denom = "ugnot"

	picksPerBallot = 3    // votes of each judge in a group round; the final takes one
	finalists      = 10   // size at which the next round is the final
	maxRunoffs     = 3    // after that, a fixed order decides
	minProjects    = 3    // fewer submissions than this refunds everyone
	championPct    = 70   // share of the pot for the champion
	maxFeeBps      = 500  // the house can never take more than 5%
	maxCats        = 5000 // per hackathon
	maxProjects    = 500  // per hackathon; closing a round must fit in one block

	criteria = 6 // boxes in the judge's notebook, see Judge

	minNote = 10
	maxNote = 280
)

type status int

const (
	building  status = iota // tickets on sale, projects can be submitted
	judging                 // rounds are running
	finished                // prizes can be claimed
	refunding               // too few projects or no final votes: money back
)

func (s status) String() string {
	switch s {
	case building:
		return "building"
	case judging:
		return "judging"
	case finished:
		return "finished"
	default:
		return "refunding"
	}
}

// hack is one hackathon.
type hack struct {
	id        int
	title     string
	about     string
	organizer address
	hidden    bool

	price     int64 // price of the first cat
	step      int64 // added to the price for each cat already sold
	deposit   int64 // returned to judges who vote in every round
	feeBps    int64 // copied at creation, so it can't change midway
	kind      int   // daily, weekly, monthly or special
	starts    int64 // unix seconds, like every date here
	buildEnds int64
	slot      int64 // time reserved for each round and its runoffs
	delay     int64 // how much the rest of the calendar moved after an outage

	status   status
	cats     *avl.Tree // seat (padded) -> cat id (int)
	kings    *avl.Tree // kings already used to enter, nil when anyone can
	projects *avl.Tree // project id (padded) -> *project
	sponsors *avl.Tree // sponsor id (padded) -> *sponsor
	notes    *avl.Tree // "round/seat" (padded) -> *ballot
	videos   *avl.Tree // videos already entered, so nobody enters one twice
	pot      int64     // ticket prices plus sponsor money, without deposits

	round      int // 1 is the first round
	final      bool
	tie        int    // 0 in the round itself, then the number of the runoff
	ballot     int    // counts rounds and runoffs, to tell who voted in this one
	roundStart int64  // when this ballot opens
	roundEnd   int64  // and when it closes
	ballots    int    // votes received in this ballot
	complete   int    // judges who have voted in every round so far
	alive      []byte // projects being voted now
	safe       []byte // projects already through while others play a runoff
	seats      int    // how many of the projects being voted go through
	finalists  []byte
	draw       kit.Draw

	sent     int   // counts every project sent or changed, to tell which came first
	champion int   // project id, -1 until there is one
	feeDue   int64 // waiting to be withdrawn by the house
}

// cat is the NFT: entry ticket, judge badge and collectible in one.
type cat struct {
	id      int
	hackID  int
	seat    int // position inside its hackathon, used to assign projects
	dna     uint64
	paid    int64
	project int // -1 while nothing is submitted
	judged  int // consecutive rounds voted, starting from the first
	voted   int // last ballot voted
	moves   int // times it changed hands, so shops can tell an old offer
	duels   int // hackathons of champions it opened, for the same reason
	prize   int64
	claimed bool
	crown   int // 0, or the metal of a champion: bronze, silver or gold
}

type project struct {
	id     int
	catID  int
	title  string
	about  string
	video  string // YouTube id, never a link
	code   string // "owner/name" on GitHub, or empty
	hidden bool
	order  int // when its last version came in: its turn among everything sent to the hackathon

	seen   int // judges who voted in this ballot and had the project
	points int // how many of them voted for it
	score  int // result of the last ballot it was in
	prior  int // result of the last group round
	out    int // round in which it was eliminated, 0 while alive
}

type sponsor struct {
	name     string
	from     address
	amount   int64
	refunded bool
	hidden   bool
}

func (s *sponsor) shown() string {
	if s.hidden {
		return "Hidden by the house"
	}
	return s.name
}

// ballot keeps all the feedback of one judge in one round together. One
// object per ballot costs judges a fraction of what one per comment does.
type ballot struct {
	projects string // ids, packed like hack.alive
	marks    string // one byte per project, bit i is box i of the notebook
	text     string // one line per project in the same order, or nothing
	hidden   int    // bit i hides line i
}

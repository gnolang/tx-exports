package questboard

import (
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	denom           = "ugnot"
	ugnotPerGNOT    = 1_000_000
	minReward       = int64(100_000)
	minFunding      = int64(10_000)
	minDays         = 1
	maxDays         = 90
	awardGrace      = 72 * time.Hour
	maxTitleLen     = 80
	maxDetailsLen   = 2000
	maxProofLen     = 300
	maxNoteLen      = 280
	maxSubmissions  = 50
	maxBackings     = 200
	recentListLimit = 5
)

type Status int

const (
	StatusOpen Status = iota
	StatusAwarded
	StatusCancelled
	StatusRefunded
)

type Phase string

const (
	PhaseOpen       Phase = "Open"
	PhaseJudging    Phase = "Judging"
	PhaseRefundable Phase = "Refundable"
	PhaseAwarded    Phase = "Awarded"
	PhaseCancelled  Phase = "Cancelled"
	PhaseRefunded   Phase = "Refunded"
)

type Backing struct {
	Backer address
	Amount int64
}

type Submission struct {
	Adventurer address
	Proof      string
	Note       string
	At         time.Time
}

type Quest struct {
	ID          seqid.ID
	Title       string
	Details     string
	Patron      address
	Pot         int64
	Backings    []Backing
	Submissions []Submission
	Created     time.Time
	Deadline    time.Time
	Status      Status
	Winner      address
	ClosedAt    time.Time
}

type Profile struct {
	Address      address
	XP           int64
	Renown       int64
	QuestsWon    int
	Earned       int64
	QuestsPosted int
	Entries      int
	Backed       int64
}

var (
	quests   avl.Tree
	profiles avl.Tree
	questIDs seqid.ID
	escrowed int64
	paidOut  int64
	refunded int64
)

func (q *Quest) PhaseAt(now time.Time) Phase {
	switch q.Status {
	case StatusAwarded:
		return PhaseAwarded
	case StatusCancelled:
		return PhaseCancelled
	case StatusRefunded:
		return PhaseRefunded
	}
	if now.Before(q.Deadline) {
		return PhaseOpen
	}
	if len(q.Submissions) > 0 && !now.After(q.Deadline.Add(awardGrace)) {
		return PhaseJudging
	}
	return PhaseRefundable
}

func (q *Quest) submissionIndex(who address) int {
	for i, s := range q.Submissions {
		if s.Adventurer == who {
			return i
		}
	}
	return -1
}

func (q *Quest) addBacking(who address, amount int64) {
	for i := range q.Backings {
		if q.Backings[i].Backer == who {
			q.Backings[i].Amount += amount
			q.Pot += amount
			return
		}
	}
	if len(q.Backings) >= maxBackings {
		panic(ErrTooManyBackers)
	}
	q.Backings = append(q.Backings, Backing{Backer: who, Amount: amount})
	q.Pot += amount
}

func questKey(id seqid.ID) string {
	return id.Binary()
}

func getQuest(id int) (*Quest, bool) {
	if id <= 0 {
		return nil, false
	}
	v := quests.Get(questKey(seqid.ID(id)))
	if v == nil {
		return nil, false
	}
	return v.(*Quest), true
}

func mustGetQuest(id int) *Quest {
	q, ok := getQuest(id)
	if !ok {
		panic(ErrQuestNotFound)
	}
	return q
}

func profileOf(who address) *Profile {
	if v := profiles.Get(who.String()); v != nil {
		return v.(*Profile)
	}
	p := &Profile{Address: who}
	profiles.Set(who.String(), p)
	return p
}

func peekProfile(who address) (*Profile, bool) {
	v := profiles.Get(who.String())
	if v == nil {
		return nil, false
	}
	return v.(*Profile), true
}

func cleanText(s string, max int, emptyErr error, longErr error) string {
	s = strings.TrimSpace(s)
	if s == "" && emptyErr != nil {
		panic(emptyErr)
	}
	if len(s) > max {
		panic(longErr)
	}
	return s
}

func winXP(pot int64) int64 {
	return 50 + pot/20_000
}

func renownFor(amount int64) int64 {
	return amount / 100_000
}

type rank struct {
	MinXP int64
	Title string
	Badge string
}

var ranks = []rank{
	{0, "Tavern Regular", "🍺"},
	{50, "Apprentice", "🗡️"},
	{200, "Journeyman", "🛡️"},
	{500, "Veteran", "⚔️"},
	{1000, "Hero", "🐉"},
	{2500, "Legend", "👑"},
}

func rankFor(xp int64) rank {
	current := ranks[0]
	for _, r := range ranks {
		if xp >= r.MinXP {
			current = r
		}
	}
	return current
}

func nextRank(xp int64) (rank, bool) {
	for _, r := range ranks {
		if xp < r.MinXP {
			return r, true
		}
	}
	return rank{}, false
}

func patronTitle(renown int64) string {
	switch {
	case renown >= 500:
		return "Guild Founder"
	case renown >= 100:
		return "Benefactor"
	case renown >= 10:
		return "Patron"
	case renown > 0:
		return "Supporter"
	}
	return ""
}

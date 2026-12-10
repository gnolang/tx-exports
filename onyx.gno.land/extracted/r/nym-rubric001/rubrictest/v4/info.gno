package rubrictest

import (
	jury "gno.land/p/nym-rubric001/jurytest/v3"
)

// TaskInfo is a copy of a task and its case.
type TaskInfo struct {
	ID       uint64
	Kind     string
	Category string
	Question string
	Prompt   string
	AnswerA  string
	AnswerB  string
	AnswerC  string // rank tasks only
	AnswerD  string // rank tasks only; empty for a 3-answer ranking
	Rubric   string
	Case     jury.CaseInfo

	Format    string
	ImageAURL string
	ImageASha string
	ImageBURL string
	ImageBSha string
	Requester address // "" when the owner posted it
	Approver  address // "" when the owner posted it directly
	Reasoning string  // the AI judge's note; empty until the count
	ReasonBy  address

	Panel         int  // first-panel size of this case
	ExpertsOnly   bool // only badge holders are drawn
	ExpertsNeeded int  // experts still missing before it can be drawn; 0 if none
	ProjectID     uint64 // 0 = none
	ProjectTitle  string
	Guidelines    string // the project's guidelines, shown above the rubric
	Minutes       int  // requester's estimate of minutes per juror; 0 if not given
}

// CategoryStats is a rater's settled results in one category.
type CategoryStats struct {
	Category   string
	Seats      int
	Coherent   int
	Incoherent int
	Missed     int
	Neutral    int
	Abstained  int
	Near       int
	Won        int64
	Lost       int64
}

// RaterInfo is a copy of a rater's profile, stake and record.
type RaterInfo struct {
	Address    address
	Name       string
	AI         bool
	Model      string         // AI raters only; may be empty
	Juror      jury.JurorInfo // stake, locks, active cases, totals
	Agreement  int            // percent, see Agreement; -1 if no settled vote yet
	Categories []CategoryStats
	Areas      []string // domains the rater opted into; empty means every domain
	Level      string   // "rater", "expert", "appeal-juror" or "suspended"
}

// Agreement returns how often a rater's vote matched the final jury, in
// percent: coherent / (coherent + incoherent + missed). Cases that ended
// with no majority and abstentions do not count. It returns -1 when there is nothing to
// count yet.
func Agreement(s jury.Stats) int {
	n := s.Coherent + s.Incoherent + s.Missed
	if n == 0 {
		return -1
	}
	return s.Coherent * 100 / n
}

// Task returns a copy of the task for case id.
func Task(id uint64) (TaskInfo, bool) {
	v := tasks.Get(caseKey(id))
	if v == nil {
		return TaskInfo{}, false
	}
	t := v.(*task)
	c, _ := court.Case(id)
	return TaskInfo{
		ID: id, Kind: t.kind, Category: t.category, Question: t.question,
		Prompt: t.prompt, AnswerA: t.answerA, AnswerB: t.answerB, AnswerC: t.answerC, AnswerD: t.answerD, Rubric: t.rubric,
		Case: c, Format: t.format, ImageAURL: t.imgA.url, ImageASha: t.imgA.sha,
		ImageBURL: t.imgB.url, ImageBSha: t.imgB.sha, Requester: t.requester, Approver: t.approver,
		Reasoning: revealedReasoning(t, c), ReasonBy: t.reasonBy,
		Panel: t.panel, Minutes: t.minutes, ProjectID: t.project, ProjectTitle: projectTitle(t.project), Guidelines: projectGuidelines(t.project), ExpertsOnly: t.experts, ExpertsNeeded: ExpertsWaiting(id),
	}, true
}

// Round returns a copy of round ri (0-based) of case id. Votes stay hidden
// (0) until the round is counted.
func Round(id uint64, ri int) (jury.RoundInfo, bool) { return court.Round(id, ri) }

// OpenCases returns the ids of cases that are not settled or cancelled,
// oldest first, up to limit after offset.
func OpenCases(offset, limit int) []uint64 {
	var ids []uint64
	if offset < 0 || limit <= 0 {
		return ids
	}
	open.IterateByOffset(offset, limit, func(k string, _ any) bool {
		ids = append(ids, parseKey(k))
		return false
	})
	return ids
}

// CaseCount returns the number of cases ever opened (the highest id).
func CaseCount() uint64 { return court.CaseCount() }

// AppealFee returns the exact fee to appeal case id now.
func AppealFee(id uint64) (int64, error) { return court.AppealFee(id) }

// CommitHash returns the commitment for a vote: hex sha256 of
// "vote:salt:address". Clients can compute it themselves.
func CommitHash(vote int, salt string, rater address) string {
	return jury.CommitHash(vote, salt, rater)
}

// Rater returns a copy of a rater's profile and record.
func Rater(a address) (RaterInfo, bool) {
	j, ok := court.Juror(a)
	if !ok {
		return RaterInfo{}, false
	}
	return raterInfo(j), true
}

// Raters returns up to limit raters in address order, after offset.
func Raters(offset, limit int) []RaterInfo {
	var out []RaterInfo
	for _, j := range court.Jurors(offset, limit) {
		out = append(out, raterInfo(j))
	}
	return out
}

// RaterCount returns the number of raters in the jury pool (stake > 0).
func RaterCount() int { return court.JurorCount() }

// TotalStake returns the sum of all stakes.
func TotalStake() int64 { return court.TotalStake() }

// Treasury returns pots of no-majority cases held for the owner.
func Treasury() int64 { return court.Treasury() }

// EntropyPool returns the public entropy pool.
func EntropyPool() string { return court.EntropyPool() }

// DrawPool returns the (older) pool value a draw in this block would read.
func DrawPool() string { return court.DrawPool() }

// DrawerInfo is an address allowed to draw and the anchor of its secret chain.
type DrawerInfo struct {
	Address address
	Anchor  string
}

// Drawers lists who may draw and the hex sha256 each one's next secret must hash to.
func Drawers() []DrawerInfo {
	var out []DrawerInfo
	drawers.Iterate("", "", func(k string, v any) bool {
		out = append(out, DrawerInfo{Address: address(k), Anchor: v.(string)})
		return false
	})
	return out
}

// DrawAnchor returns the hex sha256 the next draw secret of drawer a must hash to ("" if a is no drawer).
func DrawAnchor(a address) string {
	if v := drawers.Get(a.String()); v != nil {
		return v.(string)
	}
	return ""
}

// Owner returns the current owner.
func Owner() address { return owner.Owner() }

func raterInfo(j jury.JurorInfo) RaterInfo {
	info := RaterInfo{Address: j.Address, Juror: j, Agreement: Agreement(j.Stats)}
	if r := getRater(j.Address); r != nil {
		info.Name = r.name
		info.AI = r.ai
		info.Model = r.model
		info.Areas = r.areas
		info.Level = LevelOf(j.Address)
		for _, c := range r.cats {
			info.Categories = append(info.Categories, CategoryStats{
				Category: c.category, Seats: c.seats, Coherent: c.coherent,
				Incoherent: c.incoherent, Missed: c.missed, Neutral: c.neutral, Abstained: c.abstained, Near: c.near,
				Won: c.won, Lost: c.lost,
			})
		}
	}
	return info
}

// maxBoardPage bounds one Leaderboard call.
const maxBoardPage = 100

// Leaderboard returns up to limit (at most 100) raters in rank order, after
// offset: first those with a counted vote, by agreement rate, then number of
// counted votes, then net stake change; then the rest by address. It covers
// every rater with a record: the pool and past jurors who have withdrawn.
func Leaderboard(offset, limit int) []RaterInfo {
	var out []RaterInfo
	if offset < 0 || limit <= 0 {
		return out
	}
	if limit > maxBoardPage {
		limit = maxBoardPage
	}
	ranks.IterateByOffset(offset, limit, func(_ string, v any) bool {
		j, _ := court.Juror(v.(address))
		out = append(out, raterInfo(j))
		return false
	})
	return out
}

// LeaderboardSize returns the number of raters on the leaderboard.
func LeaderboardSize() int { return ranks.Size() }

func parseKey(k string) uint64 {
	var n uint64
	for i := 0; i < len(k); i++ {
		n = n*10 + uint64(k[i]-'0')
	}
	return n
}

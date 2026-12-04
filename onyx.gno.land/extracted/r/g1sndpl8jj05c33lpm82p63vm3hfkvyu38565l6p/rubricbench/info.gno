package rubricbench

import (
	jury "gno.land/p/g1sndpl8jj05c33lpm82p63vm3hfkvyu38565l6p/jurybench"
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
	Rubric   string
	Case     jury.CaseInfo
}

// CategoryStats is a rater's settled results in one category.
type CategoryStats struct {
	Category   string
	Seats      int
	Coherent   int
	Incoherent int
	Missed     int
	Neutral    int
	Won        int64
	Lost       int64
}

// RaterInfo is a copy of a rater's profile, stake and record.
type RaterInfo struct {
	Address    address
	Name       string
	AI         bool
	Juror      jury.JurorInfo // stake, locks, active cases, totals
	Agreement  int            // percent, see Agreement; -1 if no settled vote yet
	Categories []CategoryStats
}

// Agreement returns how often a rater's vote matched the final jury, in
// percent: coherent / (coherent + incoherent + missed). Cases that ended
// with no majority do not count. It returns -1 when there is nothing to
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
		Prompt: t.prompt, AnswerA: t.answerA, AnswerB: t.answerB, Rubric: t.rubric,
		Case: c,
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

// EntropyPool returns the public entropy pool that seeds draws.
func EntropyPool() string { return court.EntropyPool() }

// Drawer returns the extra address allowed to start draws ("" if none).
func Drawer() address { return drawer }

// PublicDrawHeight returns the first block at which anyone may draw case
// id, or 0 if the case is not waiting for a draw.
func PublicDrawHeight(id uint64) int64 {
	c, ok := court.Case(id)
	if !ok || c.Phase != jury.PhaseOpen {
		return 0
	}
	return c.DrawFrom + publicDrawDelay
}

// Owner returns the current owner.
func Owner() address { return owner.Owner() }

func raterInfo(j jury.JurorInfo) RaterInfo {
	info := RaterInfo{Address: j.Address, Juror: j, Agreement: Agreement(j.Stats)}
	if r := getRater(j.Address); r != nil {
		info.Name = r.name
		info.AI = r.ai
		for _, c := range r.cats {
			info.Categories = append(info.Categories, CategoryStats{
				Category: c.category, Seats: c.seats, Coherent: c.coherent,
				Incoherent: c.incoherent, Missed: c.missed, Neutral: c.neutral,
				Won: c.won, Lost: c.lost,
			})
		}
	}
	return info
}

// Leaderboard returns all raters ranked: first those with a settled vote,
// by agreement rate, then by number of counted votes, then by net stake
// change; then the rest by address. It lists every rater with a record:
// the pool (at most 200) and past jurors who have withdrawn.
func Leaderboard() []RaterInfo {
	all := Raters(0, court.RecordCount())
	// insertion sort: the list stays small
	for i := 1; i < len(all); i++ {
		for k := i; k > 0 && ranksBefore(all[k], all[k-1]); k-- {
			all[k], all[k-1] = all[k-1], all[k]
		}
	}
	return all
}

func ranksBefore(a, b RaterInfo) bool {
	if (a.Agreement < 0) != (b.Agreement < 0) {
		return a.Agreement >= 0
	}
	if a.Agreement != b.Agreement {
		return a.Agreement > b.Agreement
	}
	ca := a.Juror.Stats.Coherent + a.Juror.Stats.Incoherent + a.Juror.Stats.Missed
	cb := b.Juror.Stats.Coherent + b.Juror.Stats.Incoherent + b.Juror.Stats.Missed
	if ca != cb {
		return ca > cb
	}
	na := a.Juror.Stats.Won - a.Juror.Stats.Lost
	nb := b.Juror.Stats.Won - b.Juror.Stats.Lost
	return na > nb
}

func parseKey(k string) uint64 {
	var n uint64
	for i := 0; i < len(k); i++ {
		n = n*10 + uint64(k[i]-'0')
	}
	return n
}

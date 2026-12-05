// Package daily provides a daily life-and-death (tsumego) puzzle challenge
// importing goban, verifying answers on-chain and tracking solver streaks.
package daily

import (
	"chain"
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/jeronimoalbi/mdform/v0"
	"gno.land/p/moul/md/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
)

const (
	gRealmPath  = "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v2/daily"
	gTengenPath = "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v2"
	gCupPath    = "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v2/cup"
)

// SolverStats tracks a player's daily tsumego streaks and solved puzzle set.
type SolverStats struct {
	Addr          address
	CurrentStreak int
	BestStreak    int
	TotalSolved   int
	LastDailyDay  int64 // last UTC day the daily puzzle was solved
	LastAnswerDay int64 // last UTC day any daily answer was submitted
	SolvedIDs     map[int]bool
}

// StatsView is a read-only snapshot returned by GetStats.
type StatsView struct {
	Addr          address
	CurrentStreak int
	BestStreak    int
	TotalSolved   int
	LastDailyDay  int64
}

var (
	statsByAddr *avl.Tree // address.String() -> *SolverStats
	dailySolves *avl.Tree // strconv.FormatInt(day, 10) -> int
	router      *mux.Router
)

func init() {
	statsByAddr = avl.NewTree()
	dailySolves = avl.NewTree()
	initRouter()
}

// TodayDay returns the current UTC day number (Unix timestamp / 86400).
func TodayDay() int64 {
	return time.Now().Unix() / 86400
}

// TodayPuzzle returns today's deterministic daily tsumego puzzle.
func TodayPuzzle() Puzzle {
	day := TodayDay()
	idx := int(day % int64(len(CuratedPuzzles)))
	if idx < 0 {
		idx += len(CuratedPuzzles)
	}
	return CuratedPuzzles[idx]
}

// PuzzleCount returns the number of curated puzzles available.
func PuzzleCount() int {
	return len(CuratedPuzzles)
}

// GetTodayPuzzle returns today's daily puzzle metadata.
func GetTodayPuzzle() Puzzle {
	return TodayPuzzle()
}

// SolveDaily submits an answer coordinate (e.g. "B9") for today's daily puzzle.
// Each address gets one answer per UTC day: a correct answer extends the streak, a
// wrong one ends it. Illegal moves abort without using the day's answer.
// Returns true if correct, false if incorrect.
func SolveDaily(cur realm, coord string) bool {
	caller := cur.Previous().Address()
	today := TodayDay()
	p := TodayPuzzle()

	st := ensureStats(caller)
	if st.LastDailyDay == today {
		panic("daily: already solved today's puzzle")
	}
	if st.LastAnswerDay == today {
		panic("daily: already answered today's puzzle; a new one opens at 00:00 UTC")
	}

	ok := checkMoveOnPuzzle(p, coord)
	st.LastAnswerDay = today
	if !ok {
		st.CurrentStreak = 0
		chain.Emit(
			"DailyAttempt",
			"day", strconv.FormatInt(today, 10),
			"solver", caller.String(),
			"correct", "false",
		)
		return false
	}

	if st.LastDailyDay == today-1 {
		st.CurrentStreak++
	} else {
		st.CurrentStreak = 1
	}
	if st.CurrentStreak > st.BestStreak {
		st.BestStreak = st.CurrentStreak
	}
	st.LastDailyDay = today
	if !st.SolvedIDs[p.ID] {
		st.SolvedIDs[p.ID] = true
		st.TotalSolved++
	}

	dayKey := strconv.FormatInt(today, 10)
	prev := 0
	if v := dailySolves.Get(dayKey); v != nil {
		prev = v.(int)
	}
	dailySolves.Set(dayKey, prev+1)

	chain.Emit(
		"DailyPuzzleSolved",
		"day", dayKey,
		"puzzleID", strconv.Itoa(p.ID),
		"solver", caller.String(),
		"streak", strconv.Itoa(st.CurrentStreak),
	)
	return true
}

// SolvePuzzle lets any player practice and verify a puzzle by ID from the archive.
func SolvePuzzle(cur realm, puzzleID int, coord string) bool {
	caller := cur.Previous().Address()
	p, ok := findPuzzle(puzzleID)
	if !ok {
		panic("daily: puzzle not found")
	}

	correct := checkMoveOnPuzzle(p, coord)
	if correct {
		st := ensureStats(caller)
		if !st.SolvedIDs[p.ID] {
			st.SolvedIDs[p.ID] = true
			st.TotalSolved++
		}
		chain.Emit(
			"ArchivePuzzleSolved",
			"puzzleID", strconv.Itoa(p.ID),
			"solver", caller.String(),
		)
	}
	return correct
}

func checkMoveOnPuzzle(p Puzzle, coord string) bool {
	b, _, err := goban.DecodeSGF(p.SGF)
	if err != nil {
		panic(err.Error())
	}
	pt, err := goban.ParseCoord(coord, b.Size)
	if err != nil {
		panic(err.Error())
	}
	if _, err := b.Play(pt.X, pt.Y); err != nil {
		panic(err.Error())
	}
	wantPt, err := goban.ParseCoord(p.Solution, b.Size)
	if err != nil {
		panic(err.Error())
	}
	return pt.X == wantPt.X && pt.Y == wantPt.Y
}

func findPuzzle(id int) (Puzzle, bool) {
	for _, p := range CuratedPuzzles {
		if p.ID == id {
			return p, true
		}
	}
	return Puzzle{}, false
}

func ensureStats(addr address) *SolverStats {
	key := addr.String()
	if v := statsByAddr.Get(key); v != nil {
		return v.(*SolverStats)
	}
	st := &SolverStats{
		Addr:      addr,
		SolvedIDs: make(map[int]bool),
	}
	statsByAddr.Set(key, st)
	return st
}

// GetStats returns a read-only snapshot of a solver's streaks and total solved count.
func GetStats(addr address) StatsView {
	if v := statsByAddr.Get(addr.String()); v != nil {
		s := v.(*SolverStats)
		return StatsView{
			Addr:          s.Addr,
			CurrentStreak: s.CurrentStreak,
			BestStreak:    s.BestStreak,
			TotalSolved:   s.TotalSolved,
			LastDailyDay:  s.LastDailyDay,
		}
	}
	return StatsView{Addr: addr}
}

func initRouter() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("archive", renderArchive)
	router.HandleFunc("puzzle/{id}", renderPuzzlePage)
	router.HandleFunc("streaks", renderStreaks)
	router.SetNotFoundHandler(func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write(md.H1("Not Found"))
		res.Write("Unknown path `" + sanitize.InlineText(req.Path) + "`. ")
		res.Write(md.Link("Back to Daily Tsumego", gRealmPath))
	})
}

func renderNav() string {
	return strings.Join([]string{
		md.Link("Today's Puzzle", gRealmPath),
		md.Link("Archive (14)", gRealmPath+":archive"),
		md.Link("Streak Leaderboard", gRealmPath+":streaks"),
		md.Link("Play Matches (Tengen)", gTengenPath),
		md.Link("Tournaments", gCupPath),
	}, " · ") + "\n\n"
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	today := TodayDay()
	p := TodayPuzzle()
	b, _, err := goban.DecodeSGF(p.SGF)
	if err != nil {
		res.Write("Error decoding puzzle.")
		return
	}

	solvesToday := 0
	if v := dailySolves.Get(strconv.FormatInt(today, 10)); v != nil {
		solvesToday = v.(int)
	}

	res.Write(md.H1("Tengen Daily Tsumego — " + time.Unix(today*86400, 0).UTC().Format("Monday 2 January 2006")))
	res.Write(renderNav())

	res.Write("<gno-columns>\n")
	res.Write(goban.RenderSVGMarkdown(b, "Daily Puzzle #"+strconv.Itoa(p.ID), goban.SVGOptions{ShowCoords: true}) + "\n\n")
	res.Write("<gno-columns-sep>\n")
	res.Write(md.H2("#" + strconv.Itoa(p.ID) + " — " + p.Title))
	res.Write("- **Difficulty:** " + p.Difficulty + " · **Category:** " + p.Category + "\n")
	res.Write("- **Side to move:** " + b.Turn.String() + "\n")
	res.Write("- **Solvers today:** " + strconv.Itoa(solvesToday) + "\n\n")
	res.Write("**Objective:** " + p.Prompt + "\n\n")

	form := mdform.New("exec", "SolveDaily")
	form.Input("coord", "placeholder", "Enter coordinate (e.g. B9)", "required", "true")
	res.Write(form.String() + "\n")
	res.Write("*One answer per address per UTC day: a correct answer extends your streak, a wrong one ends it. Illegal moves are rejected without using your answer.*\n\n")
	res.Write("</gno-columns>\n\n")

	res.Write(md.HorizontalRule())
	res.Write(md.H2("Top Solver Streaks"))
	res.Write(renderStreakTable(10))
}

func renderArchive(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(md.H1("Tsumego Archive"))
	res.Write(renderNav())
	res.Write("| # | Title | Difficulty | Category | Practice |\n")
	res.Write("|---|---|---|---|---|\n")
	for _, p := range CuratedPuzzles {
		idStr := strconv.Itoa(p.ID)
		res.Write("| #" + idStr +
			" | " + p.Title +
			" | " + p.Difficulty +
			" | " + p.Category +
			" | " + md.Link("Open", gRealmPath+":puzzle/"+idStr) + " |\n")
	}
}

func renderPuzzlePage(res *mux.ResponseWriter, req *mux.Request) {
	idStr := req.GetVar("id")
	id, err := strconv.Atoi(idStr)
	if err != nil {
		res.Write(md.H1("Invalid Puzzle ID"))
		return
	}
	p, ok := findPuzzle(id)
	if !ok {
		res.Write(md.H1("Puzzle Not Found"))
		return
	}
	b, _, err := goban.DecodeSGF(p.SGF)
	if err != nil {
		res.Write("Error loading puzzle.")
		return
	}

	res.Write(md.H1("Puzzle #" + idStr + " — " + p.Title))
	res.Write(renderNav())
	res.Write("<gno-columns>\n")
	res.Write(goban.RenderSVGMarkdown(b, "Puzzle #"+idStr, goban.SVGOptions{ShowCoords: true}) + "\n\n")
	res.Write("<gno-columns-sep>\n")
	res.Write("- **Difficulty:** " + p.Difficulty + " · **Category:** " + p.Category + "\n")
	res.Write("- **Side to move:** " + b.Turn.String() + "\n\n")
	res.Write("**Objective:** " + p.Prompt + "\n\n")

	form := mdform.New("exec", "SolvePuzzle")
	form.Input("puzzleID", "value", idStr, "readonly", "true")
	form.Input("coord", "placeholder", "Enter coordinate (e.g. B9)", "required", "true")
	res.Write(form.String() + "\n\n")

	res.Write("<details>\n<summary>Reveal Practice Solution</summary>\n\n")
	res.Write("**Answer:** `" + p.Solution + "` — " + p.Explanation + "\n\n</details>\n")
	res.Write("</gno-columns>\n")
}

func renderStreaks(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(md.H1("Tengen Daily Tsumego — Streak Leaderboard"))
	res.Write(renderNav())
	res.Write(renderStreakTable(100))
}

type statsByStreak []*SolverStats

func (a statsByStreak) Len() int { return len(a) }
func (a statsByStreak) Swap(i, j int) {
	a[i], a[j] = a[j], a[i]
}
func (a statsByStreak) Less(i, j int) bool {
	if a[i].CurrentStreak != a[j].CurrentStreak {
		return a[i].CurrentStreak > a[j].CurrentStreak
	}
	if a[i].BestStreak != a[j].BestStreak {
		return a[i].BestStreak > a[j].BestStreak
	}
	if a[i].TotalSolved != a[j].TotalSolved {
		return a[i].TotalSolved > a[j].TotalSolved
	}
	return a[i].Addr.String() < a[j].Addr.String()
}

func renderStreakTable(limit int) string {
	if statsByAddr.Size() == 0 {
		return "_No solvers yet. Be the first to solve today's tsumego!_\n"
	}
	list := make([]*SolverStats, 0, statsByAddr.Size())
	statsByAddr.Iterate("", "", func(_ string, v any) bool {
		list = append(list, v.(*SolverStats))
		return false
	})
	sort.Sort(statsByStreak(list))
	if limit > 0 && len(list) > limit {
		list = list[:limit]
	}

	var sb strings.Builder
	sb.WriteString("| Rank | Solver | Current Streak | Best Streak | Total Solved |\n")
	sb.WriteString("|---|---|---|---|---|\n")
	for i, s := range list {
		addr := s.Addr.String()
		short := addr
		if len(short) > 14 {
			short = short[:8] + "..." + short[len(short)-4:]
		}
		sb.WriteString("| #")
		sb.WriteString(strconv.Itoa(i + 1))
		sb.WriteString(" | ")
		sb.WriteString(md.Link(short, gTengenPath+":player/"+addr))
		sb.WriteString(" | **")
		sb.WriteString(strconv.Itoa(s.CurrentStreak))
		sb.WriteString("** | ")
		sb.WriteString(strconv.Itoa(s.BestStreak))
		sb.WriteString(" | ")
		sb.WriteString(strconv.Itoa(s.TotalSolved))
		sb.WriteString(" |\n")
	}
	return sb.String()
}

// Render serves the gnoweb Markdown UI for Tengen Daily Tsumego.
func Render(path string) string {
	return router.Render(path)
}

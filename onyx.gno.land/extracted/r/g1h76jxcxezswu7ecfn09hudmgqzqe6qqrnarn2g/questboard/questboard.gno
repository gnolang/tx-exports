// Package questboard is "Tavern Quest Board": an on-chain quest board
// for Gno.land where anyone can post a small task, another traveller
// claims it, submits proof of completion, and the poster approves it.
// Every step is recorded in a public, append-only ledger that gnoweb
// renders as the board, and approved completions earn reputation points.
//
// The realm never custodies coins: rewards are settled between poster
// and solver outside the realm, while the board provides the verifiable
// record of who promised what, who delivered, and who approved it.
package questboard

import (
	"strconv"
	"strings"

	"chain"
	"chain/runtime"
)

const (
	// Keeper deployed the board. This is the public address of the realm
	// deployer; change it before deploying your own copy.
	Keeper = address("g1h76jxcxezswu7ecfn09hudmgqzqe6qqrnarn2g")

	maxTitleLen   = 80
	maxDetailsLen = 280
	maxProofLen   = 280
	renderLatest  = 10
	leaderboardN  = 5

	// PointsPerQuest is the reputation earned per approved completion.
	PointsPerQuest = 10
)

// Quest status values.
const (
	StatusOpen      = 0
	StatusClaimed   = 1
	StatusSubmitted = 2
	StatusApproved  = 3
	StatusCancelled = 4
)

type quest struct {
	title   string
	details string
	poster  address
	solver  address
	proof   string
	status  int
	height  int64
}

var (
	quests     []quest
	points     = map[address]int64{}
	leaderAddr [leaderboardN]address
	leaderPts  [leaderboardN]int64
)

// PostQuest adds a new open quest and returns its ID (1-based).
func PostQuest(cur realm, title string, details string) int {
	title, details = cleanQuestInput(title, details)
	poster := cur.Previous().Address()
	quests = append(quests, quest{
		title:   title,
		details: details,
		poster:  poster,
		status:  StatusOpen,
		height:  runtime.ChainHeight(),
	})
	chain.Emit("QuestPosted",
		"id", strconv.Itoa(len(quests)),
		"poster", poster.String(),
		"title", title,
	)
	return len(quests)
}

// ClaimQuest lets a traveller take an open quest. The poster cannot
// claim their own quest.
func ClaimQuest(cur realm, id int) {
	q := mustQuest(id)
	solver := cur.Previous().Address()
	if q.status != StatusOpen {
		panic("quest is not open")
	}
	if solver == q.poster {
		panic("poster cannot claim their own quest")
	}
	q.solver = solver
	q.status = StatusClaimed
	chain.Emit("QuestClaimed",
		"id", strconv.Itoa(id),
		"solver", solver.String(),
	)
}

// SubmitProof records the solver's proof of completion (a link or a
// short description) and moves the quest to submitted.
func SubmitProof(cur realm, id int, proof string) {
	q := mustQuest(id)
	if q.status != StatusClaimed {
		panic("quest is not claimed")
	}
	if cur.Previous().Address() != q.solver {
		panic("only the solver can submit proof")
	}
	q.proof = cleanProof(proof)
	q.status = StatusSubmitted
	chain.Emit("ProofSubmitted",
		"id", strconv.Itoa(id),
		"solver", q.solver.String(),
	)
}

// ApproveQuest is poster-only: it confirms the proof and awards the
// solver reputation points.
func ApproveQuest(cur realm, id int) int64 {
	q := mustQuest(id)
	if cur.Previous().Address() != q.poster {
		panic("only the poster can approve")
	}
	if q.status != StatusSubmitted {
		panic("quest has no proof to approve")
	}
	q.status = StatusApproved
	points[q.solver] += PointsPerQuest
	updateLeaderboard(q.solver, points[q.solver])
	chain.Emit("QuestApproved",
		"id", strconv.Itoa(id),
		"solver", q.solver.String(),
		"points", strconv.FormatInt(points[q.solver], 10),
	)
	return points[q.solver]
}

// CancelQuest is poster-only and only while the quest is still open.
func CancelQuest(cur realm, id int) {
	q := mustQuest(id)
	if cur.Previous().Address() != q.poster {
		panic("only the poster can cancel")
	}
	if q.status != StatusOpen {
		panic("only an open quest can be cancelled")
	}
	q.status = StatusCancelled
	chain.Emit("QuestCancelled", "id", strconv.Itoa(id))
}

// --- validation (pure helpers; panics here are unit-testable) ---

func mustQuest(id int) *quest {
	if id < 1 || id > len(quests) {
		panic("no such quest")
	}
	return &quests[id-1]
}

func cleanQuestInput(title string, details string) (string, string) {
	title = strings.TrimSpace(title)
	details = strings.TrimSpace(details)
	if title == "" {
		panic("title must not be empty")
	}
	if len(title) > maxTitleLen {
		panic("title too long (max " + strconv.Itoa(maxTitleLen) + " chars)")
	}
	if len(details) > maxDetailsLen {
		panic("details too long (max " + strconv.Itoa(maxDetailsLen) + " chars)")
	}
	return title, details
}

func cleanProof(proof string) string {
	proof = strings.TrimSpace(proof)
	if proof == "" {
		panic("proof must not be empty")
	}
	if len(proof) > maxProofLen {
		panic("proof too long (max " + strconv.Itoa(maxProofLen) + " chars)")
	}
	return proof
}

func statusName(status int) string {
	switch status {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusSubmitted:
		return "proof submitted"
	case StatusApproved:
		return "approved"
	case StatusCancelled:
		return "cancelled"
	}
	return "unknown"
}

func updateLeaderboard(who address, total int64) {
	for i := 0; i < leaderboardN; i++ {
		if leaderAddr[i] == who {
			copy(leaderAddr[i:], leaderAddr[i+1:])
			copy(leaderPts[i:], leaderPts[i+1:])
			leaderAddr[leaderboardN-1] = address("")
			leaderPts[leaderboardN-1] = 0
			break
		}
	}
	for i := 0; i < leaderboardN; i++ {
		if total > leaderPts[i] {
			copy(leaderAddr[i+1:], leaderAddr[i:])
			copy(leaderPts[i+1:], leaderPts[i:])
			leaderAddr[i] = who
			leaderPts[i] = total
			return
		}
	}
}

// --- read API (queryable via vm/qeval and used by Render) ---

// QuestCount returns how many quests have been posted.
func QuestCount() int { return len(quests) }

// QuestStatus returns the status code of one quest.
func QuestStatus(id int) int { return mustQuest(id).status }

// PointsOf returns the reputation points of one address.
func PointsOf(who address) int64 { return points[who] }

// PkgPath is this realm's on-chain package path. It must match the module
// path in gnomod.toml and the -pkgpath used at deploy time.
const PkgPath = "gno.land/r/g1h76jxcxezswu7ecfn09hudmgqzqe6qqrnarn2g/questboard"

// RealmAddress returns this realm's own address, derived from PkgPath.
func RealmAddress() address {
	return chain.PackageAddress(PkgPath)
}

// --- rendering ---

// Render draws the quest board: latest quests and the reputation
// leaderboard. User-supplied strings are escaped so they cannot inject
// markdown.
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# Tavern Quest Board\n\n")
	sb.WriteString("Post a quest, claim one, submit proof, get approved. ")
	sb.WriteString("Every step stays on the ledger, and approved work earns reputation.\n\n")
	sb.WriteString("- Keeper: `" + Keeper.String() + "`\n")
	sb.WriteString("- Quests posted: " + strconv.Itoa(len(quests)) + "\n\n")

	sb.WriteString("## Quests\n\n")
	if len(quests) == 0 {
		sb.WriteString("_No quests yet. Post the first one._\n\n")
	} else {
		start := len(quests) - renderLatest
		if start < 0 {
			start = 0
		}
		for i := len(quests) - 1; i >= start; i-- {
			q := quests[i]
			sb.WriteString("- **#" + strconv.Itoa(i+1) + " " + escapeInline(q.title) + "**")
			sb.WriteString(" [" + statusName(q.status) + "]")
			if q.details != "" {
				sb.WriteString(" — " + escapeInline(q.details))
			}
			sb.WriteString(" (poster `" + shortAddr(q.poster) + "`")
			if q.solver != address("") {
				sb.WriteString(", solver `" + shortAddr(q.solver) + "`")
			}
			sb.WriteString(", block " + strconv.FormatInt(q.height, 10) + ")\n")
			if q.proof != "" {
				sb.WriteString("  - proof: " + escapeInline(q.proof) + "\n")
			}
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## Top solvers\n\n")
	anyLeader := false
	for i := 0; i < leaderboardN; i++ {
		if leaderPts[i] > 0 {
			anyLeader = true
			sb.WriteString(strconv.Itoa(i+1) + ". `" + shortAddr(leaderAddr[i]) +
				"` — " + strconv.FormatInt(leaderPts[i], 10) + " points\n")
		}
	}
	if !anyLeader {
		sb.WriteString("_No approved quests yet. The board awaits its first hero._\n")
	}
	return sb.String()
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// escapeInline neutralizes markdown-significant characters in user input.
func escapeInline(s string) string {
	replacer := strings.NewReplacer(
		`\`, `\\`,
		"`", "\\`",
		"*", `\*`,
		"_", `\_`,
		"[", `\[`,
		"]", `\]`,
		"<", `\<`,
		">", `\>`,
		"#", `\#`,
		"|", `\|`,
		"\n", " ",
		"\r", " ",
	)
	return replacer.Replace(s)
}

// Package quests implements the Tavern Quest Board: an on-chain quest/bounty
// board with ugnot escrow on the Gno.land testnet.
//
// Flow:
//  1. Anyone posts a quest with a ugnot bounty, escrowed in the realm.
//  2. Anyone except the poster claims an open quest.
//  3. The poster confirms completion -> the escrow releases to the claimer.
//  4. The poster can cancel an unclaimed quest (refund) or a claimed quest
//     after its deadline (refund).
//
// Only direct user calls (gnokey maketx call / Adena) are accepted for
// state-changing functions, so the send envelope cannot be spoofed by an
// intermediate realm (see the atomicswap demo realm for the same guard).
package quests

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	// StatusOpen: posted, bounty escrowed, waiting for a claimer.
	StatusOpen = iota
	// StatusClaimed: claimed by a hunter, work in progress.
	StatusClaimed
	// StatusDone: poster confirmed completion, bounty paid to the claimer.
	StatusDone
	// StatusCancelled: cancelled by the poster, bounty refunded.
	StatusCancelled
)

const (
	minBounty   int64 = 1000 // ugnot
	maxTitleLen       = 100
	maxDescLen        = 1000
	defaultDays       = 7
	maxDays           = 365
)

var (
	quests   avl.Tree // strconv.Itoa(id) -> *Quest
	counter  int
	escrowed int64 // total ugnot currently held in escrow
)

// Quest is a single bounty quest on the board.
type Quest struct {
	id          int
	title       string
	description string
	bounty      int64 // ugnot, escrowed in the realm
	poster      address
	claimer     address
	status      int
	deadline    time.Time
	created     time.Time
}

// Status returns the human-readable status of the quest.
func (q Quest) Status() string {
	switch q.status {
	case StatusOpen:
		if time.Now().After(q.deadline) {
			return "expired"
		}
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusDone:
		return "done"
	case StatusCancelled:
		return "cancelled"
	default:
		return "unknown"
	}
}

// String renders one quest as plain text.
func (q Quest) String() string {
	claimer := q.claimer.String()
	if claimer == "" {
		claimer = "—"
	}
	return ufmt.Sprintf(
		"#%d %s\n- status: %s\n- bounty: %dugnot\n- poster: %s\n- claimer: %s\n- deadline: %s\n- posted: %s\n- description: %s",
		q.id, q.title, q.Status(), q.bounty, q.poster, claimer,
		q.deadline.Format(time.RFC3339), q.created.Format(time.RFC3339), q.description,
	)
}

// PostQuest posts a new quest and escrows the sent ugnot bounty.
// The bounty is the ugnot sent with the call (at least 1000ugnot, single coin).
// deadlineDays sets the deadline in days from now (0 = 7 days default, max 365).
// Returns the new quest id.
func PostQuest(cur realm, title, description string, deadlineDays int) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	poster := cur.Previous().Address()
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == "ugnot" && sent[0].Amount >= minBounty,
		"bounty must be a single ugnot coin of at least 1000ugnot")
	title = strings.TrimSpace(title)
	require(title != "" && len(title) <= maxTitleLen, "title must be 1-100 chars")
	require(len(description) <= maxDescLen, "description must be at most 1000 chars")
	if deadlineDays == 0 {
		deadlineDays = defaultDays
	}
	require(deadlineDays >= 1 && deadlineDays <= maxDays, "deadline must be 1-365 days")
	now := time.Now()
	q := &Quest{
		id:          counter + 1,
		title:       title,
		description: description,
		bounty:      sent[0].Amount,
		poster:      poster,
		status:      StatusOpen,
		deadline:    now.Add(time.Duration(deadlineDays) * 24 * time.Hour),
		created:     now,
	}
	counter++
	quests.Set(strconv.Itoa(q.id), q)
	escrowed += q.bounty
	return q.id
}

// ClaimQuest claims an open quest. The poster cannot claim their own quest,
// and a quest cannot be claimed after its deadline.
func ClaimQuest(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	q := mustGet(id)
	require(q.status == StatusOpen, "quest is not open")
	caller := cur.Previous().Address()
	require(caller != q.poster, "poster cannot claim their own quest")
	require(time.Now().Before(q.deadline), "quest deadline passed")
	q.claimer = caller
	q.status = StatusClaimed
}

// CompleteQuest confirms completion and releases the escrowed bounty to the
// claimer. Only the poster can confirm.
func CompleteQuest(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	q := mustGet(id)
	require(q.status == StatusClaimed, "quest is not claimed")
	require(cur.Previous().Address() == q.poster, "only the poster can confirm completion")
	release(cross(cur), q.claimer, q.bounty)
	q.status = StatusDone
	escrowed -= q.bounty
}

// CancelQuest cancels a quest and refunds the bounty to the poster.
// An open quest can be cancelled any time; a claimed quest only after its
// deadline (so the claimer gets a fair window to finish).
func CancelQuest(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	q := mustGet(id)
	require(cur.Previous().Address() == q.poster, "only the poster can cancel")
	switch q.status {
	case StatusOpen:
		// refund any time
	case StatusClaimed:
		require(time.Now().After(q.deadline), "claimed quest can only be cancelled after its deadline")
	default:
		panic("quest already done or cancelled")
	}
	release(cross(cur), q.poster, q.bounty)
	q.status = StatusCancelled
	escrowed -= q.bounty
}

// QuestCount returns the total number of quests ever posted.
func QuestCount() int { return counter }

// Escrowed returns the total ugnot currently held in escrow.
func Escrowed() int64 { return escrowed }

// GetQuest returns one quest as text, or "404".
func GetQuest(id int) string {
	q := quests.Get(strconv.Itoa(id))
	if q == nil {
		return "404"
	}
	return q.(*Quest).String()
}

// Render returns the board homepage, or one quest's detail page.
// gnoweb passes the sub-path after ":" (e.g. /r/tavern/quests:3 -> "3").
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	path = strings.TrimPrefix(path, ":")
	if path == "" {
		return renderHome()
	}
	q := quests.Get(path)
	if q == nil {
		return "404 — no such quest"
	}
	return q.(*Quest).String() + "\n\n---\n\n" + renderHelp()
}

func renderHome() string {
	out := "# 🍺 Tavern Quest Board\n\n"
	out += "Post a quest, lock a bounty in escrow, and let the tavern's hunters claim it. "
	out += "The poster confirms completion — the escrow releases to the claimer. "
	out += "Cancel any time before it is claimed; after a claim, only after the deadline.\n\n"
	out += ufmt.Sprintf("**%d quests · %dugnot in escrow**\n\n", counter, escrowed)
	if counter == 0 {
		out += "_No quests yet — be the first to post one._\n\n"
		return out + renderHelp()
	}
	out += "## Latest quests\n\n"
	size := quests.Size()
	max := 20
	start := size - max
	if start < 0 {
		start = 0
	}
	quests.ReverseIterateByOffset(start, size-start, func(key string, value any) bool {
		q := value.(*Quest)
		out += ufmt.Sprintf("- [#%d](:%d) **%s** — %s — %dugnot — by %s\n",
			q.id, q.id, q.title, q.Status(), q.bounty, q.poster)
		return false
	})
	return out + "\n" + renderHelp()
}

func renderHelp() string {
	return "## How to play (gnokey)\n\n" +
		"```\n" +
		"# Post a quest with a 5 GNOT bounty, 7-day deadline:\n" +
		"gnokey maketx call tavern --pkgpath gno.land/r/g1emhyuk6h4ylhjsclv2pplsckdt3548galjmfs7/quests --func PostQuest \\\n" +
		"  --args \"Fix the tavern sign\" --args \"Repaint the sign above the door\" --args 7 \\\n" +
		"  --send 5000000ugnot --gas-fee 1000000ugnot --gas-wanted 2000000 --chainid onyx-1 --remote <rpc> --broadcast\n\n" +
		"# Claim quest #1 / confirm completion / cancel:\n" +
		"gnokey maketx call tavern --pkgpath gno.land/r/g1emhyuk6h4ylhjsclv2pplsckdt3548galjmfs7/quests --func ClaimQuest --args 1 [gas flags] --broadcast\n" +
		"gnokey maketx call tavern --pkgpath gno.land/r/g1emhyuk6h4ylhjsclv2pplsckdt3548galjmfs7/quests --func CompleteQuest --args 1 [gas flags] --broadcast\n" +
		"gnokey maketx call tavern --pkgpath gno.land/r/g1emhyuk6h4ylhjsclv2pplsckdt3548galjmfs7/quests --func CancelQuest --args 1 [gas flags] --broadcast\n" +
		"```\n"
}

// release sends amt ugnot from the realm's own balance to `to`.
func release(cur realm, to address, amt int64) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amt}})
}

// require panics with msg when check is false.
func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}

// mustGet retrieves a quest by id or panics.
func mustGet(id int) *Quest {
	q := quests.Get(strconv.Itoa(id))
	if q == nil {
		panic("unknown quest ID")
	}
	return q.(*Quest)
}

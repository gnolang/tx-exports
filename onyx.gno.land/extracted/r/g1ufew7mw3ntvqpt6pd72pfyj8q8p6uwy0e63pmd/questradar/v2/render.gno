package questradar

import (
	"chain"
	"chain/markdown"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

func dec(n int64) string { return strconv.FormatInt(n, 10) }

func amount(n int64) string {
	s := dec(n / 1000000)
	if f := n % 1000000; f != 0 {
		s += "." + strings.TrimRight(dec(1000000 + f)[1:], "0")
	}
	return s + " GNOT"
}

func plain(s string) string {
	s = markdown.StripBidiAndZeroWidth(s)
	s = strings.ReplaceAll(markdown.NormalizeBreaks(s), "\n", " ")
	s = strings.ReplaceAll(s, "\t", " ")
	return markdown.EscapeInline(s)
}

func href(label, route string) string {
	path := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
	if route != "" {
		path += ":" + route
	}
	return "[" + label + "](" + path + ")"
}

// All fields here are closed vocabularies, validated addresses or numbers.
// User text (title, URLs, path) is intentionally excluded from agent input.
// Money is always a decimal string in ugnot, never a JS float.
func machine(r Receipt, sample bool) string {
	height := runtime.ChainHeight()
	if sample {
		height = 0
	}
	return "{\"schema\":\"claimcheck/1\",\"sample\":" + strconv.FormatBool(sample) +
		",\"id\":\"" + dec(r.ID) + "\",\"as_of\":" + dec(r.AsOf) + ",\"height\":" + dec(height) +
		",\"actor\":\"" + string(r.Actor) + "\",\"poster\":\"" + string(r.Poster) +
		"\",\"worker\":\"" + string(r.Worker) + "\",\"state\":\"" + r.Status +
		"\",\"code\":\"" + r.Code + "\",\"can_claim\":" + strconv.FormatBool(r.Next == "ClaimQuest") +
		",\"next\":\"" + r.Next + "\",\"alternate\":\"" + r.Alternate +
		"\",\"reward_ugnot\":\"" + dec(r.Reward) + "\",\"locked_ugnot\":\"" + dec(r.Locked) +
		"\",\"deadline\":" + dec(r.Due) + ",\"review_end\":" + dec(r.ReviewEnd) +
		",\"revisions\":" + dec(r.Revisions) + ",\"auto_pay\":false}"
}

func stamp(n int64) string { return time.Unix(n, 0).UTC().Format("2006-01-02 15:04:05 UTC") }

func summary(r Receipt) string {
	s := "## " + r.Code + "\n\n" + reason(r.Code) + "\n\n"
	if r.Poster == "" {
		return s
	}
	s += "Recorded: **" + r.Status + "** · Still locked: **" + amount(r.Locked) + "**\n\n"
	if r.Next == "" {
		s += "No write action available to this address."
	} else {
		s += "Allowed now: **" + r.Next + "**"
		if r.Alternate != "" {
			s += " or **" + r.Alternate + "**"
		}
	}
	return s + "\n\n"
}

// Render is read-only. The root bounds work by number inspected, not only
// number displayed. Demo routes do not create live escrow or reputation.
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path == "" {
		return board(0)
	}
	if len(path) > 160 {
		return badRoute()
	}
	p := strings.SplitN(path, "/", 4)
	switch p[0] {
	case "mine", "scan":
		return sweep(p)
	case "lab", "labapi":
		return lab(p)
	case "page", "q", "check", "api":
		if len(p) < 2 {
			return badRoute()
		}
		id, err := strconv.ParseInt(p[1], 10, 64)
		if err != nil || id < 0 || p[1] != dec(id) {
			return badRoute()
		}
		if p[0] == "page" && len(p) == 2 {
			return board(id)
		}
		if p[0] == "q" && len(p) == 2 {
			q := getQuest(id)
			if q == nil {
				return "Quest not found."
			}
			return detail(q)
		}
		if (p[0] == "check" || p[0] == "api") && len(p) == 3 {
			r := ClaimCheck(id, address(p[2]))
			if p[0] == "api" {
				return machine(r, false)
			}
			if r.Poster == "" {
				return summary(r)
			}
			return "# ClaimCheck · #" + dec(id) + "\n\nActor: " + string(r.Actor) + "\n\n" + summary(r) +
				"Snapshot at " + stamp(r.AsOf) + ". No reservation. Recheck before signing.\n\n" +
				href("JSON", "api/"+p[1]+"/"+p[2]) + " · " + href("Quest", "q/"+p[1]) + " · " + href("Board", "")
		}
	}
	return badRoute()
}

func badRoute() string {
	return "{\"schema\":\"claimcheck/1\",\"code\":\"BAD_REQUEST\",\"can_claim\":false}"
}

const pageSize = int64(8)

func board(page int64) string {
	total, paid := Stats()
	if page > 0 && (total == 0 || page > (total-1)/pageSize) {
		return badRoute()
	}
	s := "# QuestRadar · ClaimCheck\n\n**Three funded quests. Which one can you actually take?**\n\n" +
		href("Try the 30-second challenge", "lab") + " · Practice only · No wallet\n\n---\n\n" +
		"## Live board\n\n" + dec(total) + " posted · " + amount(paid) + " paid to workers\n\n"
	if total == 0 {
		s += "No live quests yet. Practice never changes these totals.\n\n"
	}
	start := total - page*pageSize
	now := time.Now().Unix()
	for i := int64(0); i < pageSize && i < start; i++ {
		q := getQuest(start - i - 1)
		if q == nil {
			continue
		}
		r := assess(*q, q.Poster, now)
		label := q.Status.String()
		if r.Code == "REFUND_DUE" {
			label = "Refund due"
		}
		s += "- " + href("#"+dec(q.ID), "q/"+dec(q.ID)) + " **" + label + "** · " + amount(r.Locked) + " locked · " + plain(q.Title) + "\n"
	}
	s += "\n"
	if page > 0 {
		s += href("Newer", "page/"+dec(page-1)) + " "
	}
	if start > pageSize {
		s += href("Older", "page/"+dec(page+1))
	}
	return s + "\n\nFor an address: `:mine/head/ADDRESS` or `:scan/head/ADDRESS` (JSON).\n\nSingle: `:check/ID/ADDRESS` · `:api/ID/ADDRESS`\n\n" +
		"Poster approval is required. An open listing is not a reservation. Time uses the current block."
}

func detail(q *Quest) string {
	id := dec(q.ID)
	r := assess(*q, q.Poster, time.Now().Unix())
	s := "# #" + id + " · " + plain(q.Title) + "\n\n" + plain(q.Description) + "\n\n" +
		"Reward: " + amount(q.RewardUgnot) + " · Locked: " + amount(r.Locked) + " · Recorded: " + q.Status.String() + "\n\n" +
		"**Claim & submit before** " + stamp(r.Due) + ". If submitted in time, poster can pay until " + stamp(r.ReviewEnd) + " (exclusive).\n\n" +
		"Revisions before the first cutoff only. No automatic payout. Once the applicable window ends anyone may trigger a refund to the poster.\n\n" +
		"Poster / reviewer: " + href(string(q.Poster), "check/"+id+"/"+string(q.Poster)) + "\n\n"
	if q.Claimer != "" {
		s += "Worker: " + href(string(q.Claimer), "check/"+id+"/"+string(q.Claimer)) + " · " + dec(ReputationOf(q.Claimer)) + " paid · " + dec(q.Rejections) + " revisions\n\n"
	}
	if q.ProofURL != "" {
		s += "Proof (unverified text): " + plain(q.ProofURL) + "\n\n"
	}
	if r.Code == "REFUND_DUE" {
		s += "**Refund due. Not available.**\n\n"
	}
	return s + "For your own view, use `:check/" + id + "/YOUR_ADDRESS` or `:api/" + id + "/YOUR_ADDRESS`.\n\n" + href("Back to board", "")
}

// Scenario data only. Real and simulated receipts use the same assess function.
func lab(p []string) string {
	actor := "worker"
	if len(p) > 1 {
		actor = p[1]
	}
	if len(p) > 3 || (actor != "worker" && actor != "poster" && actor != "peer") {
		return badRoute()
	}
	owner := chain.PackageAddress("gno.land/r/demo/owner")
	peer := chain.PackageAddress("gno.land/r/demo/peer")
	who := chain.PackageAddress("gno.land/r/demo/worker")
	if actor == "poster" {
		who = owner
	} else if actor == "peer" {
		who = peer
	}
	if len(p) == 3 {
		now := int64(1900000000)
		q := Quest{Poster: owner, Deadline: time.Unix(now+300, 0), RewardUgnot: 3000000}
		switch p[2] {
		case "1":
			q.ID = 1
			q.Deadline = time.Unix(now, 0)
			q.RewardUgnot = 9000000
		case "2":
			q.ID = 2
			q.Status = StatusClaimed
			q.Claimer = peer
			q.RewardUgnot = 5000000
		case "3":
			q.ID = 3
		default:
			return badRoute()
		}
		r := assess(q, who, now)
		if p[0] == "labapi" {
			return machine(r, true)
		}
		return "# Practice · #" + p[2] + " · " + actor + "\n\nSynthetic example. No real funds.\n\n" + summary(r) +
			href("Choose again", "lab/"+actor) + " · " + href("See as poster", "lab/poster/"+p[2]) + " · " + href("Raw JSON", "labapi/"+actor+"/"+p[2]) + " · " + href("Live board", "")
	}
	if p[0] != "lab" {
		return badRoute()
	}
	return "# Practice · ClaimCheck\n\nThree funded quests. Pick one as **" + actor + "**. No wallet, no writes, no real funds.\n\n" +
		href("#1 · 9 GNOT · Open · Due now", "lab/"+actor+"/1") + "\n\n" +
		href("#2 · 5 GNOT · Claimed by peer", "lab/"+actor+"/2") + "\n\n" +
		href("#3 · 3 GNOT · Open · Five minutes left", "lab/"+actor+"/3") + "\n\n" +
		"Switch roles: " + href("worker", "lab/worker") + " · " + href("poster", "lab/poster") + " · " + href("peer", "lab/peer") + "\n\n" + href("Live board", "")
}

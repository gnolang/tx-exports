package taskvault

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Capture deployment location during initialization. This is presentation
// metadata, never caller authentication. Address-owned deployments keep links.
var realmPath = unsafe.CurrentRealm().PkgPath()
var webPath = strings.TrimPrefix(realmPath, "gno.land")

func route(path string) string { return webPath + ":" + path }
func link(text, href string) string {
	return "[" + sanitize.InlineText(text) + "](" + sanitize.URL(href) + ")"
}
func tx(fn string, args ...string) string { return txlink.Realm(realmPath).Call(fn, args...) }

func gnot(amount int64) string {
	fraction := number(amount % 1000000)
	return number(amount/1000000) + "." + strings.Repeat("0", 6-len(fraction)) + fraction + " GNOT"
}

func shell() string {
	return "# TaskVault\n\n**Open source. Clear milestones. On-chain rewards.**\n\n" +
		link("Bounties", route("")) + " · " + link("Leaderboard", route("leaderboard")) + " · " + link("Create bounty", tx("CreateBounty")) + "\n\n---\n\n"
}

func rating(r reputation) string {
	if r.RatingCount == 0 {
		return "—"
	}
	// Repeated subtraction computes one fractional digit without multiplication
	// overflow, even when lifetime counters approach int64 limits.
	whole := r.RatingSum / r.RatingCount
	rem := r.RatingSum % r.RatingCount
	digit := int64(0)
	carry := int64(0)
	for i := 0; i < 10; i++ {
		if carry >= r.RatingCount-rem {
			carry -= r.RatingCount - rem
			digit++
		} else {
			carry += rem
		}
	}
	return number(whole) + "." + number(digit) + " / 5"
}

func bountyRow(b *bounty) string {
	return "| [" + sanitize.TableCell("#"+number(b.ID)+" · "+b.Title) + "](" + sanitize.URL(route("bounty/"+number(b.ID))) + ") | " + gnot(b.Escrow) + " | " + b.Status + " | " + b.Difficulty + " | " + sanitize.TableCell(b.Tags) + " | " + number(b.Deadline) + " |\n"
}

func tableHeader() string {
	return "| Milestone | Escrow | Status | Difficulty | Tags | Deadline block |\n| :--- | ---: | :--- | :--- | :--- | ---: |\n"
}

func dashboard(q url.Values) string {
	status := q.Get("status")
	if status == "" {
		status = "open"
	}
	tag := q.Get("tag")
	after, _ := strconv.ParseInt(q.Get("after"), 10, 64)
	if after < 0 || after >= maxInt {
		after = 0
	}
	out := "## Put your next contribution on the board\n\n" +
		"| Locked in escrow | Paid to builders | Milestones completed |\n| ---: | ---: | ---: |\n| **" + gnot(locked) + "** | **" + gnot(paid) + "** | **" + number(completed) + "** |\n\n" +
		"> Each bounty is one funded milestone. A maintainer selects a contributor, reviews a PR, and releases the full reward in one transaction.\n\n"
	for _, s := range []string{"open", "assigned", "submitted", "revision", "paid", "cancelled"} {
		out += link(s, route("?status="+s)) + " · "
	}
	out += "\n\n### " + sanitize.InlineText(strings.ToUpper(status)) + " milestones\n\n"
	if tag != "" {
		out += "Tag: **" + sanitize.InlineText(tag) + "** · " + link("Clear tag", route("?status="+url.QueryEscape(status))) + "\n\n"
	}
	out += tableHeader()
	count := 0
	scanned := 0
	last := int64(0)
	prefix := status + "/"
	statusIndex.Iterate(prefix+idKey(after+1), prefix+"~", func(_ string, v any) bool {
		b := get(v.(int64))
		scanned++
		last = b.ID
		if tag == "" || strings.Contains(","+b.Tags+",", ","+tag+",") {
			out += bountyRow(b)
			count++
		}
		return count >= pageSize || scanned >= 200
	})
	if count == 0 {
		out += "\n**No matching milestones on this page.** " + link("Fund the next contribution", tx("CreateBounty")) + ".\n"
	}
	if last > 0 {
		out += "\n" + link("Next page →", route("?status="+url.QueryEscape(status)+"&tag="+url.QueryEscape(tag)+"&after="+number(last))) + "\n"
	}
	out += "\n### How it works\n\n1. **Fund** a concrete open-source milestone with GNOT.\n2. **Apply** and get selected by the maintainer.\n3. **Ship** a PR, respond to review, and receive the full escrow.\n\n" +
		"Block **" + number(runtime.ChainHeight()) + "** · Amounts shown to six decimals · 1 GNOT = 1,000,000 ugnot\n"
	return out
}

func detail(id int64) string {
	v := bounties.Get(idKey(id))
	if v == nil {
		return "## Bounty not found\n"
	}
	b := v.(*bounty)
	out := "## #" + number(id) + " · " + sanitize.InlineText(b.Title) + "\n\n**" + strings.ToUpper(b.Status) + "** · " + b.Difficulty + " · " + gnot(b.Escrow) + " in escrow\n\n" +
		link("Repository", b.Repo) + " · " + link("Issue / milestone specification", b.Issue) + "\n\n" +
		"| Milestone ledger | Value |\n| :--- | :--- |\n| Maintainer | " + link(string(b.Owner), route("u/"+string(b.Owner))) + " |\n| Total funded | " + gnot(b.Funded) + " |\n| Available escrow | " + gnot(b.Escrow) + " |\n| Deadline block | " + number(b.Deadline) + " |\n| Selected contributor | " + sanitize.TableCell(string(b.Assigned)) + " |\n| Paid contributor | " + sanitize.TableCell(string(b.Winner)) + " |\n\n"
	for _, t := range strings.Split(b.Tags, ",") {
		out += link("#"+t, route("?tag="+t)) + " "
	}
	if b.Revision != "" {
		out += "\n\n### Maintainer review\n\n> " + sanitize.InlineText(b.Revision) + "\n"
	}
	if b.Status != "paid" && b.Status != "cancelled" {
		out += "\n\n### Take the next step\n\n"
		if runtime.ChainHeight() < b.Deadline {
			out += link("Apply / submit PR", tx("ApplyOrSubmit", "id", number(id))) + " · "
			if b.Status == "open" {
				out += link("Top up escrow", tx("AddFunding", "id", number(id))) + " · "
			}
			if b.Status == "submitted" {
				out += link("Request revision", tx("RequestRevision", "id", number(id))) + " · "
			}
		}
		if b.Status == "submitted" {
			out += link("Review & release payout", tx("ApproveAndPayout", "id", number(id))) + " · "
		}
		if b.Assigned == "" || runtime.ChainHeight() >= b.Deadline {
			out += link("Refund to maintainer", tx("CancelBounty", "id", number(id)))
		}
		out += "\n\nTransactions require your wallet signature. Maintainer actions enforce ownership on-chain. An assigned milestone can be refunded at its deadline; agree review timelines before starting.\n"
	}
	out += "\n### Contributors & submissions\n\n"
	if len(b.Applicants) == 0 {
		return out + "Be the first to apply. Include your approach and a PR link when ready.\n"
	}
	for _, a := range b.Applicants {
		out += "#### " + link(string(a.Contributor), route("u/"+string(a.Contributor))) + "\n\n> " + sanitize.InlineText(a.Note) + "\n\n"
		if a.PR != "" {
			out += link("Review pull request", a.PR) + "\n\n"
		}
		if b.Status == "open" && runtime.ChainHeight() < b.Deadline {
			out += link("Select contributor", tx("Assign", "id", number(id), "contributor", string(a.Contributor))) + "\n\n"
		}
	}
	return out
}

func leaderboard() string {
	out := "## Builders who ship\n\nRanked by completed milestones, then total GNOT earned. Ratings are maintainer feedback, and each rating comes from a paid milestone.\n\n| Rank | Contributor | Completed | Earned | Streak | Rating |\n| ---: | :--- | ---: | ---: | ---: | ---: |\n"
	i := 0
	rankings.ReverseIterate("", "", func(_ string, v any) bool {
		i++
		r := rep(v.(address))
		out += "| " + strconv.Itoa(i) + " | " + link(string(r.Address), route("u/"+string(r.Address))) + " | " + number(r.Completed) + " | " + gnot(r.Earned) + " | " + number(r.Streak) + " | " + rating(r) + " |\n"
		return i >= 50
	})
	if i == 0 {
		out += "\nThe first paid milestone starts the leaderboard.\n"
	}
	return out
}

func profile(who string, q url.Values) string {
	// Reject malformed public addresses before using them in links or AVL ranges.
	if len(who) != 40 || !strings.HasPrefix(who, "g1") || sanitize.BechString(who, "g") == "" {
		return "## Invalid profile address\n"
	}
	r := rep(address(who))
	out := "## Contributor profile\n\n" + sanitize.InlineCode(who) + "\n\n| Completed | Earned | Win streak | Maintainer rating |\n| ---: | ---: | ---: | ---: |\n| " + number(r.Completed) + " | " + gnot(r.Earned) + " | " + number(r.Streak) + " | " + rating(r) + " |\n\n### Contribution & maintainer history\n\n" + tableHeader()
	after, _ := strconv.ParseInt(q.Get("after"), 10, 64)
	if after < 0 || after >= maxInt {
		after = 0
	}
	i := 0
	last := int64(0)
	historyIndex.Iterate(who+"/"+idKey(after+1), who+"/~", func(_ string, v any) bool {
		id := v.(int64)
		out += bountyRow(get(id))
		last = id
		i++
		return i >= pageSize
	})
	if i == 0 {
		out += "\nNo milestone history on this page.\n"
	}
	if last > 0 {
		out += "\n" + link("Next page →", route("u/"+who+"?after="+number(last))) + "\n"
	}
	return out
}

// Render is pure, bounded, zero-JavaScript markdown for gnoweb.
func Render(path string) string {
	if len(path) > 1024 {
		return shell() + "## Route too long\n"
	}
	parts := strings.SplitN(path, "?", 2)
	path = strings.Trim(parts[0], "/")
	q := url.Values{}
	if len(parts) == 2 {
		q, _ = url.ParseQuery(parts[1])
	}
	out := shell()
	if path == "" {
		return out + dashboard(q)
	}
	if path == "leaderboard" {
		return out + leaderboard()
	}
	if strings.HasPrefix(path, "bounty/") {
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "bounty/"), 10, 64)
		if err != nil || id <= 0 {
			return out + "## Bounty not found\n"
		}
		return out + detail(id)
	}
	if strings.HasPrefix(path, "u/") {
		return out + profile(strings.TrimPrefix(path, "u/"), q)
	}
	return out + "## Page not found\n\n" + link("Back to bounties", route("")) + "\n"
}

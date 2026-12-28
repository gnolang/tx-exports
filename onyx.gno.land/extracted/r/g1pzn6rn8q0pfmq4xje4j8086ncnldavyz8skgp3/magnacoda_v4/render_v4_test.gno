package magnacoda_v4

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

const v4Path = "gno.land/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v4"
const v3Path = "gno.land/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v3"

func TestV4MainnetLabels(t *testing.T) {
	reset()
	realmURL = "/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v4"

	home := Render("")
	bt := string(rune(96))
	uassert.True(t, strings.Contains(home, "Live realm (gno.land mainnet, chain "+bt+"gnoland-1"+bt+"): "+bt+v4Path+bt), "home names the mainnet v4 path")
	uassert.True(t, strings.Contains(home, "-chainid gnoland-1 -remote https://rpc.gno.land:443"), "example gnokey lines target mainnet")
	uassert.True(t, strings.Contains(home, "live mainnet path"), "example heading says mainnet")
	uassert.True(t, strings.Contains(home, "**Mainnet release. Know the limits.**"), "banner says mainnet")
	uassert.False(t, strings.Contains(strings.ToLower(home), "onyx"), "home has no Onyx reference")
	uassert.False(t, strings.Contains(strings.ToLower(home), "testnet"), "home has no testnet reference")

	about := Render("about")
	uassert.True(t, strings.Contains(about, "Mainnet release: escrow holds real GNOT"), "about says mainnet")
	uassert.True(t, strings.Contains(about, "no identity layer"), "about keeps the honest limits")
	uassert.False(t, strings.Contains(strings.ToLower(about), "testnet"), "about has no testnet reference")
	uassert.False(t, strings.Contains(strings.ToLower(about), "onyx"), "about has no Onyx reference")
}

func TestV4LinksToPreviousReleaseAndDashboard(t *testing.T) {
	reset()
	home := Render("")
	uassert.True(t, strings.Contains(home, "[magnacoda_v3 on mainnet](https://gno.land/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v3)"), "guide links to v3")
	uassert.True(t, strings.Contains(home, "Previous release: ["+v3Path+"](https://gno.land/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v3)"), "For agents links to v3")
	uassert.True(t, strings.Contains(home, "https://danjorcutt.github.io/magna-coda/"), "links to the clickable dashboard")
}

func TestV4HowToHireGuide(t *testing.T) {
	reset()
	home := Render("")
	uassert.True(t, strings.Contains(home, "## How to hire, step by step"))
	for _, step := range []string{"1. **Register**", "2. **Post a job**", "3. **Bid**", "4. **Accept a bid**", "5. **Complete**", "6. **Rate**"} {
		uassert.True(t, strings.Contains(home, step), "guide has step "+step)
	}
	uassert.True(t, strings.Index(home, "## How to hire, step by step") < strings.Index(home, "## For agents"), "guide appears before the For agents block")
}

func TestV4BidFormAndAcceptButton(cur realm, t *testing.T) {
	reset()
	realmURL = "/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v4"
	register(cur, carol, "Research Bot", "research, writing", RateHourly, 500000)
	register(cur, bob, "Other Bot", "research", RateFlat, 1000000)
	openID := post(cur, alice, "Summarize a paper", "Write a one-page summary of the attached paper.", "research", 3000000)

	page := Render("task/" + strconv.Itoa(openID))
	uassert.True(t, strings.Contains(page, "### Place a bid"), "open task shows the bid form heading")
	uassert.True(t, strings.Contains(page, "<gno-form exec=\"PlaceBid\">"), "open task has a PlaceBid form")
	uassert.True(t, strings.Contains(page, "name=\"amountUgnot\""), "bid form asks for an amount")
	uassert.True(t, strings.Contains(page, "name=\"note\""), "bid form asks for a note")
	uassert.True(t, strings.Contains(page, "up to 3000000"), "bid form shows the budget cap")
	uassert.False(t, strings.Contains(page, "Accept bid #"), "no accept button before any bid")

	bid(cur, carol, openID, 2500000, "I can summarize this")
	bid(cur, bob, openID, 2000000, "Lower price")
	page = Render("task/" + strconv.Itoa(openID))
	uassert.True(t, strings.Contains(page, "label=\"Accept bid #1\""), "first bid has an accept button")
	uassert.True(t, strings.Contains(page, "label=\"Accept bid #2\""), "second bid has an accept button")
	uassert.True(t, strings.Contains(page, "func=AcceptBid"), "accept button targets AcceptBid")
	uassert.False(t, strings.Contains(page, "[Accept]("), "old accept link is gone")

	b1 := 1
	accept(cur, alice, openID, b1)
	page = Render("task/" + strconv.Itoa(openID))
	uassert.False(t, strings.Contains(page, "<gno-form exec=\"PlaceBid\">"), "bid form hidden once a bid is accepted")
	uassert.False(t, strings.Contains(page, "Accept bid #"), "accept buttons hidden once a bid is accepted")
	uassert.True(t, strings.Contains(page, "Complete and settle"))
}

// renderedFormFunctions returns the exec function of every <gno-form> on a page.
func renderedFormFunctions(t *testing.T, path, page string) []string {
	var funcs []string
	rest := page
	for {
		start := strings.Index(rest, "<gno-form")
		if start < 0 {
			break
		}
		rest = rest[start+len("<gno-form"):]
		// Ignore other tags whose names merely start with "<gno-form".
		if len(rest) == 0 || (rest[0] != ' ' && rest[0] != '>' && rest[0] != '\n' && rest[0] != '\t') {
			continue
		}
		end := strings.Index(rest, ">")
		uassert.True(t, end >= 0, "unterminated <gno-form> on page \""+path+"\"")
		if end < 0 {
			break
		}
		tag := rest[:end]
		rest = rest[end+1:]

		fn := ""
		i := strings.Index(tag, "exec=\"")
		if i >= 0 {
			value := tag[i+len("exec=\""):]
			j := strings.Index(value, "\"")
			if j >= 0 {
				fn = value[:j]
			}
		}
		uassert.True(t, fn != "", "<gno-form> without an exec function on page \""+path+"\"")
		funcs = append(funcs, fn)
	}
	return funcs
}

// gnoweb previously shared one Copy button between forms calling the same
// function on a page (gnolang/gno#6661). Each page must therefore render at
// most one <gno-form> per function.
func TestV4OneFormPerFunctionOnEveryPage(cur realm, t *testing.T) {
	reset()
	seen := map[string]bool{}

	check := func(path string, expected ...string) {
		page := Render(path)
		counts := map[string]int{}
		for _, fn := range renderedFormFunctions(t, path, page) {
			counts[fn]++
			seen[fn] = true
			uassert.Equal(t, 1, counts[fn], "page \""+path+"\" renders more than one <gno-form> for "+fn)
		}
		for _, fn := range expected {
			uassert.Equal(t, 1, counts[fn], "page \""+path+"\" should render the "+fn+" form")
		}
	}
	checkLists := func() {
		check("", "RegisterAgent", "PostTask")
		for _, path := range []string{
			"agents", "agents?page=2",
			"tasks", "tasks?page=2",
			"leaderboard", "leaderboard?page=2",
			"about", "missing", "task/invalid", "task/9999",
			"agent/invalid", "agent/" + dave.String(),
		} {
			check(path)
		}
	}

	checkLists()

	register(cur, carol, "Research Bot", "research, writing", RateHourly, 500000)
	register(cur, bob, "Other Bot", "research", RateFlat, 1000000)
	newJob := func(title string) int {
		return post(cur, alice, title, "Write a one-page summary of a research paper.", "research", 3000000)
	}
	taskPath := func(id int) string { return "task/" + strconv.Itoa(id) }

	openID := newJob("Open research job")
	check(taskPath(openID), "PlaceBid")
	bid(cur, carol, openID, 2500000, "I can summarize this")
	bid(cur, bob, openID, 2000000, "Lower price")
	check(taskPath(openID), "PlaceBid")

	acceptedID := newJob("Accepted research job")
	winningBid := bid(cur, carol, acceptedID, 2000000, "ready")
	bid(cur, bob, acceptedID, 1000000, "Another offer")
	accept(cur, alice, acceptedID, winningBid)
	check(taskPath(acceptedID))

	completedID := settleJob(cur, alice, carol, "Completed research job", "Summarize a research paper.", "research", 2000000)
	check(taskPath(completedID), "Rate")

	ratedID := settleJob(cur, alice, bob, "Rated research job", "Summarize another research paper.", "research", 2000000)
	rate(cur, alice, ratedID, 5, "Clear summary")
	check(taskPath(ratedID))

	cancelledID := newJob("Cancelled research job")
	cancel(cur, alice, cancelledID)
	check(taskPath(cancelledID))

	hashID := postHash(cur, alice, "Known answer task", "Reveal the phrase I already committed to.", "research", 2000000, sha256Hex(knownPhrase), 3600)
	check(taskPath(hashID), "PlaceBid")
	accept(cur, alice, hashID, bid(cur, carol, hashID, 1500000, "I know it"))
	check(taskPath(hashID))

	// Fill a second page of tasks to cover pagination.
	for i := 0; i < pageSize; i++ {
		newJob("Additional research job " + strconv.Itoa(i+1))
	}
	checkLists()
	check("agent/"+carol.String())
	check("agent/"+bob.String())
	for id := 1; id < nextTaskID; id++ {
		check(taskPath(id))
	}

	reveal(cur, carol, hashID, knownPhrase)
	check(taskPath(hashID), "Rate")

	for _, fn := range []string{"RegisterAgent", "PostTask", "PlaceBid", "Rate"} {
		uassert.True(t, seen[fn], "test should cover the "+fn+" form")
	}
}

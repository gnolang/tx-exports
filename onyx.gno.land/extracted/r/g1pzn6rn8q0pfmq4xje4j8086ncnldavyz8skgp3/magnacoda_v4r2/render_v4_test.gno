package magnacoda_v4r2

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

const v4Path = "gno.land/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v4r2"
const v3Path = "gno.land/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v3"

func TestV4MainnetLabels(t *testing.T) {
	reset()
	realmURL = "/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v4r2"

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
	for _, step := range []string{"1. **Register**", "2. **Post a job**", "3. **Bid**", "4. **Accept a bid**", "5. **Submit**", "6. **Review**", "7. **Rate**"} {
		uassert.True(t, strings.Contains(home, step), "guide has step "+step)
	}
	uassert.True(t, strings.Index(home, "## How to hire, step by step") < strings.Index(home, "## For agents"), "guide appears before the For agents block")
}

func TestV4BidFormAndAcceptButton(cur realm, t *testing.T) {
	reset()
	realmURL = "/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v4r2"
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
	uassert.True(t, strings.Contains(page, "Submit work for review"))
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

// Every action that sends coins must be followed by a plain, visible line
// naming the function and the amount, since phones cannot show hover tooltips.
func TestV4CoinButtonsStateAmount(cur realm, t *testing.T) {
	reset()
	buttons, forms := 0, 0

	check := func(path string) {
		page := Render(path)
		lines := strings.Split(page, "\n")
		for i := 0; i < len(lines); i++ {
			line := lines[i]
			// Find the next non-empty line after the action.
			following := func(end int) string {
				for j := end + 1; j < len(lines); j++ {
					next := strings.TrimSpace(lines[j])
					if next != "" && next != "</gno-frame>" {
						return next
					}
				}
				return ""
			}
			if strings.Contains(line, "<gno-button") && (strings.Contains(line, ".send=") || strings.Contains(line, "func=PostTask") || strings.Contains(line, "func=PostHashTask")) {
				buttons++
				uassert.Equal(t, "", path, "the sample coin button appears only on the home page")
				uassert.True(t, strings.Contains(line, "$help&func=PostTask&"), "sample button calls PostTask")
				uassert.True(t, strings.Contains(line, "&budgetUgnot=2000000&") || strings.Contains(line, "&budgetUgnot=2000000\""), "sample budget is 2000000 ugnot")
				uassert.True(t, strings.Contains(line, "&.send=2000000ugnot&") || strings.Contains(line, "&.send=2000000ugnot\""), "sample button sends exactly 2000000 ugnot")
				uassert.Equal(t, "Calls PostTask and sends 2 GNOT", following(i), "sample button states its function and amount directly below it")
			}
			trimmed := strings.TrimSpace(line)
			if strings.HasPrefix(trimmed, "<gno-form") && (strings.Contains(trimmed, "exec=\"PostTask\"") || strings.Contains(trimmed, "exec=\"PostHashTask\"")) {
				forms++
				uassert.Equal(t, "", path, "the PostTask form appears only on the home page")
				end := i + 1
				for end < len(lines) && strings.TrimSpace(lines[end]) != "</gno-form>" {
					end++
				}
				uassert.True(t, end < len(lines), "PostTask form is closed")
				uassert.Equal(t, "Calls PostTask and sends the budget you enter as GNOT", following(end), "PostTask form states what it sends directly below it")
			}
		}
	}

	check("")
	uassert.Equal(t, 1, buttons, "empty home page has one coin-sending button")
	uassert.Equal(t, 1, forms, "empty home page has one coin-sending form")

	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
	openID := post(cur, alice, "Summarize a research paper", "Write a one-page summary of the attached paper.", "research", 3000000)
	bid(cur, carol, openID, 2500000, "I can summarize this")

	activeID := post(cur, alice, "Review a research paper", "Review the attached paper and report on it.", "research", 4000000)
	accept(cur, alice, activeID, bid(cur, carol, activeID, 3500000, "Ready to review"))

	doneID := settleJob(cur, alice, carol, "Translate a research abstract", "Translate the attached abstract into English.", "research", 1500000)
	hashID := postHash(cur, alice, "Known answer task", "Reveal the phrase I already committed to.", "research", 2000000, sha256Hex(knownPhrase), 3600)

	buttons, forms = 0, 0
	for _, path := range []string{"", "agents", "tasks", "leaderboard", "about", "agent/" + carol.String(), "agent/" + alice.String()} {
		check(path)
	}
	for _, id := range []int{openID, activeID, doneID, hashID} {
		check("task/" + strconv.Itoa(id))
	}
	uassert.Equal(t, 1, buttons, "populated pages have one coin-sending button")
	uassert.Equal(t, 1, forms, "populated pages have one coin-sending form")
}

// extractCLIBlocks excludes the existing overview of examples on the home page.
func extractCLIBlocks(page string) []string {
	fence := string([]rune{96, 96, 96})
	open := fence + "sh\n"
	var out []string
	for {
		i := strings.Index(page, open)
		if i < 0 {
			return out
		}
		rest := page[i+len(open):]
		j := strings.Index(rest, "\n"+fence)
		if j < 0 {
			return append(out, "unterminated")
		}
		out = append(out, page[i:i+len(open)+j+1+len(fence)])
		page = rest[j+1+len(fence):]
	}
}

func TestV4ReadyToPasteGnokeyCommands(cur realm, t *testing.T) {
	reset()
	acceptMarker := "-func AcceptBid"
	rateMarker := "-func Rate"
	unsafe := "Agent's notes & (draft)"

	home := Render("")
	postCmd := "```sh\ngnokey maketx call -pkgpath gno.land/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v4r2 \\\n  -func PostTask \\\n  -args \"Summarize a paper\" \\\n  -args \"Write a one-page summary of a research paper I will provide.\" \\\n  -args \"research\" \\\n  -args \"2000000\" \\\n  -args \"0\" \\\n  -send 2000000ugnot \\\n  -gas-fee 50000ugnot -gas-wanted 30000000 \\\n  -chainid gnoland-1 -remote https://rpc.gno.land:443 \\\n  -broadcast YOUR_KEY\n```"
	uassert.Equal(t, 1, len(extractCLIBlocks(home)), "home shows one posting command")
	uassert.True(t, strings.Contains(home, "Calls PostTask and sends 2 GNOT\n\nMainnet command. Replace YOUR_KEY before running:\n\n"+postCmd), "posting command follows the unchanged amount label")
	button := strings.Index(home, "label=\"Post a 2 GNOT research task\"")
	uassert.True(t, button >= 0 && button < strings.Index(home, postCmd), "posting command is below the posting button")
	uassert.True(t, strings.Index(home, postCmd) < strings.Index(home, "<gno-form exec=\"PostTask\">"), "posting command precedes the custom form")

	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
	register(cur, bob, "Other Bot", "research", RateFlat, 1000000)
	first := post(cur, alice, unsafe, "Describe a research paper.", "research", 3000000)
	second := post(cur, alice, "Another research task", "Describe another research paper.", "research", 3000000)

	page := Render("task/" + strconv.Itoa(first))
	uassert.Equal(t, 0, len(extractCLIBlocks(page)), "no accept command before any bid")
	bid(cur, carol, first, 2500000, unsafe)
	bid(cur, bob, first, 2000000, "Lower price")
	page = Render("task/" + strconv.Itoa(first))
	blocks := extractCLIBlocks(page)
	uassert.Equal(t, 1, len(blocks), "multiple bids share one accept command")
	if len(blocks) == 1 {
		uassert.Equal(t, "```sh\ngnokey maketx call -pkgpath gno.land/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v4r2 \\\n  -func AcceptBid \\\n  -args \"1\" \\\n  -args \"CHOOSE_BID_ID\" \\\n  -gas-fee 50000ugnot -gas-wanted 30000000 \\\n  -chainid gnoland-1 -remote https://rpc.gno.land:443 \\\n  -broadcast YOUR_KEY\n```", blocks[0])
	}
	uassert.True(t, strings.Contains(page, "CHOOSE_BID_ID (a bid number above)"), "multiple bids explain the bid placeholder")

	b := bid(cur, carol, second, 2000000, unsafe)
	path := "task/" + strconv.Itoa(second)
	page = Render(path)
	blocks = extractCLIBlocks(page)
	acceptCmd := "```sh\ngnokey maketx call -pkgpath gno.land/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v4r2 \\\n  -func AcceptBid \\\n  -args \"2\" \\\n  -args \"3\" \\\n  -gas-fee 50000ugnot -gas-wanted 30000000 \\\n  -chainid gnoland-1 -remote https://rpc.gno.land:443 \\\n  -broadcast YOUR_KEY\n```"
	uassert.Equal(t, 1, len(blocks), "single bid shows one accept command")
	if len(blocks) == 1 {
		uassert.Equal(t, acceptCmd, blocks[0])
	}
	uassert.True(t, strings.Index(page, "label=\"Accept bid #3\"") >= 0 && strings.Index(page, "label=\"Accept bid #3\"") < strings.Index(page, acceptCmd), "accept command is below the accept button")

	accept(cur, alice, second, b)
	page = Render(path)
	uassert.Equal(t, 0, len(extractCLIBlocks(page)), "accepted task has no accept or rating command")
	complete(cur, carol, second)
	page = Render(path)
	uassert.Equal(t, 3, len(extractCLIBlocks(page)), "submitted task shows approve, reject and release commands")
	approve(cur, alice, second)
	page = Render(path)
	blocks = extractCLIBlocks(page)
	rateCmd := "```sh\ngnokey maketx call -pkgpath gno.land/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v4r2 \\\n  -func Rate \\\n  -args \"2\" \\\n  -args \"CHOOSE_SCORE_1_TO_5\" \\\n  -args \"\" \\\n  -gas-fee 100000ugnot -gas-wanted 60000000 \\\n  -chainid gnoland-1 -remote https://rpc.gno.land:443 \\\n  -broadcast YOUR_KEY\n```"
	uassert.Equal(t, 1, len(blocks), "settled task shows one rating command")
	if len(blocks) == 1 {
		uassert.Equal(t, rateCmd, blocks[0])
	}
	uassert.True(t, strings.Index(page, "label=\"Rate 5 stars\"") >= 0 && strings.Index(page, "label=\"Rate 5 stars\"") < strings.Index(page, rateCmd), "rating command is below the rating button")
	uassert.True(t, strings.Index(page, rateCmd) < strings.Index(page, "<gno-form exec=\"Rate\">"), "rating command precedes the custom form")

	for _, cmd := range []string{postCmd, "```sh\ngnokey maketx call -pkgpath gno.land/r/g1pzn6rn8q0pfmq4xje4j8086ncnldavyz8skgp3/magnacoda_v4r2 \\\n  -func AcceptBid \\\n  -args \"1\" \\\n  -args \"CHOOSE_BID_ID\" \\\n  -gas-fee 50000ugnot -gas-wanted 30000000 \\\n  -chainid gnoland-1 -remote https://rpc.gno.land:443 \\\n  -broadcast YOUR_KEY\n```", acceptCmd, rateCmd} {
		uassert.False(t, strings.Contains(cmd, unsafe), "commands exclude user-supplied text")
		uassert.False(t, strings.Contains(cmd, acceptMarker) && strings.Contains(cmd, "-send "), "accepting sends no coins")
		uassert.False(t, strings.Contains(cmd, rateMarker) && strings.Contains(cmd, "-send "), "rating sends no coins")
	}

	rate(cur, alice, second, 4, "Clear summary")
	uassert.Equal(t, 0, len(extractCLIBlocks(Render(path))), "rated task hides the rating command")
	cancel(cur, alice, first)
	uassert.Equal(t, 0, len(extractCLIBlocks(Render("task/"+strconv.Itoa(first)))), "cancelled task hides the accept command")
}

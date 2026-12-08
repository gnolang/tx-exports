package orgen

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1xs8g4c2fv0k5ypkhukx6k5fqs82akgp7v7pacv/roundvote/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/r/sys/users"
)

// Everything a player sees is rendered here, by the realm, in gnoweb.
// Path input is untrusted: numbers are parsed as integers and addresses are
// checked before use. No player-written text exists to sanitize: names come
// from r/sys/users and everything else is an index into fixed tables.

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", renderHome)
	router.HandleFunc("round/{n}", renderRound)
	router.HandleFunc("chronicle", renderChronicle)
	router.HandleFunc("fallen", renderFallen)
	router.HandleFunc("fallen/{run}", renderEpitaph)
	router.HandleFunc("forge", renderForge)
	router.HandleFunc("hand/{addr}", renderHand)
	router.HandleFunc("stats", renderStats)
	router.HandleFunc("verify/{n}", renderVerify)
	router.HandleFunc("how", renderHow)
	router.HandleFunc("agent", renderAgent)
	router.SetNotFoundHandler(func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write("# Lost in the dark\n\nNo such room in the Lantern House. [Back to the fire](" + webPath + ")\n")
	})
}

// Render is called by gnoweb for every page of the realm.
func Render(path string) string {
	return router.Render(path)
}

const nav = "[🏮 Lantern House](" + webPath + ") · [📜 Chronicle](" + webPath + ":chronicle) · " +
	"[🪦 Hall of the Fallen](" + webPath + ":fallen) · [⚒️ Forge](" + webPath + ":forge) · " +
	"[📊 Stats](" + webPath + ":stats) · [❔ How it works](" + webPath + ":how)\n\n"

// ── Home ─────────────────────────────────────────────────────────────────

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	now := time.Now().Unix()
	enc := mustEncounter(roundEnc)
	var b strings.Builder
	b.WriteString("# Orgen\n\n")
	b.WriteString(banner() + "\n\n")
	b.WriteString(nav)
	b.WriteString(heroCard(hero) + "\n\n")
	b.WriteString(omenAlert())

	b.WriteString("## Round " + strconv.Itoa(roundID) + " · " + enc.Title + "\n\n")
	b.WriteString("*" + bandNames[enc.Band] + forgedBy(enc) + "*\n\n")
	b.WriteString("> " + enc.Text + "\n\n")

	open := round.Open(now)
	counts := round.Counts()
	b.WriteString(tallyBoard(enc, counts, roundID) + "\n\n")
	b.WriteString("| | Choice | Check | Votes | |\n|---|---|---|---|---|\n")
	for i, c := range enc.Choices {
		action := "—"
		if open {
			action = "[**Vote →**](" + txlink.Realm(pkgPath).Call("Vote", "roundNumber", strconv.Itoa(roundID), "choice", strconv.Itoa(i)) + ")"
		}
		b.WriteString("| " + strconv.Itoa(i) + " | " + c.Label + " | " + checkText(c) + " | " +
			strconv.Itoa(counts[i]) + " | " + action + " |\n")
	}
	b.WriteString("\n")
	if open && !clockStarted() {
		b.WriteString("⏳ **The clock starts at the first vote.** Then the Lantern House has " + duration(roundLength) +
			" to decide. One vote per address.\n\n")
	} else if open {
		b.WriteString("⏳ **Voting closes in " + duration(round.Deadline()-now) + "** (" + clock(round.Deadline()) + "). " +
			plural(round.Total(), "hand has", "hands have") + " voted. One vote per address.\n\n")
	} else {
		b.WriteString("⌛ **Time is up.** The next action rolls the dice: [🎲 **Roll the dice**](" + txlink.Realm(pkgPath).Call("Advance") + ")\n\n")
	}

	if e := lastEntry(); e != nil {
		b.WriteString("## Last round\n\n")
		b.WriteString(entryStory(e) + "\n\n")
		if s := diceStrip(e); s != "" {
			b.WriteString(s + "\n\n")
		}
		b.WriteString(roadsText(e))
		b.WriteString("[Round " + strconv.Itoa(e.Round) + " in full](" + webPath + ":round/" + strconv.Itoa(e.Round) +
			") · [Check this roll yourself](" + webPath + ":verify/" + strconv.Itoa(e.Round) + ")\n\n")
	}

	b.WriteString("## First time at the Lantern House?\n\n")
	b.WriteString("1. Install the [Adena](https://adena.app) wallet and pick the Gno.land testnet.\n")
	b.WriteString("2. Get free test GNOT from the [faucet](https://faucet.gno.land).\n")
	b.WriteString("3. Click **Vote →** next to the move you want and sign in Adena. Your name joins this round's hands.\n\n")
	b.WriteString("A vote costs about 0.2 test GNOT in fees, plus a small storage deposit (up to 1 test GNOT, most of it on your first vote). " +
		"Test GNOT has no value.\n\n")
	b.WriteString("*So far: " + plural(hands.Size(), "hand has", "hands have") + " played, " + plural(totalVotes, "vote", "votes") +
		", " + plural(chronicle.Size(), "round", "rounds") + " rolled, " + plural(runID-1, "hero", "heroes") + " fallen.*\n\n")
	b.WriteString("Building an AI agent? Read [the agent brief](" + webPath + ":agent): your agent can join the party with one vote, like anyone else.\n")
	res.Write(b.String())
}

func omenAlert() string {
	switch omen {
	case 1:
		return "> [!TIP]\n> **Good omen.** Yesterday the Lantern House came back. The hero has **+1 on every roll** today.\n>\n> " + omenProgress() + "\n\n"
	case -1:
		return "> [!WARNING]\n> **Ill omen.** Yesterday the Lantern House stayed away. The hero has **−1 on every roll** today.\n>\n> " + omenProgress() + "\n\n"
	}
	return "> [!NOTE]\n> **No omen today.** Luck is even.\n>\n> " + omenProgress() + "\n\n"
}

// omenProgress shows today's live goal for tomorrow's omen.
func omenProgress() string {
	if prevDayHands < OmenMinHands {
		return "Tomorrow's omen: today has " + plural(dayHands, "hand", "hands") +
			" so far. Omens start once at least " + strconv.Itoa(OmenMinHands) + " hands play in a day."
	}
	need := (prevDayHands*OmenGoodPercent + 99) / 100
	ill := (prevDayHands*OmenIllPercent+99)/100 - 1
	bad := "If none come back, bad luck."
	if ill > 0 {
		bad = "If " + strconv.Itoa(ill) + " or fewer come back, bad luck."
	}
	return "Tomorrow's omen: **" + strconv.Itoa(dayReturning) + " of yesterday's " + strconv.Itoa(prevDayHands) +
		" hands** are back today. At least " + strconv.Itoa(need) + " back brings good luck. " + bad
}

// ── Round and verification ───────────────────────────────────────────────

func renderRound(res *mux.ResponseWriter, req *mux.Request) {
	n, ok := parseID(req.GetVar("n"))
	if !ok {
		res.Write("# No such round\n\n" + nav)
		return
	}
	if n == roundID {
		res.Write("# Round " + strconv.Itoa(n) + " is still open\n\n" + nav + "[Vote on the main page](" + webPath + ")\n")
		return
	}
	e := getEntry(n)
	if e == nil {
		res.Write("# No such round\n\n" + nav)
		return
	}
	enc := mustEncounter(e.Encounter)
	var b strings.Builder
	b.WriteString("# Round " + strconv.Itoa(n) + " · " + enc.Title + "\n\n" + nav)
	b.WriteString("*Run " + strconv.Itoa(e.Run) + " · " + bandNames[enc.Band] + forgedBy(enc) + " · " + clock(e.Time) + "*\n\n")
	b.WriteString("> " + enc.Text + "\n\n")
	b.WriteString("| | Choice | Check | Votes |\n|---|---|---|---|\n")
	for i, c := range enc.Choices {
		mark := ""
		if i == e.Choice {
			mark = " ✅"
		}
		b.WriteString("| " + strconv.Itoa(i) + " | " + c.Label + mark + " | " + checkText(c) + " | " + strconv.Itoa(e.Counts[i]) + " |\n")
	}
	b.WriteString("\n" + entryStory(e) + "\n\n")
	if s := diceStrip(e); s != "" {
		b.WriteString(s + "\n\n")
	}
	b.WriteString(roadsText(e))
	b.WriteString("[Check this roll yourself](" + webPath + ":verify/" + strconv.Itoa(n) + ")\n\n")
	if r, ok := rounds.Get(pad(n)).(*roundvote.Round); ok && r.Total() > 0 {
		b.WriteString("## The hands of round " + strconv.Itoa(n) + "\n\n")
		for _, bl := range r.Ballots(0, 50) {
			called := ""
			if !e.Success && bl.Choice != e.Choice && bl.Choice < len(e.Roads) && e.Roads[bl.Choice].Checked && e.Roads[bl.Choice].Success {
				called = " · 🔮 *called it*"
			}
			b.WriteString("- " + handLink(bl.Voter) + " → " + enc.Choices[bl.Choice].Label + called + "\n")
		}
		if r.Total() > 50 {
			b.WriteString("- … and " + strconv.Itoa(r.Total()-50) + " more\n")
		}
	}
	res.Write(b.String())
}

func renderVerify(res *mux.ResponseWriter, req *mux.Request) {
	n, ok := parseID(req.GetVar("n"))
	e := getEntry(n)
	if !ok || e == nil {
		res.Write("# Nothing to verify\n\n" + nav + "That round has not been rolled yet.\n")
		return
	}
	var b strings.Builder
	b.WriteString("# Check round " + strconv.Itoa(n) + " yourself\n\n" + nav)
	b.WriteString("Orgen's dice come from public inputs, so anyone can recompute them. No Gno needed.\n\n")
	b.WriteString("**1. The seed input**, built when the round was rolled at block " + strconv.FormatInt(e.Height, 10) + ":\n\n")
	b.WriteString("```\n" + e.SeedInput + "\n```\n\n")
	b.WriteString("**2. The seed** is `sha256(input)`:\n\n```\n" + e.Seed + "\n```\n\n")
	b.WriteString("**3. Each purpose gets its own seed:** `sha256(seed + \"/\" + purpose)`, for `tie`, `check`, `draw` and `birth`.\n\n")
	b.WriteString("**4. Die *i*** with *s* sides is `sha256(subseed + \":\" + i + \":0\")`, first 8 bytes as a big-endian number, mod *s*, plus 1.\n\n")
	if e.Notation != "" {
		sides := strings.SplitN(e.Notation, "d", 2)[1]
		if i := strings.IndexAny(sides, "+-"); i >= 0 {
			sides = sides[:i]
		}
		b.WriteString("Recompute this round's check (" + e.Notation + ") in one line of Python:\n\n")
		b.WriteString("```sh\npython3 -c \"import hashlib as h;s=h.sha256(b'" + e.SeedInput + "').digest();c=h.sha256(s+b'/check').digest();" +
			"print([int.from_bytes(h.sha256(c+b':%d:0'%i).digest()[:8],'big')%" + sides + "+1 for i in range(" + strconv.Itoa(len(e.Faces)) + ")])\"\n```\n\n")
		b.WriteString("It should print `[" + joinInts(e.Faces, ", ") + "]`. Then: dice " + signed(e.Bonus) + " (items) " + signed(e.Luck) +
			" (omen) = **" + strconv.Itoa(e.Total) + "** against " + strconv.Itoa(e.DC) + ".\n\n")
	} else if e.Choice >= 0 {
		b.WriteString("This choice needed no roll.\n\n")
	}
	if len(e.Roads) > 0 {
		b.WriteString("**The roads not taken** use the same `check` seed with each choice's own dice, so the same command checks them: " +
			"a 2d6 choice gets the same two faces, a 1d6 choice gets the first.\n\n")
	}
	if e.TieSides > 0 {
		b.WriteString("There was a tie between " + strconv.Itoa(e.TieSides) + " choices; the `tie` die (1d" + strconv.Itoa(e.TieSides) +
			", index 0) came up **" + strconv.Itoa(e.TieFace) + "**.\n\n")
	}
	b.WriteString("> [!NOTE]\n> **The honest part.** Gno has no hidden on-chain randomness. The inputs include every ballot and the block height, " +
		"so whoever votes last or triggers the roll has a small say in the result. Orgen has no money at stake, and only direct wallet calls " +
		"count, so a script cannot roll, peek and undo. If stakes are ever added, commit-reveal comes first.\n")
	res.Write(b.String())
}

// ── Chronicle ────────────────────────────────────────────────────────────

const chroniclePage = 10

func renderChronicle(res *mux.ResponseWriter, req *mux.Request) {
	page := pageParam(req)
	var b strings.Builder
	b.WriteString("# The Chronicle\n\n" + nav)
	if chronicle.Size() == 0 {
		b.WriteString("*Nothing has happened yet. The first round is still open.*\n")
		res.Write(b.String())
		return
	}
	chronicle.ReverseIterateByOffset(page*chroniclePage, chroniclePage, func(_ string, v any) bool {
		e := v.(*Entry)
		enc := mustEncounter(e.Encounter)
		b.WriteString("**[Round " + strconv.Itoa(e.Round) + "](" + webPath + ":round/" + strconv.Itoa(e.Round) + ") · " + enc.Title + "**  \n")
		b.WriteString(entryStory(e) + "\n\n")
		return false
	})
	b.WriteString(pager("chronicle", page, chronicle.Size(), chroniclePage))
	res.Write(b.String())
}

// ── Hall of the Fallen ───────────────────────────────────────────────────

const fallenPage = 5

func renderFallen(res *mux.ResponseWriter, req *mux.Request) {
	page := pageParam(req)
	var b strings.Builder
	b.WriteString("# 🪦 Hall of the Fallen\n\n" + nav)
	b.WriteString("Every hero the Lantern House has played, and lost. Each stone names the hands that carried them.\n\n")
	dead := runs.Size() - 1 // the current run is alive
	if dead <= 0 {
		b.WriteString("*No hero has fallen yet. " + hero.Name + " is the first, and still standing.*\n")
		res.Write(b.String())
		return
	}
	skip := page * fallenPage
	shown := 0
	runs.ReverseIterate("", "", func(_ string, v any) bool {
		r := v.(*runState)
		if r.Alive {
			return false
		}
		if skip > 0 {
			skip--
			return false
		}
		b.WriteString("### [" + r.Hero + "](" + webPath + ":fallen/" + strconv.Itoa(r.ID) + ")\n\n")
		b.WriteString(epitaphCard(r) + "\n\n")
		shown++
		return shown >= fallenPage
	})
	b.WriteString(pager("fallen", page, dead, fallenPage))
	res.Write(b.String())
}

func renderEpitaph(res *mux.ResponseWriter, req *mux.Request) {
	id, ok := parseID(req.GetVar("run"))
	r := getRun(id)
	if !ok || r == nil {
		res.Write("# No such hero\n\n" + nav)
		return
	}
	var b strings.Builder
	if r.Alive {
		b.WriteString("# " + r.Hero + " still stands\n\n" + nav + "[See them at the Lantern House](" + webPath + ")\n")
		res.Write(b.String())
		return
	}
	b.WriteString("# Here lies " + r.Hero + "\n\n" + nav)
	b.WriteString(epitaphCard(r) + "\n\n")
	b.WriteString("> *" + r.CauseText + "*\n\n")
	b.WriteString("Fell in [round " + strconv.Itoa(r.DiedRound) + "](" + webPath + ":round/" + strconv.Itoa(r.DiedRound) + "), " +
		clock(r.DiedAt) + ", at depth " + strconv.Itoa(r.MaxDepth) + " after " + plural(r.Rounds, "round", "rounds") + ".")
	if r.CauseForger != "" {
		b.WriteString(" The fatal encounter was forged by " + handLink(r.CauseForger) + ".")
	}
	b.WriteString("\n\n")
	b.WriteString(warnedText(r))
	b.WriteString("## The hands that carried " + r.Hero + "\n\n")
	r.voters.IterateByOffset(0, 100, func(k string, v any) bool {
		b.WriteString("- " + handLink(address(k)) + " (" + plural(v.(int), "vote", "votes") + ")\n")
		return false
	})
	if r.voters.Size() > 100 {
		b.WriteString("- … and " + strconv.Itoa(r.voters.Size()-100) + " more\n")
	}
	if r.voters.Size() == 0 {
		b.WriteString("*Nobody. The dungeon took them while the Lantern House slept.*\n")
	}
	res.Write(b.String())
}

// ── Forge ────────────────────────────────────────────────────────────────

func renderForge(res *mux.ResponseWriter, req *mux.Request) {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("# ⚒️ The Forge\n\n" + nav)
	b.WriteString("The Lantern House builds its own dungeon. Each day every hand may forge one encounter from fixed parts. " +
		"The next day the Lantern House votes, and the winner joins the deck with its forger's name on it. " +
		"If it ever kills a hero, the forger is named on the tombstone.\n\n")

	b.WriteString("## Today's vote\n\n")
	if ballot != nil && ballot.Open(now) {
		b.WriteString("Closes " + clock(ballot.Deadline()) + ". " + plural(ballot.Total(), "vote", "votes") + " so far.\n\n")
		for _, p := range ballotProps {
			b.WriteString("- " + proposalLine(p) + " · " + plural(p.Votes, "vote", "votes") +
				" · [**Vote →**](" + txlink.Realm(pkgPath).Call("ForgeVote", "proposal", strconv.Itoa(p.ID)) + ")\n")
		}
		b.WriteString("\n")
	} else {
		b.WriteString("*No vote today. Yesterday nobody forged anything.*\n\n")
	}

	b.WriteString("## Forged today (voted on tomorrow)\n\n")
	if len(pool) == 0 || poolDay != curDay {
		b.WriteString("*Nothing yet. Be the first.*\n\n")
	} else {
		for _, p := range pool {
			b.WriteString("- " + proposalLine(p) + "\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Forge an encounter\n\n")
	b.WriteString("<gno-form exec=\"Forge\">\n")
	b.WriteString(selectField("foe", "Foe: who blocks the way", foeOptions()))
	b.WriteString(selectField("band", "Where in the dungeon", []string{"0", "Shallows", "1", "Deeps", "2", "Abyss"}))
	b.WriteString(selectField("reward", "Reward for beating it", rewardOptions()))
	b.WriteString(selectField("risk", "Risk: harder checks, bigger rewards", []string{"0", "Low risk", "1", "Medium risk", "2", "High risk"}))
	b.WriteString("</gno-form>\n\n")
	b.WriteString("Difficulty, damage and reward all come from one formula, so no card can break the game: " +
		"the check is 2d6 against 6 + 2 × risk + 2 × band, damage grows with the foe, risk and band, and gold rewards grow with risk and band.\n\n")
	b.WriteString("If the form does not show, use the [Forge call page](" + txlink.Realm(pkgPath).Call("Forge") + ") with these numbers:\n\n")
	b.WriteString("| Foe | # |\n|---|---|\n")
	for i, f := range foes {
		b.WriteString("| " + f.Name + " | " + strconv.Itoa(i) + " |\n")
	}
	b.WriteString("\nRewards: 0 is gold; items are " + itemList() + ".\n")
	res.Write(b.String())
}

func proposalLine(p *Proposal) string {
	e := buildForged(p.Foe, p.Band, p.Reward, p.Risk, p.Forger, p.ID)
	reward := "gold"
	if p.Reward > 0 {
		reward = items[p.Reward-1].Name
	}
	return "**#" + strconv.Itoa(p.ID) + " " + e.Title + "** · " + bandNames[p.Band] + " · " + riskNames[p.Risk] +
		" risk · reward: " + reward + " · by " + handLink(p.Forger)
}

// selectField renders a group of radio inputs: gnoweb submits the value and
// shows "value - label", so players pick by name and the realm gets a number.
func selectField(name, heading string, opts []string) string {
	var b strings.Builder
	for i := 0; i+1 < len(opts); i += 2 {
		checked := ""
		if i == 0 {
			checked = ` checked="true" description="` + heading + `"`
		}
		b.WriteString("<gno-input name=\"" + name + "\" type=\"radio\" value=\"" + opts[i] + "\" placeholder=\"" + opts[i+1] + "\"" + checked + " />\n")
	}
	return b.String()
}

func foeOptions() []string {
	out := []string{}
	for i, f := range foes {
		out = append(out, strconv.Itoa(i), f.Name)
	}
	return out
}

func rewardOptions() []string {
	out := []string{"0", "Gold"}
	for i, it := range items {
		out = append(out, strconv.Itoa(i+1), it.Name+" ("+it.Kind.String()+")")
	}
	return out
}

func itemList() string {
	parts := make([]string, len(items))
	for i, it := range items {
		parts[i] = strconv.Itoa(i+1) + " " + it.Name
	}
	return strings.Join(parts, ", ")
}

// ── Players ──────────────────────────────────────────────────────────────

func renderHand(res *mux.ResponseWriter, req *mux.Request) {
	addr := address(req.GetVar("addr"))
	if !addr.IsValid() {
		res.Write("# Not an address\n\n" + nav)
		return
	}
	h := getHand(addr)
	var b strings.Builder
	b.WriteString("# " + displayName(addr) + "\n\n" + nav)
	if h == nil {
		b.WriteString("*This hand has not played yet.* [Join the round](" + webPath + ")\n")
		res.Write(b.String())
		return
	}
	b.WriteString("**" + title(h) + "**\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Votes cast | " + strconv.Itoa(h.Votes) + " |\n")
	b.WriteString("| Heroes played | " + strconv.Itoa(h.Runs) + " |\n")
	b.WriteString("| Deepest depth voted at | " + strconv.Itoa(h.Deepest) + " |\n")
	b.WriteString("| Day streak | " + strconv.Itoa(liveStreak(h)) + " (best " + strconv.Itoa(h.BestStreak) + ") |\n")
	b.WriteString("| Encounters forged | " + strconv.Itoa(h.Forged) + " (" + strconv.Itoa(h.ForgeWins) + " in the deck) |\n")
	b.WriteString("| Forge votes | " + strconv.Itoa(h.ForgeVotes) + " |\n")
	b.WriteString("| 🔮 Called it | " + strconv.Itoa(h.CalledIt) + " (the House's move failed; this hand's would have worked) |\n\n")
	b.WriteString("Titles: **Regular** (3-day streak), **Seer** (called it 3 times), **Veteran** (3 heroes), **Smith** (a forged card in the deck), " +
		"**Abyss-walker** (voted at depth 8), **Lantern-bearer** (7-day streak), **Master Smith** (3 cards in the deck).\n")
	res.Write(b.String())
}

// ── Stats ────────────────────────────────────────────────────────────────

func renderStats(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# 📊 The Lantern House in numbers\n\n" + nav)
	b.WriteString("All counted on-chain by the realm.\n\n| | |\n|---|---|\n")
	b.WriteString("| Hands (unique addresses) | " + strconv.Itoa(hands.Size()) + " |\n")
	b.WriteString("| Votes cast | " + strconv.Itoa(totalVotes) + " |\n")
	b.WriteString("| Rounds rolled | " + strconv.Itoa(chronicle.Size()) + " (" + strconv.Itoa(roundsWithVotes) + " with votes) |\n")
	b.WriteString("| Heroes | " + strconv.Itoa(runs.Size()) + " (" + strconv.Itoa(runs.Size()-1) + " fallen) |\n")
	b.WriteString("| Deepest depth | " + strconv.Itoa(deepestDepth))
	if deepestHero != "" {
		b.WriteString(" (" + deepestHero + ")")
	}
	b.WriteString(" |\n")
	b.WriteString("| Encounters in the deck | " + strconv.Itoa(encounters.Size()) + " (" + strconv.Itoa(forgedInDeck) + " forged by players) |\n")
	b.WriteString("| Forge proposals | " + strconv.Itoa(forgeProposals) + " |\n")
	b.WriteString("| Hands today | " + strconv.Itoa(dayHands) + " (" + strconv.Itoa(dayReturning) + " back from yesterday) |\n")
	b.WriteString("| Round length | " + duration(roundLength) + " |\n\n")
	b.WriteString("## Omens, last 7 days\n\n")
	if omenDays.Size() == 0 {
		b.WriteString("*The first day is still going.*\n")
	} else {
		b.WriteString("| Day (UTC) | Hands | Back from the day before | Omen it earned |\n|---|---|---|---|\n")
		omenDays.ReverseIterateByOffset(0, 7, func(_ string, v any) bool {
			d := v.(*OmenDay)
			b.WriteString("| " + time.Unix(d.Day*secondsPerDay, 0).UTC().Format("2006-01-02") + " | " + strconv.Itoa(d.Hands) +
				" | " + strconv.Itoa(d.Returning) + " of " + strconv.Itoa(d.PrevHands) + " | " + omenName(d.Next) + " |\n")
			return false
		})
	}
	res.Write(b.String())
}

// ── How it works and agents ──────────────────────────────────────────────

func renderHow(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# ❔ How Orgen works\n\n" + nav)
	b.WriteString("**One hero, played by everyone.** Each round the hero meets an encounter with two or three moves. " +
		"Every address gets one vote per round. A round's clock starts at its first vote. When its time is up, the next action " +
		"(anyone pressing *Roll the dice*, or a late vote, which is not counted) takes the most-voted move, rolls its check and applies the result. " +
		"Ties are broken by a die.\n\n")
	b.WriteString("**The roads not taken.** The same throw is applied to every move, not only the one the House picked, " +
		"so each round shows what the other roads would have brought. When the House's move fails and yours would have worked, " +
		"you get a point of 🔮 foresight. Three make you a **Seer**.\n\n")
	b.WriteString("**Checks.** Most moves roll 2d6 against a difficulty. Each item of the matching kind (Fight, Sneak or Wits) adds +1, up to +3. " +
		"The day's omen adds +1, 0 or −1.\n\n")
	b.WriteString("**Death is permanent.** At 0 HP the hero falls, the run goes into the Hall of the Fallen with every hand that played it, " +
		"and a new hero is born at the Lantern House door.\n\n")
	b.WriteString("**The Omen.** If at least half of yesterday's hands come back today, tomorrow is lucky (+1). " +
		"If fewer than a fifth do, tomorrow is cursed (−1). Omens start once " + strconv.Itoa(OmenMinHands) + " hands play in a day.\n\n")
	b.WriteString("**The Forge.** Players propose new encounters from fixed parts; the Lantern House votes the next day; the winner joins the deck.\n\n")
	b.WriteString("## What is fair\n\n")
	b.WriteString("- One vote per address per round. Only direct wallet calls count: no scripts, no contracts.\n")
	b.WriteString("- Every roll can be [checked by hand](" + webPath + ":verify/" + strconv.Itoa(maxInt(roundID-1, 1)) + ").\n")
	b.WriteString("- The keeper can change the round length, pause the game, and add official encounters. " +
		"The keeper **cannot** vote twice, change votes or rolls, or rewrite the chronicle.\n")
	b.WriteString("- No money is at stake. Playing costs only the network fee (about 0.2 test GNOT) and a small storage deposit.\n")
	res.Write(b.String())
}

func renderAgent(res *mux.ResponseWriter, req *mux.Request) {
	res.Write("# 🤖 Agent brief\n\n" + nav +
		"AI agents can play Orgen like anyone else: read this brief (or call `AgentBrief()` with gnomcp's eval tool), " +
		"then call `Vote` from the agent's own testnet address. One address, one vote.\n\n```\n" + AgentBrief() + "```\n")
}

// ── Shared pieces ───────────────────────────────────────────────────────

// roadsText tells what the other choices would have done with the same throw.
func roadsText(e *Entry) string {
	if e.Choice < 0 || len(e.Roads) < 2 {
		return ""
	}
	enc := mustEncounter(e.Encounter)
	var b strings.Builder
	b.WriteString("**The roads not taken**, with the same dice:\n\n")
	for i, r := range e.Roads {
		if i == e.Choice {
			continue
		}
		c := enc.Choices[i]
		votes := plural(e.Counts[i], "vote", "votes")
		if !r.Checked {
			b.WriteString("- *" + c.Label + "* (" + votes + "): no roll needed. " + c.WinText + "\n")
			continue
		}
		res, text := "would have worked", c.WinText
		if !r.Success {
			res, text = "would have failed", c.LoseText
		}
		b.WriteString("- *" + c.Label + "* (" + votes + "): " + strconv.Itoa(r.Total) + " vs " + strconv.Itoa(r.DC) +
			", **" + res + ".** " + text + "\n")
	}
	if e.CalledIt > 0 {
		b.WriteString("\n🔮 " + plural(e.CalledIt, "hand", "hands") + " called it.\n")
	}
	b.WriteString("\n")
	return b.String()
}

// warnedText names the hands that voted against the move that killed the hero.
func warnedText(r *runState) string {
	e := getEntry(r.DiedRound)
	rv, ok := rounds.Get(pad(r.DiedRound)).(*roundvote.Round)
	if e == nil || !ok || e.Choice < 0 {
		return ""
	}
	enc := mustEncounter(e.Encounter)
	var names []string
	for _, bl := range rv.Ballots(0, 100) {
		if bl.Choice != e.Choice {
			names = append(names, handLink(bl.Voter)+" ("+enc.Choices[bl.Choice].Label+")")
		}
	}
	if len(names) == 0 {
		return "*Every hand chose " + enc.Choices[e.Choice].Label + ". Nobody warned them.*\n\n"
	}
	return "**They warned against it:** " + strings.Join(names, ", ") + ".\n\n"
}

func entryStory(e *Entry) string {
	enc := mustEncounter(e.Encounter)
	var b strings.Builder
	if e.Choice < 0 {
		b.WriteString(e.Outcome)
	} else {
		c := enc.Choices[e.Choice]
		b.WriteString("The Lantern House chose **" + c.Label + "** (" + strconv.Itoa(e.Counts[e.Choice]) + " of " + plural(e.Hands, "hand", "hands") + "). ")
		if e.Notation != "" {
			res := "Success"
			if !e.Success {
				res = "Failure"
			}
			b.WriteString("🎲 " + e.Notation + " [" + joinInts(e.Faces, " ") + "] " + signed(e.Bonus) + " items " + signed(e.Luck) +
				" omen = **" + strconv.Itoa(e.Total) + "** vs " + strconv.Itoa(e.DC) + ": **" + res + ".** ")
		}
		b.WriteString("*" + e.Outcome + "*")
	}
	if e.Gained > 0 {
		b.WriteString(" Gained the " + items[e.Gained-1].Name + ".")
	}
	if e.Lost > 0 {
		b.WriteString(" Lost the " + items[e.Lost-1].Name + ".")
	}
	b.WriteString(" (HP " + strconv.Itoa(e.HP) + ", " + strconv.Itoa(e.Gold) + " gold, depth " + strconv.Itoa(e.Depth) + ")")
	if e.Died {
		run := getRun(e.Run)
		b.WriteString("\n\n💀 **" + run.Hero + " has fallen.** [Read the stone](" + webPath + ":fallen/" + strconv.Itoa(e.Run) +
			"). A new hero steps up: **" + e.NextHero + "**.")
	}
	return b.String()
}

func checkText(c Choice) string {
	if c.Dice == "" {
		return "no roll"
	}
	t := c.Kind.String() + " · " + c.Dice + " vs " + strconv.Itoa(c.DC)
	if bonus := itemBonus(c.Kind); bonus > 0 {
		t += " (+" + strconv.Itoa(bonus) + " items)"
	}
	return t
}

func forgedBy(e *Encounter) string {
	if e.Forger == "" {
		return ""
	}
	return " · forged by " + handLink(e.Forger)
}

func handLink(addr address) string {
	return "[" + displayName(addr) + "](" + webPath + ":hand/" + addr.String() + ")"
}

// displayName is the registered username, or a shortened address.
func displayName(addr address) string {
	if u := users.ResolveAddress(addr); u != nil && u.Name() != "" {
		return "@" + u.Name()
	}
	s := addr.String()
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func lastEntry() *Entry {
	if chronicle.Size() == 0 {
		return nil
	}
	_, v := chronicle.GetByIndex(chronicle.Size() - 1)
	return v.(*Entry)
}

func getEntry(n int) *Entry {
	v := chronicle.Get(pad(n))
	if v == nil {
		return nil
	}
	return v.(*Entry)
}

func parseID(s string) (int, bool) {
	if len(s) == 0 || len(s) > 9 {
		return 0, false
	}
	n, err := strconv.Atoi(s)
	if err != nil || n < 1 {
		return 0, false
	}
	return n, true
}

func pageParam(req *mux.Request) int {
	p := req.Query.Get("page")
	if p == "" {
		return 0
	}
	n, ok := parseID(p)
	if !ok {
		return 0
	}
	return n - 1
}

func pager(route string, page, total, size int) string {
	pages := (total + size - 1) / size
	if pages <= 1 {
		return ""
	}
	out := "\n"
	if page > 0 {
		out += "[← Newer](" + webPath + ":" + route + "?page=" + strconv.Itoa(page) + ") · "
	}
	out += "Page " + strconv.Itoa(page+1) + " of " + strconv.Itoa(pages)
	if page+1 < pages {
		out += " · [Older →](" + webPath + ":" + route + "?page=" + strconv.Itoa(page+2) + ")"
	}
	return out + "\n"
}

func duration(s int64) string {
	if s < 0 {
		s = 0
	}
	switch {
	case s < 60:
		return strconv.FormatInt(s, 10) + " s"
	case s < 3600:
		return strconv.FormatInt(s/60, 10) + " min"
	default:
		m := (s % 3600) / 60
		out := strconv.FormatInt(s/3600, 10) + " h"
		if m > 0 {
			out += " " + strconv.FormatInt(m, 10) + " min"
		}
		return out
	}
}

func clock(t int64) string {
	return time.Unix(t, 0).UTC().Format("Jan 2, 15:04 UTC")
}

func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}

func omenName(o int) string {
	switch o {
	case 1:
		return "good (+1)"
	case -1:
		return "ill (−1)"
	}
	return "none"
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}

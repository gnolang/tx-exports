package orgen

import (
	"net/url"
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
	b.WriteString("**One hero, played by everyone.** Every address is a *hand* at the Lantern House and gets one vote a round on the hero's next move. " +
		"The dice decide how it goes, and you can check every roll. [How it works](" + webPath + ":how)\n\n")
	b.WriteString(heroCard(hero) + "\n\n")
	b.WriteString(heirText())
	b.WriteString(omenAlert())

	b.WriteString("## Round " + strconv.Itoa(roundID) + " · " + enc.Title + "\n\n")
	b.WriteString("*" + bandNames[enc.Band] + forgedBy(enc) + "*\n\n")
	b.WriteString("> " + enc.Text + "\n\n")

	open := round.Open(now)
	counts := round.Counts()
	b.WriteString(tallyBoard(enc, counts, roundID) + "\n\n")
	b.WriteString("| Move | Odds | If it works | If it fails | |\n|---|---|---|---|---|\n")
	for i, c := range enc.Choices {
		action := "—"
		if open {
			action = "[**Vote**](" + txlink.Realm(pkgPath).Call("Vote", "roundNumber", strconv.Itoa(roundID), "choice", strconv.Itoa(i)) + ")"
		}
		lose := "—"
		if c.Dice != "" {
			lose = effectText(c.Lose)
		}
		b.WriteString("| **" + c.Label + "** | " + oddsText(c) + " | " + effectText(c.Win) + " | " + lose + " | " + action + " |\n")
	}
	b.WriteString("\n")
	if open && !clockStarted() {
		b.WriteString("⏳ **The clock starts at the first vote.** Then the Lantern House has " + duration(roundLength) +
			" to decide. One vote per address.\n\n" + quorumText() + "\n\n")
	} else if open {
		b.WriteString("⏳ **Voting closes in " + duration(round.Deadline()-now) + "** (" + clock(round.Deadline()) + "). " +
			plural(round.Total(), "hand has", "hands have") + " voted. One vote per address.\n\n" + quorumText() + "\n\n")
	} else {
		b.WriteString("⌛ **Time is up.** The next action rolls the dice: [🎲 **Roll the dice**](" + txlink.Realm(pkgPath).Call("Advance") + ")\n\n")
	}
	if open && clockStarted() {
		b.WriteString("*New here? Install [Adena](https://adena.app), get free test GNOT from the [faucet](https://faucet.gno.land), then click **Vote**.*\n\n")
	} else if open {
		b.WriteString("*New here? Install [Adena](https://adena.app), get free test GNOT from the [faucet](https://faucet.gno.land), then click **Vote**. Steps are at the bottom of the page.*\n\n")
	}

	b.WriteString(nextUpText() + "\n\n")

	if e := lastEntry(); e != nil {
		b.WriteString("## Last round\n\n")
		b.WriteString(entryStory(e) + "\n\n")
		if s := diceStrip(e); s != "" {
			b.WriteString(s + "\n\n")
		}
		b.WriteString(roadsText(e))
		b.WriteString("[Round " + strconv.Itoa(e.Round) + " in full](" + webPath + ":round/" + strconv.Itoa(e.Round) +
			") · [Check this roll yourself](" + webPath + ":verify/" + strconv.Itoa(e.Round) + ") · " + shareLink(e) + "\n\n")
	}

	b.WriteString("## First time at the Lantern House?\n\n")
	b.WriteString("1. Install the [Adena](https://adena.app) wallet and pick the Gno.land testnet.\n")
	b.WriteString("2. Get free test GNOT from the [faucet](https://faucet.gno.land).\n")
	b.WriteString("3. Click **Vote** next to the move you want and sign in Adena. Your name joins this round's hands.\n\n")
	b.WriteString("A vote costs about 0.2 test GNOT in fees, plus a storage deposit: about 0.2 test GNOT for a plain vote, " +
		"0.8 on your first vote, and up to 1.7 when your vote rolls the dice. Test GNOT has no value.\n\n")
	b.WriteString("*So far: " + plural(hands.Size(), "hand has", "hands have") + " played, " + plural(totalVotes, "vote", "votes") +
		", " + plural(chronicle.Size(), "round", "rounds") + " rolled, " + plural(runID-1, "hero", "heroes") + " fallen.*\n\n")
	b.WriteString("Building an AI agent? Read [the agent brief](" + webPath + ":agent): your agent can join the party with one vote, like anyone else.\n")
	res.Write(b.String())
}

// nextUpText says which forged encounter the hero meets next, or invites
// the reader to forge one.
func nextUpText() string {
	band := bandOf(hero.Depth)
	if line := waiting[band]; len(line) > 0 {
		p := line[0]
		return "⚒️ **Next up:** " + mustEncounter(p.EncID).Title + ", forged by " + handLink(p.Forger) +
			". [See the forge](" + webPath + ":forge)"
	}
	return "⚒️ **Next up:** a card from the deck, unless you [forge one](" + webPath + ":forge). A forged encounter goes first."
}

// quorumText tells who the current round is waiting for before it can roll
// early.
func quorumText() string {
	if quorumOff {
		return "The dice roll when the clock runs out."
	}
	now := time.Now().Unix()
	if quorumMet() {
		if !quorumReady(now) {
			return "⚡ **Everyone is in.** The round can roll from " + clockSec(roundOpened+QuorumGrace) +
				" (a new round stays open " + strconv.FormatInt(QuorumGrace, 10) + " seconds for newcomers): [🎲 **Roll the dice**](" +
				txlink.Realm(pkgPath).Call("Advance") + ")"
		}
		return "⚡ **Everyone is in.** [🎲 **Roll the dice**](" + txlink.Realm(pkgPath).Call("Advance") + ")"
	}
	n := recentVoters.Size()
	if n == 0 {
		return "⚡ **The first vote rolls the dice at once.**"
	}
	var waiting []string
	recentVoters.Iterate("", "", func(k string, _ any) bool {
		if _, ok := round.Ballot(address(k)); !ok {
			waiting = append(waiting, handLink(address(k)))
		}
		return len(waiting) >= 5
	})
	s := "⚡ **Instant roll.** The dice roll the moment every hand from the last " + strconv.Itoa(QuorumRounds) + " rounds has voted (" +
		strconv.Itoa(quorumIn) + " of " + strconv.Itoa(n) + " so far), without waiting for the clock."
	if len(waiting) > 0 {
		s += " Waiting for " + strings.Join(waiting, ", ")
		if n-quorumIn > len(waiting) {
			s += " and " + strconv.Itoa(n-quorumIn-len(waiting)) + " more"
		}
		s += "."
	}
	return s
}

func omenAlert() string {
	switch omen {
	case 1:
		return "> [!TIP]\n> **Good omen.** Yesterday the Lantern House came back. The hero has **+1 on every roll** today.\n>\n> " + omenProgress() + "\n\n"
	case -1:
		return "> [!WARNING]\n> **Ill omen.** Yesterday the Lantern House stayed away. The hero has **−1 on every roll** today.\n>\n> " + omenProgress() + "\n\n"
	}
	if prevDayHands < OmenMinHands && dayHands < OmenMinHands {
		return "" // too early for omens; the How page explains them
	}
	return "> [!NOTE]\n> **No omen today.** Luck is even.\n>\n> " + omenProgress() + "\n\n"
}

// heirText says which item the hero inherited from the fallen one.
func heirText() string {
	if hero.HeirOf == "" {
		return ""
	}
	r := getRun(hero.Run - 1)
	if r == nil || r.Heirloom == 0 {
		return ""
	}
	return "*" + hero.Name + " carries the " + items[r.Heirloom-1].Name + ", left by [" + hero.HeirOf + "](" + webPath + ":fallen/" + strconv.Itoa(r.ID) +
		"), who fell to " + r.Cause + ".*\n\n"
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
	b.WriteString("| | Move | Check | If it works | If it fails | Votes |\n|---|---|---|---|---|---|\n")
	for i, c := range enc.Choices {
		mark := ""
		if i == e.Choice {
			mark = " ✅"
		}
		lose := "—"
		if c.Dice != "" {
			lose = effectText(c.Lose)
		}
		b.WriteString("| " + strconv.Itoa(i) + " | " + c.Label + mark + " | " + checkTextAt(c, unpackBonus(e.Bonuses, c.Kind)) + " | " + effectText(c.Win) + " | " + lose +
			" | " + strconv.Itoa(e.Counts[i]) + " |\n")
	}
	b.WriteString("\n" + entryStory(e) + "\n\n")
	if s := diceStrip(e); s != "" {
		b.WriteString(s + "\n\n")
	}
	b.WriteString(roadsText(e))
	b.WriteString("[Check this roll yourself](" + webPath + ":verify/" + strconv.Itoa(n) + ") · " + shareLink(e) + "\n\n")
	if r, ok := rounds.Get(pad(n)).(*roundvote.Round); ok && r.Total() > 0 {
		b.WriteString("## The hands of round " + strconv.Itoa(n) + "\n\n")
		roads := e.Roads()
		for _, bl := range r.Ballots(0, 50) {
			called := ""
			if !e.Success && bl.Choice != e.Choice && bl.Choice < len(roads) && roads[bl.Choice].Success {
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
	b.WriteString(ballotCheck(n, e))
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
	} else {
		b.WriteString("This choice needed no roll.\n\n")
	}
	if len(e.Roads()) > 1 {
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

// ballotCheck shows how the ballots part of the seed input is built, with a
// command that rebuilds it from the round's ballots.
func ballotCheck(n int, e *Entry) string {
	rv, ok := rounds.Get(pad(n)).(*roundvote.Round)
	if !ok {
		return ""
	}
	const maxShown = 40
	var b strings.Builder
	b.WriteString("**0. The ballots.** `ballots:` is a running hash of every vote in the order it was cast: start from 32 zero bytes, " +
		"then for each vote `digest = sha256(digest + address + \":\" + choice)`. `counts:` is the number of votes per choice.\n\n")
	if rv.Total() > maxShown {
		b.WriteString("This round has " + strconv.Itoa(rv.Total()) + " ballots, too many for one line; the [round page](" + webPath +
			":round/" + strconv.Itoa(n) + ") lists them in order.\n\n")
		return b.String()
	}
	var votes []string
	for _, bl := range rv.Ballots(0, maxShown) {
		votes = append(votes, "'"+bl.Voter.String()+":"+strconv.Itoa(bl.Choice)+"'")
	}
	b.WriteString("Rebuild it from this round's " + plural(rv.Total(), "ballot", "ballots") + ":\n\n")
	b.WriteString("```sh\npython3 -c \"import hashlib as h,functools as f;print(f.reduce(lambda d,v:h.sha256(d+v.encode()).digest(),[" +
		strings.Join(votes, ",") + "],bytes(32)).hex())\"\n```\n\n")
	b.WriteString("It should print the `ballots:` value below.\n\n")
	return b.String()
}

// shareLink is a link that posts a round's result, with a link back to it.
func shareLink(e *Entry) string {
	enc := mustEncounter(e.Encounter)
	text := "Round " + strconv.Itoa(e.Round) + " of Orgen, " + enc.Title + ": the Lantern House chose " + enc.Choices[e.Choice].Label
	if e.Notation != "" {
		res := "success"
		if !e.Success {
			res = "failure"
		}
		text += " and rolled " + strconv.Itoa(e.Total) + " against " + strconv.Itoa(e.DC) + ". " + strings.ToUpper(res[:1]) + res[1:] + "."
	} else {
		text += "."
	}
	if e.Died {
		text += " The hero fell."
	}
	text += " One hero, played by everyone on Gno.land."
	link := webHost + webPath + ":round/" + strconv.Itoa(e.Round)
	return "[Share this round](https://x.com/intent/post?text=" + url.QueryEscape(text) + "&url=" + url.QueryEscape(link) + ")"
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
	if r.Heirloom > 0 {
		b.WriteString(" They left the " + items[r.Heirloom-1].Name + " to the next hero.")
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
	var b strings.Builder
	b.WriteString("# ⚒️ The Forge\n\n" + nav)
	b.WriteString("The Lantern House builds its own dungeon. Every hand may forge one encounter a day from fixed parts. " +
		"It joins the deck at once and waits in line at its depth. **When the hero next opens a round at that depth, the oldest card in the line comes up**, " +
		"with its forger's name on it. If it ever kills a hero, the forger is named on the tombstone.\n\n")

	b.WriteString("## Waiting at the door\n\n")
	none := true
	for band, line := range waiting {
		for i, p := range line {
			none = false
			when := "after " + plural(i, "other", "others")
			if i == 0 {
				when = "next"
			}
			b.WriteString("- " + proposalLine(p) + " · " + when + " in the " + bandNames[band] + "\n")
		}
	}
	if none {
		b.WriteString("*Nobody is waiting. Forge one below and the hero meets it next.*\n")
	}
	b.WriteString("\n")

	b.WriteString("## Already met\n\n")
	shown := 0
	forgeLog.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Proposal)
		if p.Met == 0 {
			return false
		}
		b.WriteString("- " + proposalLine(p) + " · met in [round " + strconv.Itoa(p.Met) + "](" + webPath + ":round/" + strconv.Itoa(p.Met) + ")\n")
		shown++
		return shown >= 10
	})
	if shown == 0 {
		b.WriteString("*No hero has met a forged encounter yet.*\n")
	}
	b.WriteString("\n")

	b.WriteString("## Forge an encounter\n\n")
	b.WriteString("### What you're building\n\n")
	b.WriteString("Every forged card has three moves: **Fight** (2d6 against the difficulty, wins the reward and a floor), " +
		"**Sneak past** (one easier, a floor down, half the damage if it fails) and **Turn back** (up a floor, no roll). " +
		"One formula sets the numbers, so no card can break the game:\n\n")
	b.WriteString("| | Low risk | Medium risk | High risk |\n|---|---|---|---|\n")
	for band := 0; band < 3; band++ {
		b.WriteString("| **" + bandNames[band] + "** |")
		for risk := 0; risk < 3; risk++ {
			dc := 6 + 2*risk + 2*band
			b.WriteString(" Fight vs " + strconv.Itoa(dc) + " (" + strconv.Itoa(chancePercent("2d6", 0, dc)) + "%), " +
				strconv.Itoa(2*(risk+1)*(band+1)) + " gold or the item |")
		}
		b.WriteString("\n")
	}
	b.WriteString("\nOdds are before items and omen; each matching item adds +1. A failed fight costs the foe's damage + risk + band in HP: from 1 (a Cave Rat, low risk, Shallows) to 10. " +
		"Foe damage: " + foeDamageList() + ".\n\n")
	b.WriteString("### Your card\n\n")
	b.WriteString("<gno-form exec=\"Forge\">\n")
	b.WriteString(selectField("foe", "Foe: who blocks the way", foeOptions()))
	b.WriteString(selectField("band", "Where in the dungeon", []string{"0", "Shallows", "1", "Deeps", "2", "Abyss"}))
	b.WriteString(selectField("reward", "Reward for beating it", rewardOptions()))
	b.WriteString(selectField("risk", "Risk: harder checks, bigger rewards", []string{"0", "Low risk", "1", "Medium risk", "2", "High risk"}))
	b.WriteString("</gno-form>\n\n")
	b.WriteString("If the form does not show, use the [Forge call page](" + txlink.Realm(pkgPath).Call("Forge") + "): foes are numbered from 0 in the order above, " +
		"reward 0 is gold and items are " + itemList() + ".\n")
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

func foeDamageList() string {
	parts := make([]string, len(foes))
	for i, f := range foes {
		parts[i] = f.Name + " " + strconv.Itoa(f.Damage)
	}
	return strings.Join(parts, ", ")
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
	b.WriteString("| Encounters forged | " + strconv.Itoa(h.Forged) + " (" + strconv.Itoa(h.ForgeMet) + " met by a hero) |\n")
	b.WriteString("| 🔮 Called it | " + strconv.Itoa(h.CalledIt) + " (the House's move failed; this hand's would have worked) |\n\n")
	if h.LateRound > 0 {
		b.WriteString("*This hand's vote for [round " + strconv.Itoa(h.LateRound) + "](" + webPath + ":round/" + strconv.Itoa(h.LateRound) +
			") came after the clock ran out. It wasn't counted, but it rolled the dice.*\n\n")
	}
	b.WriteString("Titles: **Regular** (3-day streak), **Seer** (called it 3 times), **Veteran** (3 heroes), **Smith** (a forged card met by a hero), " +
		"**Abyss-walker** (voted at depth 8), **Lantern-bearer** (7-day streak), **Master Smith** (3 forged cards met).\n")
	res.Write(b.String())
}

// ── Stats ────────────────────────────────────────────────────────────────

func renderStats(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# 📊 The Lantern House in numbers\n\n" + nav)
	b.WriteString("All counted on-chain by the realm.\n\n| | |\n|---|---|\n")
	b.WriteString("| Hands (unique addresses) | " + strconv.Itoa(hands.Size()) + " |\n")
	b.WriteString("| Votes cast | " + strconv.Itoa(totalVotes) + " |\n")
	b.WriteString("| Rounds rolled | " + strconv.Itoa(chronicle.Size()) + " |\n")
	b.WriteString("| Heroes | " + strconv.Itoa(runs.Size()) + " (" + strconv.Itoa(runs.Size()-1) + " fallen) |\n")
	b.WriteString("| Deepest depth | " + strconv.Itoa(deepestDepth))
	if deepestHero != "" {
		b.WriteString(" (" + deepestHero + ")")
	}
	b.WriteString(" |\n")
	b.WriteString("| Encounters in the deck | " + strconv.Itoa(encounters.Size()) + " (" + strconv.Itoa(forgeProposals) + " forged by players, " + strconv.Itoa(forgedMet) + " met so far) |\n")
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
	b.WriteString("**Instant roll.** A round doesn't always wait for its clock. Once every hand that voted in any of the last " + strconv.Itoa(QuorumRounds) +
		" rounds has voted again, the vote that completes the set rolls the dice in the same transaction. Playing alone, every vote rolls at once. " +
		"With two or more players, a new round stays open at least " + strconv.FormatInt(QuorumGrace, 10) + " seconds, so a newcomer always has a moment to join; " +
		"a set that completes sooner can be rolled with *Roll the dice* once that time is up. With more than " + strconv.Itoa(QuorumCap) + " recent hands, rounds wait for the clock.\n\n")
	b.WriteString("**The roads not taken.** The same throw is applied to every move, not only the one the House picked, " +
		"so each round shows what the other roads would have brought. When the House's move fails and yours would have worked, " +
		"you get a point of 🔮 foresight. Three make you a **Seer**.\n\n")
	b.WriteString("**Prices.** Some moves cost gold or an item and need no roll. If the House picks one the hero can't pay for, nothing happens and the round is spent.\n\n")
	b.WriteString("**Checks.** Most moves roll 2d6 against a difficulty. Each item of the matching kind (Fight, Sneak or Wits) adds +1, up to +3. " +
		"The day's omen adds +1, 0 or −1.\n\n")
	b.WriteString("**Death is permanent.** At 0 HP the hero falls, the run goes into the Hall of the Fallen with every hand that played it, " +
		"and a new hero is born at the Lantern House door, carrying the newest item the fallen hero had.\n\n")
	b.WriteString("**The Omen.** If at least half of yesterday's hands come back today, tomorrow is lucky (+1). " +
		"If fewer than a fifth do, tomorrow is cursed (−1). Omens start once " + strconv.Itoa(OmenMinHands) + " hands play in a day.\n\n")
	b.WriteString("**The Forge.** Any hand can forge one encounter a day from fixed parts. It joins the deck at once and waits in line at its depth; " +
		"forged cards come up before the deck, oldest first, with the forger's name on them. One formula sets every number, so no forged card can break the game.\n\n")
	b.WriteString("## What is fair\n\n")
	b.WriteString("- One vote per address per round. Only direct wallet calls count: no scripts, no contracts.\n")
	if roundID > 1 {
		b.WriteString("- Every roll can be checked by hand: see [the last round's verify page](" + webPath + ":verify/" + strconv.Itoa(roundID-1) + ").\n")
	} else {
		b.WriteString("- Every roll can be checked by hand: each round has a verify page with the commands.\n")
	}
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
	roads := e.Roads()
	if len(roads) < 2 {
		return ""
	}
	enc := mustEncounter(e.Encounter)
	var b strings.Builder
	b.WriteString("**The roads not taken**, with the same dice:\n\n")
	for i, r := range roads {
		if i == e.Choice {
			continue
		}
		c := enc.Choices[i]
		votes := plural(e.Counts[i], "vote", "votes")
		if r.Short {
			b.WriteString("- *" + c.Label + "* (" + votes + "): **the hero couldn't pay.** Nothing would have happened.\n")
			continue
		}
		if !r.Checked {
			b.WriteString("- *" + c.Label + "* (" + votes + "): no roll needed, **would have worked.** " + c.WinText + "\n")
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
	if e == nil || !ok {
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
	c := enc.Choices[e.Choice]
	b.WriteString("The Lantern House chose **" + c.Label + "** (" + strconv.Itoa(e.Counts[e.Choice]) + " of " + plural(e.Hands, "hand", "hands"))
	if e.TieSides > 0 {
		b.WriteString("; a " + strconv.Itoa(e.TieSides) + "-way tie, broken by a d" + strconv.Itoa(e.TieSides) + " that showed " + strconv.Itoa(e.TieFace))
	}
	b.WriteString("). ")
	if e.Notation != "" {
		res := "Success"
		if !e.Success {
			res = "Failure"
		}
		b.WriteString("🎲 " + e.Notation + " [" + joinInts(e.Faces, " ") + "] " + signed(e.Bonus) + " items " + signed(e.Luck) +
			" omen = **" + strconv.Itoa(e.Total) + "** vs " + strconv.Itoa(e.DC) + ": **" + res + ".** ")
	}
	b.WriteString("*" + e.Outcome + "*")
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

// oddsText is a choice's check with its chance right now, counting the
// hero's items, the omen, and whether the hero can pay.
func oddsText(c Choice) string {
	if c.Dice == "" {
		if !canPay(c, hero.Gold, len(hero.Items)) {
			return "can't pay: nothing happens"
		}
		return "no roll"
	}
	mod := itemBonus(c.Kind) + omen
	return checkTextAt(c, itemBonus(c.Kind)) + ": **" + strconv.Itoa(chancePercent(c.Dice, mod, c.DC)) + "%**"
}

// effectText writes an effect for people, e.g. "+2 gold, 1 floor down".
func effectText(e Effect) string {
	var parts []string
	if e.HP != 0 {
		parts = append(parts, signed(e.HP)+" HP")
	}
	if e.Gold != 0 {
		parts = append(parts, signed(e.Gold)+" gold")
	}
	if e.Depth > 0 {
		parts = append(parts, plural(e.Depth, "floor", "floors")+" down")
	} else if e.Depth < 0 {
		parts = append(parts, plural(-e.Depth, "floor", "floors")+" up")
	}
	if e.Item > 0 {
		parts = append(parts, "the "+items[e.Item-1].Name)
	}
	if e.LoseItem {
		parts = append(parts, "give up an item")
	}
	if len(parts) == 0 {
		return "nothing"
	}
	return strings.Join(parts, ", ")
}

// checkTextAt writes a choice's check with the given item bonus.
func checkTextAt(c Choice, bonus int) string {
	if c.Dice == "" {
		return "no roll"
	}
	t := c.Kind.String() + " · " + c.Dice + " vs " + strconv.Itoa(c.DC)
	if bonus > 0 {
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

func clockSec(t int64) string {
	return time.Unix(t, 0).UTC().Format("15:04:05 UTC")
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

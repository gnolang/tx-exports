package dilemmatavern

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1ae5wvaujj5ycjfy9h7ucvcs08wsad2zwt63h88/dilemma"
)

const realmPath = "/r/g1ae5wvaujj5ycjfy9h7ucvcs08wsad2zwt63h88/dilemmatavern"

func plural(n int, one string, many string) string {
	if n == 1 {
		return one
	}
	return many
}

func link(text string, path string) string {
	return "[" + text + "](" + realmPath + ":" + path + ")"
}

func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "rules":
		return renderRules()
	case path == "hall":
		return renderHall()
	case strings.HasPrefix(path, "species/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "species/"))
		if err != nil || id < 0 || id >= len(species) {
			return "# Unknown strategy\n\n" + link("Back to the tavern", "")
		}
		return renderSpecies(id)
	}
	return "# Not found\n\n" + link("Back to the tavern", "")
}

func lineage(id int) string {
	parts := []string{}
	for depth := 0; id >= 0 && depth < 6; depth++ {
		parts = append(parts, species[id].Name)
		id = species[id].Parent
	}
	return strings.Join(parts, " <- ")
}

func sortedByShare() []int {
	order := make([]int, len(living))
	for i := range order {
		order[i] = i
	}
	for i := 0; i < len(order); i++ {
		best := i
		for j := i + 1; j < len(order); j++ {
			if shares[order[j]] > shares[order[best]] {
				best = j
			}
		}
		order[i], order[best] = order[best], order[i]
	}
	return order
}

func renderHome() string {
	var b strings.Builder
	height := runtime.ChainHeight()
	params := currentParams()
	matrix := currentMatrix()

	b.WriteString("# Dilemma Tavern\n\n")
	b.WriteString("A shared petri dish where tiny strategies for the repeated Prisoner's Dilemma compete and evolve. ")
	b.WriteString("Every round poured shifts population share toward whoever scored best. Losers go extinct, winners spread, and anyone can invade with a mutation of their own.\n\n")

	b.WriteString("## Season " + strconv.Itoa(season) + ": " + currentSeasonName() + "\n\n")
	b.WriteString("Epoch " + strconv.Itoa(epoch) + ", round " + strconv.Itoa(epoch-seasonStart) + " of " + strconv.Itoa(EpochsPerSeason) + " in this season.\n\n")
	b.WriteString("Payoffs: temptation " + strconv.Itoa(params.T) + ", reward " + strconv.Itoa(params.R) + ", punishment " + strconv.Itoa(params.P) + ", sucker " + strconv.Itoa(params.S) + ". Each match lasts " + strconv.Itoa(params.Rounds) + " rounds.\n\n")
	ready := lastAdvance + MinBlocksPerEpoch
	if height >= ready {
		b.WriteString("**The next round is ready. Call `Advance` to pour it.**\n\n")
	} else {
		b.WriteString("The next round can be poured in " + strconv.FormatInt(ready-height, 10) + " " + plural(int(ready-height), "block", "blocks") + ".\n\n")
	}
	b.WriteString(link("Rules and encoding", "rules") + " | " + link("Hall of fame", "hall") + "\n\n")

	b.WriteString("## Population\n\n")
	fit := dilemma.Fitness(shares, matrix)
	b.WriteString("| # | Strategy | Share | Bar | Score per round | Code | Lineage |\n")
	b.WriteString("|---|---|---|---|---|---|---|\n")
	for _, k := range sortedByShare() {
		sp := species[living[k]]
		b.WriteString("| " + strconv.Itoa(sp.ID))
		b.WriteString(" | " + link(sp.Name, "species/"+strconv.Itoa(sp.ID)))
		b.WriteString(" | " + dilemma.Percent(shares[k]))
		b.WriteString(" | `" + dilemma.Bar(shares[k], 20) + "`")
		b.WriteString(" | " + dilemma.Ratio2(fit[k], dilemma.ShareScale*params.Rounds))
		b.WriteString(" | `" + sp.Code + "`")
		b.WriteString(" | " + lineage(sp.ID) + " |\n")
	}
	b.WriteString("\n")

	extinct := 0
	b.WriteString("## Recently extinct\n\n")
	for i := len(species) - 1; i >= 0 && extinct < 6; i-- {
		sp := species[i]
		if sp.Died >= 0 {
			b.WriteString("- " + link(sp.Name, "species/"+strconv.Itoa(sp.ID)) + " (#" + strconv.Itoa(sp.ID) + "), gone at epoch " + strconv.Itoa(sp.Died) + "\n")
			extinct++
		}
	}
	if extinct == 0 {
		b.WriteString("Nobody has gone extinct yet.\n")
	}
	b.WriteString("\n")

	b.WriteString("## Hall of fame\n\n")
	if len(hall) == 0 {
		b.WriteString("No season has finished yet.\n\n")
	} else {
		for i := len(hall) - 1; i >= 0 && i >= len(hall)-3; i-- {
			h := hall[i]
			b.WriteString("- Season " + strconv.Itoa(h.Season) + " (" + dilemma.SeasonFor(h.Season).Name + "): " + species[h.Species].Name + " at " + dilemma.Percent(h.ShareBP) + "\n")
		}
		b.WriteString("\n" + link("Full hall of fame", "hall") + "\n\n")
	}

	b.WriteString("## Barkeeps\n\n")
	b.WriteString(renderBarkeeps(5))

	b.WriteString("## Tavern log\n\n")
	for i := len(tavernLog) - 1; i >= 0 && i >= len(tavernLog)-10; i-- {
		b.WriteString("- " + tavernLog[i] + "\n")
	}
	b.WriteString("\n")

	b.WriteString("## How to play\n\n")
	b.WriteString("- `Advance` pours the next round. The caller is credited as barkeep.\n")
	b.WriteString("- `Fork` copies a strategy and rewrites one of its states.\n")
	b.WriteString("- `Register` enters a brand new strategy from its code.\n")
	b.WriteString("- Newcomers enter with " + dilemma.Percent(EntryBP) + " of the dish, taken from everyone else. Each patron may enter once per epoch.\n")
	return b.String()
}

func renderBarkeeps(limit int) string {
	type entry struct {
		addr  string
		count int
	}
	entries := []entry{}
	for addr, count := range barkeeps {
		entries = append(entries, entry{addr, count})
	}
	for i := 0; i < len(entries); i++ {
		best := i
		for j := i + 1; j < len(entries); j++ {
			if entries[j].count > entries[best].count || (entries[j].count == entries[best].count && entries[j].addr < entries[best].addr) {
				best = j
			}
		}
		entries[i], entries[best] = entries[best], entries[i]
	}
	if len(entries) == 0 {
		return "Nobody has poured a round yet.\n\n"
	}
	var b strings.Builder
	for i := 0; i < len(entries) && i < limit; i++ {
		b.WriteString(strconv.Itoa(i+1) + ". " + short(entries[i].addr) + ", " + strconv.Itoa(entries[i].count) + " " + plural(entries[i].count, "round", "rounds") + "\n")
	}
	b.WriteString("\n")
	return b.String()
}

func renderHall() string {
	var b strings.Builder
	b.WriteString("# Hall of fame\n\n")
	if len(hall) == 0 {
		b.WriteString("No season has finished yet.\n\n")
	} else {
		b.WriteString("| Season | Rules | Champion | Share | Crowned at epoch |\n")
		b.WriteString("|---|---|---|---|---|\n")
		for i := len(hall) - 1; i >= 0; i-- {
			h := hall[i]
			sp := species[h.Species]
			b.WriteString("| " + strconv.Itoa(h.Season) + " | " + dilemma.SeasonFor(h.Season).Name + " | " + link(sp.Name, "species/"+strconv.Itoa(sp.ID)) + " | " + dilemma.Percent(h.ShareBP) + " | " + strconv.Itoa(h.Epoch) + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("## Top barkeeps\n\n")
	b.WriteString(renderBarkeeps(10))
	b.WriteString(link("Back to the tavern", ""))
	return b.String()
}

func renderSpecies(id int) string {
	sp := species[id]
	st, _ := dilemma.Parse(sp.Code)
	var b strings.Builder
	b.WriteString("# " + sp.Name + " (#" + strconv.Itoa(id) + ")\n\n")
	b.WriteString("Code `" + sp.Code + "`, created by " + short(sp.Creator) + " at epoch " + strconv.Itoa(sp.Born) + ".\n\n")
	b.WriteString("Lineage: " + lineage(id) + "\n\n")
	if sp.Died >= 0 {
		b.WriteString("Extinct since epoch " + strconv.Itoa(sp.Died) + ".\n\n")
	}

	b.WriteString("## States\n\n")
	b.WriteString("| State | Plays | If opponent cooperates, go to | If opponent defects, go to |\n")
	b.WriteString("|---|---|---|---|\n")
	for i := 0; i < st.N; i++ {
		start := ""
		if i == 0 {
			start = " (start)"
		}
		b.WriteString("| " + strconv.Itoa(i) + start + " | " + dilemma.ActionName(st.Act[i]) + " | " + strconv.Itoa(st.Next[i][0]) + " | " + strconv.Itoa(st.Next[i][1]) + " |\n")
	}
	b.WriteString("\n")

	row := -1
	for k, lid := range living {
		if lid == id {
			row = k
		}
	}
	if row >= 0 {
		params := currentParams()
		matrix := currentMatrix()
		b.WriteString("## Alive with " + dilemma.Percent(shares[row]) + " of the dish\n\n")
		b.WriteString("Average score per round against each living opponent.\n\n")
		b.WriteString("| Opponent | This strategy | Opponent |\n")
		b.WriteString("|---|---|---|\n")
		for k, lid := range living {
			opp := species[lid]
			b.WriteString("| " + link(opp.Name, "species/"+strconv.Itoa(opp.ID)) + " | " + dilemma.Ratio2(matrix[row][k], params.Rounds) + " | " + dilemma.Ratio2(matrix[k][row], params.Rounds) + " |\n")
		}
		b.WriteString("\n")
	}

	children := []string{}
	for _, other := range species {
		if other.Parent == id {
			children = append(children, link(other.Name, "species/"+strconv.Itoa(other.ID)))
		}
	}
	if len(children) > 0 {
		b.WriteString("## Forks\n\n" + strings.Join(children, ", ") + "\n\n")
	}
	b.WriteString(link("Back to the tavern", ""))
	return b.String()
}

func renderRules() string {
	var b strings.Builder
	b.WriteString("# Rules\n\n")
	b.WriteString("## What a strategy is\n\n")
	b.WriteString("A strategy is a Moore machine with one to five states. Each state either cooperates or defects, and names the next state for each thing the opponent just did. State 0 is where every match starts.\n\n")
	b.WriteString("## The code\n\n")
	b.WriteString("Each state takes three characters: the action (`C` or `D`), the next state if the opponent cooperated, and the next state if the opponent defected. States are written one after another.\n\n")
	b.WriteString("| Strategy | Code | Reading |\n|---|---|---|\n")
	b.WriteString("| Always Defect | `D00` | one state that defects forever |\n")
	b.WriteString("| Tit for Tat | `C01D01` | cooperate, then copy the opponent's last move |\n")
	b.WriteString("| Grim Trigger | `C01D11` | cooperate until betrayed, then defect forever |\n")
	b.WriteString("| Pavlov | `C01D10` | repeat the last move if it paid well, otherwise switch |\n\n")
	b.WriteString("## Calling the tavern\n\n")
	b.WriteString("- `Register(name, code)` enters a new strategy.\n")
	b.WriteString("- `Fork(parentID, name, state, action, nextOnC, nextOnD)` copies a strategy and rewrites one state. Use an empty action and -1 for a next state to keep the parent's value.\n")
	b.WriteString("- `Advance()` pours the next round once " + strconv.Itoa(MinBlocksPerEpoch) + " blocks have passed.\n\n")
	b.WriteString("## The dish\n\n")
	b.WriteString("Every strategy plays every other strategy, and itself, in a repeated match. Population share then moves in proportion to how well each strategy scored against the current mix. Anything below " + dilemma.Percent(ExtinctBP) + " goes extinct. At most " + strconv.Itoa(MaxLiving) + " strategies live at once, and the weakest makes room for a newcomer. At the start of each season a stranger walks in: the classic strategy not currently in the dish that would score best against it, entering with " + dilemma.Percent(EntryBP) + " of the dish.\n\n")
	b.WriteString("## Seasons\n\n")
	b.WriteString("Every " + strconv.Itoa(EpochsPerSeason) + " epochs the season ends, the leader is crowned in the hall of fame, and the payoff rules change.\n\n")
	b.WriteString("| Season rules | Temptation | Reward | Punishment | Sucker | Rounds per match |\n|---|---|---|---|---|---|\n")
	for _, s := range dilemma.Seasons() {
		p := s.Params
		b.WriteString("| " + s.Name + " | " + strconv.Itoa(p.T) + " | " + strconv.Itoa(p.R) + " | " + strconv.Itoa(p.P) + " | " + strconv.Itoa(p.S) + " | " + strconv.Itoa(p.Rounds) + " |\n")
	}
	b.WriteString("\n" + link("Back to the tavern", ""))
	return b.String()
}

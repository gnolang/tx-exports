package tinytrace

import "strconv"

const maxMoves = 8

var solutions []string
var recorded = make(map[string]int)

type replayResult struct {
	original        [3]int
	fixed           [3]int
	steps           []string
	firstDuplicate  int
	duplicateTicket int
}

// replay derives both queues from the moves. No client-supplied results are used.
func replay(trace string) replayResult {
	var result replayResult
	if len(trace) == 0 || len(trace) > maxMoves {
		return result
	}
	// Check the whole input, including characters after a possible duplicate.
	for _, guest := range trace {
		if guest < 'A' || guest > 'C' {
			return result
		}
	}
	names := [3]string{"Asha", "Ben", "Cy"}
	active, issued := 0, 0
	for move, guest := range trace {
		slot := int(guest - 'A')
		if result.original[slot] != 0 {
			result.original[slot], result.fixed[slot] = 0, 0
			active--
			result.steps = append(result.steps, names[slot]+" leaves")
			continue
		}
		active++
		issued++
		result.steps = append(result.steps, names[slot]+" joins")
		for _, ticket := range result.original {
			if ticket == active {
				result.firstDuplicate = move + 1
				result.duplicateTicket = active
			}
		}
		result.original[slot], result.fixed[slot] = active, issued
		if result.firstDuplicate != 0 {
			return result
		}
	}
	return result
}

// Replay returns the one-based first duplicate move, or zero for invalid input
// or no duplicate. Verify also requires that this be the final submitted move.
func Replay(trace string) int {
	return replay(trace).firstDuplicate
}

// Verify independently replays and records a trace ending at its first duplicate.
// Re-submitting a recorded trace returns its existing ID without adding a record.
func Verify(_ realm, trace string) int {
	if len(trace) == 0 || len(trace) > maxMoves {
		panic("submit between 1 and 8 moves")
	}
	for _, guest := range trace {
		if guest < 'A' || guest > 'C' {
			panic("moves must contain only A, B, or C")
		}
	}
	first := Replay(trace)
	if first == 0 {
		panic("trace has no duplicate ticket")
	}
	if first != len(trace) {
		panic("trace must end at the first duplicate ticket")
	}
	if id := recorded[trace]; id != 0 {
		return id
	}
	solutions = append(solutions, trace)
	id := len(solutions)
	recorded[trace] = id
	return id
}

// Render is public and read-only; viewing a replay never requires a wallet.
func Render(path string) string {
	if path == "" {
		out := "# TinyTrace · Double Ticket\n\nA playable debugging puzzle for Gnome Tavern.\n\n" +
			"A = Asha, B = Ben, C = Cy. Each move toggles that guest: join if absent, leave if present.\n\n" +
			"Submit 1–8 moves using **Actions → Verify**. The last move must produce the first duplicate. Try `ABAC`.\n\n" +
			"The realm replays your moves independently. Reading a recorded replay needs no wallet.\n\n" +
			"Verified traces: **" + strconv.Itoa(len(solutions)) + "**\n\n"
		start := len(solutions) - 10
		if start < 0 {
			start = 0
		}
		for i := start; i < len(solutions); i++ {
			id := strconv.Itoa(i + 1)
			out += "- [Replay #" + id + " · " + solutions[i] + "](./tinytrace:" + id + ")\n"
		}
		return out
	}
	// Fewer than 10,000 possible traces exist under the eight-move bound.
	if len(path) > 4 {
		return "# Replay unavailable\n\nNo verified trace exists at this replay ID."
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(solutions) {
		return "# Replay unavailable\n\nNo verified trace exists at this replay ID."
	}
	trace := solutions[id-1]
	result := replay(trace)
	out := "# Verified Double Ticket replay #" + strconv.Itoa(id) + "\n\n" +
		"Moves: **`" + trace + "`**\n\n" +
		"Accepted by the realm: the **first duplicate is on the final move**, move " + strconv.Itoa(result.firstDuplicate) + ".\n\n"
	for i, step := range result.steps {
		out += strconv.Itoa(i+1) + ". " + step + "\n"
	}
	out += "\n## Final queues\n\n| Guest | Original | Fixed |\n| --- | --- | --- |\n"
	names := [3]string{"Asha", "Ben", "Cy"}
	for i, name := range names {
		out += "| " + name + " | " + ticketLabel(result.original[i]) + " | " + ticketLabel(result.fixed[i]) + " |\n"
	}
	return out + "\n**Original:** duplicate #" + strconv.Itoa(result.duplicateTicket) + ".\n\n" +
		"**Fixed:** all active tickets are unique. A monotonically increasing counter never reuses a ticket.\n\n" +
		"This is a public, read-only replay of a recorded trace. No wallet is needed to read it."
}

func ticketLabel(ticket int) string {
	if ticket == 0 {
		return "Not in queue"
	}
	return "#" + strconv.Itoa(ticket)
}

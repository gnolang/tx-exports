// Package switch_room is a world's Switch Room, one order per floor.
// The order is the one the Signal Room created when the code was solved.
// A wrong order is a miss and is returned. The floor record stays in the Signal Room.
package switch_room

import (
	"strconv"
	"strings"

	chainpkg "chain"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/page/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/puzzle/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/run/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/tier/v1"
	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/lantern/lobby/v1"
	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/lantern/signal/v1"
)

// packagePath is this room. scripts/prepare-realms rewrites the world and the publisher.
const packagePath = "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/lantern/switch_room/v1"

// SetSwitches checks the floor's order. A wrong order is returned as a miss.
// outcome is "advanced" or "miss". key is empty on an open run.
func SetSwitches(cur realm, runID int64, floor int, order, key string) (outcome, reason string) {
	defer func() {
		if outcome == "miss" {
			if _, _, ended := signal.Ended(runID); ended {
				chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "SetSwitches", "outcome", "ended", "reason", "That order was incorrect. The run reached its attempt limit.")
				return
			}
		}
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "SetSwitches", "outcome", outcome, "reason", reason)
	}()
	caller := requireUser(cur)
	playerA, playerB, tierID := readyRun(runID)
	signal.RefuseKept(runID)
	if floor < 1 || floor > tier.Floors(tierID) {
		panic("That floor is outside this tier.")
	}
	actor := run.Seat(floor, run.Sequence)
	if !run.MayAct(floor, run.Sequence, seatOf(playerA, playerB, caller)) {
		panic(switchRefusal(actor))
	}
	_, _, _, _, codeAt, sequenceAt, _, _ := signal.Floor(runID, floor)
	if sequenceAt != 0 {
		return "advanced", ""
	}
	if codeAt == 0 {
		panic("Play the floors in order.")
	}
	expected, _, _, budgetEnded := signal.OpenSequence(cross(cur), runID, floor)
	if budgetEnded {
		return "ended", "This run has ended."
	}
	signal.MatchKey(runID, floor, key)
	if strings.Join(strings.Fields(order), " ") != expected {
		signal.AddSequenceMiss(cross(cur), runID, floor)
		return "miss", "That switch order is incorrect."
	}
	signal.NoteSequence(cross(cur), runID, floor)
	return "advanced", ""
}

// Hint records the next hint level for the open switch room. Either seat may call it.
// outcome is "hint" or "ended".
func Hint(cur realm, runID int64, floor int) (outcome, reason string) {
	defer func() {
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "Hint", "outcome", outcome, "reason", reason)
	}()
	caller := requireUser(cur)
	playerA, playerB, tierID := readyRun(runID)
	signal.RefuseKept(runID)
	if floor < 1 || floor > tier.Floors(tierID) {
		panic("That floor is outside this tier.")
	}
	if _, ok := run.SeatOf(playerA, playerB, caller); !ok {
		panic("Only a member of this run can take a hint.")
	}
	_, _, _, _, codeAt, sequenceAt, _, _ := signal.Floor(runID, floor)
	if codeAt == 0 || sequenceAt != 0 {
		panic("That room is not open.")
	}
	_, budgetEnded := signal.NoteSequenceHint(cross(cur), runID, floor)
	if budgetEnded {
		return "ended", "This run has ended."
	}
	return "hint", ""
}

// PuzzleVersion is the generator fingerprint.
func PuzzleVersion() string { return puzzle.PuzzleVersion() }

// Tiers is the difficulty table.
func Tiers() string { return tier.Tiers() }

// Render shows how the room works, or one run's room when path is its number.
func Render(path string) string {
	if path == "" {
		return "# Switch Room\n\n" +
			"The second room of every floor. Solving the floor's code in the " + page.Link("Signal Room", page.Web(prefix()+"signal/v1")) +
			" reveals a switch order, such as 2 4 1 3. The player whose turn it is here enters that order. " +
			"A wrong order is recorded as a miss.\n\n" +
			"Open a run's room by adding a colon and its number to this page's address, or " +
			page.Link("follow a run", page.Web(prefix()+"hub/v1")) + ".\n"
	}
	id, err := strconv.ParseInt(path, 10, 64)
	if err != nil || id < 1 || strconv.FormatInt(id, 10) != path {
		return missingRun()
	}
	_, _, tierID, split, _, ready, exists := lobby.GetRun(id)
	if !exists {
		return missingRun()
	}
	hub := prefix() + "hub/v1"
	out := page.Trail("Runs", page.Web(hub), "Run "+path, page.At(hub, path), "Switch Room") +
		"# Switch Room · run " + path + "\n\n"
	if !ready {
		return out + page.Alert(page.Note, "Not started", "This run has not started. "+page.Link("See the invitation", page.At(prefix()+"lobby/v1", path))+".")
	}
	floor, room := signal.Stage(id)
	if room != "sequence" {
		return out + page.Alert(page.Note, "Closed for now", "The Switch Room opens once a floor's code is solved. "+
			page.Link("See where the run is", page.At(hub, path))+".") + "## Floor " + strconv.Itoa(floor) + "\n\n" + signal.Scene(id, floor)
	}
	actor := "Player A"
	if run.Seat(floor, run.Sequence) == run.SeatB {
		actor = "Player B"
	}
	_, misses, _, hints, _, _, _, _ := signal.Floor(id, floor)
	tries := "Tries: no limit."
	if limit := tier.Attempts(tierID); limit > 0 {
		left := limit - misses
		if left < 0 {
			left = 0
		}
		tries = "Tries left: " + strconv.Itoa(left) + " of " + strconv.Itoa(limit) + "."
	}
	f := strconv.Itoa(floor)
	body := "Only that player's wallet can set them. " + tries + " Hints taken: " + strconv.Itoa(hints) + " of " +
		strconv.Itoa(tier.HintLevels(tierID)) + ".\n\n"
	hint := page.Button(page.Help(packagePath, "Hint", "runID", path, "floor", f), "Take a hint", "outline")
	if split {
		body += "This run is split. Set the switches from the player app, which holds your floor key.\n\n" + hint
	} else {
		body += page.Buttons(page.Button(page.Help(packagePath, "SetSwitches", "runID", path, "floor", f), "Set the switches", ""), hint)
	}
	return out + page.Alert(page.Info, "Floor "+f+": "+actor+" sets the switches", body) +
		"## Floor " + f + "\n\n" + signal.Scene(id, floor)
}

func missingRun() string {
	return "# Run not found\n\n" + page.Alert(page.Caution, "Run does not exist.", "Use a run number from the "+page.Link("Lobby", page.Web(prefix()+"lobby/v1"))+".")
}

// prefix is this world's path, ending in a slash.
func prefix() string {
	return strings.TrimSuffix(packagePath, "switch_room/v1")
}

func readyRun(runID int64) (playerA, playerB address, tierID string) {
	var split, accepted, ready, exists bool
	playerA, playerB, tierID, split, accepted, ready, exists = lobby.GetRun(runID)
	_ = split
	_ = accepted
	if !exists {
		panic("Run does not exist.")
	}
	if !ready {
		panic("This run is not ready.")
	}
	return playerA, playerB, tierID
}

func requireUser(cur realm) address {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("Connect a wallet and call the Switch Room directly.")
	}
	return cur.Previous().Address()
}

func seatOf(playerA, playerB, caller address) string {
	seat, _ := run.SeatOf(playerA, playerB, caller)
	return seat
}

func switchRefusal(actor string) string {
	if actor == run.SeatA {
		return "Only Player A can set the switches on this floor."
	}
	return "Only Player B can set the switches on this floor."
}

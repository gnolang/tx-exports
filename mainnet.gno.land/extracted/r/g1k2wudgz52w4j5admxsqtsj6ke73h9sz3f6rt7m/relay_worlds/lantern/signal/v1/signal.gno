// Package signal is a world's Signal Room, one code puzzle per floor.
// It also stores the floor record the Switch Room writes, so the two rooms
// do not import each other. A wrong code is a miss and is returned.
// A floor key that does not continue the chain is a refusal.
// The word list is seeded with Salt, the world's generator salt.
package signal

import (
	"encoding/hex"
	"strconv"
	"strings"

	chainpkg "chain"
	"chain/runtime"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/page/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/puzzle/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/run/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/tier/v1"
	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/lantern/lobby/v1"
)

const (
	// Salt is mixed into every floor seed of this world.
	Salt        = "lantern-v1" // world:salt
	worldName   = "Lantern"    // world:name
	packagePath = "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/lantern/signal/v1"
)

type floorState struct {
	missCode     int
	hintCode     int
	missSequence int
	hintSequence int
	codeAt       int64
	sequenceAt   int64
	revealed     string
	order        string
}

type ending struct {
	reason string
	floor  int
}

var (
	floors  avl.Tree
	endings avl.Tree
	kept    avl.Tree // run id -> floors the door banked
	openKey = hex.EncodeToString(puzzle.OpenKey())
)

// Solve checks the floor's code. A wrong word is returned as a miss.
// outcome is "advanced" or "miss".
func Solve(cur realm, runID int64, floor int, answer, key string) (outcome, reason string) {
	defer func() {
		if outcome == "miss" {
			if _, yes := ended(runID); yes {
				chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "Solve", "outcome", "ended", "reason", "That code was incorrect. The run reached its attempt limit.")
				return
			}
		}
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "Solve", "outcome", outcome, "reason", reason)
	}()
	caller := requireUser(cur, "Connect a wallet and call the Signal Room directly.")
	playerA, playerB, tierID, split, _ := readyRun(runID)
	RefuseKept(runID)
	if _, yes := ended(runID); yes {
		panic("This run has ended.")
	}
	floor = inTier(tierID, floor)
	actor := run.Seat(floor, run.Code)
	if !run.MayAct(floor, run.Code, seatOf(playerA, playerB, caller)) {
		panic(codeRefusal(actor))
	}
	state := loadFloor(runID, floor)
	if state.codeAt != 0 {
		return "advanced", ""
	}
	if !codeOpen(runID, floor) {
		panic("Play the floors in order.")
	}
	if tripBudget(runID, floor, tierID) {
		return "ended", "This run has ended."
	}
	revealed := acceptKey(cur, runID, split, state.revealed, key)
	state.revealed = revealed
	word := puzzle.GenerateCode(seed(runID, floor), keyBytes(revealed), tierID, floor).Word
	if strings.ToUpper(strings.TrimSpace(answer)) != word {
		next, over := run.Miss(state.missCode, tier.Attempts(tierID))
		state.missCode = next
		saveFloor(runID, floor, state)
		if over {
			saveEnd(runID, "attempts", floor)
		}
		return "miss", "That code is incorrect."
	}
	made := puzzle.GenerateOrderFor(seed(runID, floor), word, tierID, floor)
	state.order = puzzle.DescribeOrder(made)
	state.codeAt = runtime.ChainHeight()
	saveFloor(runID, floor, state)
	return "advanced", ""
}

// Hint records the next hint level for the open code room. Either seat may call it.
// outcome is "hint" or "ended".
func Hint(cur realm, runID int64, floor int) (outcome, reason string) {
	defer func() {
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "Hint", "outcome", outcome, "reason", reason)
	}()
	caller := requireUser(cur, "Connect a wallet and call the Signal Room directly.")
	playerA, playerB, tierID, _, _ := readyRun(runID)
	RefuseKept(runID)
	floor = inTier(tierID, floor)
	if _, ok := run.SeatOf(playerA, playerB, caller); !ok {
		panic("Only a member of this run can take a hint.")
	}
	if _, yes := ended(runID); yes {
		panic("This run has ended.")
	}
	if !codeOpen(runID, floor) {
		panic("That room is not open.")
	}
	if tripBudget(runID, floor, tierID) {
		return "ended", "This run has ended."
	}
	state := loadFloor(runID, floor)
	next, ok := run.Hint(state.hintCode, tier.HintLevels(tierID))
	if !ok {
		panic("No hints are left for this room.")
	}
	state.hintCode = next
	saveFloor(runID, floor, state)
	return "hint", ""
}

// Settle records a budget failure, or a member's lost-keys failure.
// An empty reason only records a budget that has already passed.
func Settle(cur realm, runID int64, reason string) {
	caller := requireUser(cur, "Connect a wallet and call the Signal Room directly.")
	playerA, playerB, tierID, split, _ := readyRun(runID)
	if _, yes := ended(runID); yes {
		return
	}
	RefuseKept(runID)
	floor, room := stageOf(runID, tierID)
	if room == "finale" {
		panic("This run has not ended.")
	}
	if tripBudget(runID, floor, tierID) {
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "Settle", "outcome", "ended", "reason", "The block budget has passed.")
		return
	}
	if reason == "keys" {
		if !split {
			panic("Only split runs can end for lost keys.")
		}
		if _, ok := run.SeatOf(playerA, playerB, caller); !ok {
			panic("Only a member of this run can settle lost keys.")
		}
		saveEnd(runID, "keys", floor)
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "Settle", "outcome", "ended", "reason", "Both seats’ run ended for lost keys.")
		return
	}
	if reason != "" {
		panic("Name why the run failed.")
	}
	panic("This run has not ended.")
}

// GetClue returns the open-mode code, and the switch order after the code is solved.
func GetClue(runID int64, floor int) string {
	_, _, tierID, split, _ := readyRun(runID)
	if split {
		panic("This run's floors are sealed.")
	}
	floor = inTier(tierID, floor)
	state := loadFloor(runID, floor)
	if _, yes := keptRun(runID); yes && state.codeAt == 0 {
		panic("The floors are clear.")
	}
	code := puzzle.GenerateCode(seed(runID, floor), puzzle.OpenKey(), tierID, floor)
	text := puzzle.DescribeCode(code)
	if state.order != "" {
		text += "\n" + state.order
	}
	return text
}

// OpenSequence is the Switch Room's check that this floor's switches are open.
// budgetEnded is true when this call recorded a budget failure. The caller returns it.
func OpenSequence(cur realm, runID int64, floor int) (order, revealed string, misses int, budgetEnded bool) {
	requireSwitch(cur)
	_, _, tierID, _, _ := readyRun(runID)
	floor = inTier(tierID, floor)
	if _, yes := ended(runID); yes {
		panic("This run has ended.")
	}
	RefuseKept(runID)
	if !sequenceOpen(runID, floor) {
		panic("Play the floors in order.")
	}
	if tripBudget(runID, floor, tierID) {
		return "", "", 0, true
	}
	state := loadFloor(runID, floor)
	return state.order, state.revealed, state.missSequence, false
}

// NoteSequence records the Switch Room's solve.
func NoteSequence(cur realm, runID int64, floor int) {
	requireSwitch(cur)
	_, _, tierID, _, _ := readyRun(runID)
	floor = inTier(tierID, floor)
	if _, yes := ended(runID); yes {
		panic("This run has ended.")
	}
	RefuseKept(runID)
	if !sequenceOpen(runID, floor) {
		panic("Play the floors in order.")
	}
	state := loadFloor(runID, floor)
	state.sequenceAt = runtime.ChainHeight()
	saveFloor(runID, floor, state)
}

// AddSequenceMiss records one wrong switch order.
func AddSequenceMiss(cur realm, runID int64, floor int) (misses int, over bool) {
	requireSwitch(cur)
	_, _, tierID, _, _ := readyRun(runID)
	floor = inTier(tierID, floor)
	if _, yes := ended(runID); yes {
		panic("This run has ended.")
	}
	RefuseKept(runID)
	if !sequenceOpen(runID, floor) {
		panic("Play the floors in order.")
	}
	state := loadFloor(runID, floor)
	next, endedRun := run.Miss(state.missSequence, tier.Attempts(tierID))
	state.missSequence = next
	saveFloor(runID, floor, state)
	if endedRun {
		saveEnd(runID, "attempts", floor)
	}
	return next, endedRun
}

// NoteSequenceHint records one hint on the open switch room.
// budgetEnded is true when this call recorded a budget failure instead of a hint.
func NoteSequenceHint(cur realm, runID int64, floor int) (level int, budgetEnded bool) {
	requireSwitch(cur)
	_, _, tierID, _, _ := readyRun(runID)
	floor = inTier(tierID, floor)
	if _, yes := ended(runID); yes {
		panic("This run has ended.")
	}
	RefuseKept(runID)
	if !sequenceOpen(runID, floor) {
		panic("That room is not open.")
	}
	if tripBudget(runID, floor, tierID) {
		return 0, true
	}
	state := loadFloor(runID, floor)
	next, ok := run.Hint(state.hintSequence, tier.HintLevels(tierID))
	if !ok {
		panic("No hints are left for this room.")
	}
	state.hintSequence = next
	saveFloor(runID, floor, state)
	return next, false
}

// MatchKey refuses a floor key other than the one this floor already revealed.
func MatchKey(runID int64, floor int, key string) {
	_, _, tierID, split, _, _, exists := lobby.GetRun(runID)
	if !exists {
		panic("Run does not exist.")
	}
	floor = inTier(tierID, floor)
	state := loadFloor(runID, floor)
	if state.revealed == "" {
		panic("Play the floors in order.")
	}
	if !split {
		if key == "" {
			return
		}
	}
	got, ok := canon(key)
	if !ok || got != state.revealed {
		panic("That floor key doesn't match this run.")
	}
}

// Floor reports the stored record for one floor.
func Floor(runID int64, floor int) (missCode, missSequence, hintCode, hintSequence int, codeHeight, sequenceHeight int64, revealed, order string) {
	_, _, tierID, _, _ := readyRun(runID)
	floor = inTier(tierID, floor)
	state := loadFloor(runID, floor)
	return state.missCode, state.missSequence, state.hintCode, state.hintSequence, state.codeAt, state.sequenceAt, state.revealed, state.order
}

// Ended reports a failure. yes is false while the run can still be played.
func Ended(runID int64) (reason string, floor int, yes bool) {
	if _, _, _, _, _, _, exists := lobby.GetRun(runID); !exists {
		panic("Run does not exist.")
	}
	end, yes := ended(runID)
	return end.reason, end.floor, yes
}

// Cleared is how many floors have a solved switch room.
func Cleared(runID int64) int {
	_, _, tierID, _, _ := readyRun(runID)
	n := 0
	for floor := 1; floor <= tier.Floors(tierID); floor++ {
		if loadFloor(runID, floor).sequenceAt != 0 {
			n++
		}
	}
	return n
}

// Seal records a confirmed bank. Only this world's Vault calls it.
// The run then refuses another floor. A second seal of the same floors is ignored.
func Seal(cur realm, runID int64, floors int) {
	requireDoor(cur)
	_, _, tierID, _, _ := readyRun(runID)
	if _, yes := ended(runID); yes {
		panic("This run has ended.")
	}
	if have, yes := keptRun(runID); yes {
		if have != floors {
			panic("The floors are clear.")
		}
		return
	}
	if floors < 1 || floors >= tier.Floors(tierID) {
		panic("A bank keeps floors already cleared, and stops before the last.")
	}
	if loadFloor(runID, floors).sequenceAt == 0 {
		panic("Play the floors in order.")
	}
	next := loadFloor(runID, floors+1)
	if next.missCode != 0 || next.codeAt != 0 {
		panic("Banking is only possible between floors.")
	}
	kept.Set(strconv.FormatInt(runID, 10), floors)
}

// Kept reports the floors a confirmed bank is holding. yes is false when the run is still open.
func Kept(runID int64) (floors int, yes bool) {
	if _, _, _, _, _, _, exists := lobby.GetRun(runID); !exists {
		return 0, false
	}
	return keptRun(runID)
}

// RefuseKept panics once the door has banked the run.
func RefuseKept(runID int64) {
	if _, yes := keptRun(runID); yes {
		panic("The floors are clear.")
	}
}

// Stage reports the open room: code, sequence, finale, banked, or ended.
func Stage(runID int64) (floor int, room string) {
	_, _, tierID, _, _ := readyRun(runID)
	return stageOf(runID, tierID)
}

// PuzzleVersion is the generator fingerprint.
func PuzzleVersion() string { return puzzle.PuzzleVersion() }

// Tiers is the difficulty table.
func Tiers() string { return tier.Tiers() }

// Floors is how many floors a run of this tier has. The door, the hub and the record ask the floor room.
func Floors(tierID string) int { return tier.Floors(tierID) }

// Budget is the block budget of each floor. Zero is no limit.
func Budget(tierID string) int { return tier.Budget(tierID) }

// Points is the world's own score for a run. This world ranks by blocks alone.
func Points(runID int64) int64 { return 0 }

// Winner is always empty. This world's two players are partners.
func Winner(runID int64) (winner, how string) { return "", "" }

// View is the shared floor record plus the switch order, once it exists.
func View(runID int64, floor int) (missCode, missSequence, hintCode, hintSequence int, codeHeight, sequenceHeight int64, revealed, detail string) {
	var order string
	missCode, missSequence, hintCode, hintSequence, codeHeight, sequenceHeight, revealed, order = Floor(runID, floor)
	detail = `{"order":"` + order + `"}`
	return
}

// Tally is the code room's counts and the switch room's counts.
func Tally(runID int64, floor int) (missCode, missSequence, hintCode, hintSequence int) {
	missCode, missSequence, hintCode, hintSequence, _, _, _, _ = Floor(runID, floor)
	return
}

// Untouched reports a floor whose code has not been missed or solved.
func Untouched(runID int64, floor int) bool {
	missCode, _, _, _, codeAt, _, _, _ := Floor(runID, floor)
	return missCode == 0 && codeAt == 0
}

// BankOpen reports how many floors are cleared when the next floor has not been touched.
func BankOpen(runID int64) (cleared int, yes bool) {
	floor, room := Stage(runID)
	if room != "code" || floor < 2 || !Untouched(runID, floor) {
		return 0, false
	}
	return floor - 1, true
}

// Replay is one floor. A split floor that is not solved stays sealed.
func Replay(runID int64, floor int) string {
	_, _, tierID, split, _, ready, exists := lobby.GetRun(runID)
	if !exists {
		return "Run does not exist.\n"
	}
	if floor < 1 || floor > tier.Floors(tierID) {
		return "That floor is outside this tier.\n"
	}
	if !ready {
		return "This run is not ready.\n"
	}
	_, _, _, _, codeAt, _, revealed, order := Floor(runID, floor)
	misses := missLine(runID, floor)
	if codeAt == 0 {
		if _, yes := Kept(runID); yes {
			return "The floors are clear.\n\n" + misses
		}
		if split {
			return "Sealed until this floor is solved.\n\n" + misses
		}
		return GetClue(runID, floor) + "\n\nThis floor is not solved yet.\n\n" + misses
	}
	text := puzzle.DescribeCode(puzzle.GenerateCode(seed(runID, floor), keyBytes(revealed), tierID, floor))
	if order != "" {
		text += "\n" + order
	}
	return text + "\n\n" + misses
}

// RoomLine is the hub's sentence for the open code or switch room, with a button to it.
func RoomLine(runID int64) string {
	floor, room := Stage(runID)
	id := strconv.FormatInt(runID, 10)
	if room == "sequence" {
		actor := "Player A"
		if run.Seat(floor, run.Sequence) == run.SeatB {
			actor = "Player B"
		}
		return "**Floor " + strconv.Itoa(floor) + " · switches.** " + actor + " sets the order.\n\n" +
			page.Buttons(page.Button(page.At(switchPath(), id), "Open the Switch Room", ""))
	}
	if room != "code" {
		return ""
	}
	actor := "Player A"
	if run.Seat(floor, run.Code) == run.SeatB {
		actor = "Player B"
	}
	return "**Floor " + strconv.Itoa(floor) + " · code.** " + actor + " solves the Signal Room.\n\n" +
		page.Buttons(page.Button(page.At(packagePath, id), "Open the Signal Room", ""))
}

// Scene is one floor for a gnoweb page: what is solved, the clue when it is public, and the counts.
func Scene(runID int64, floor int) string {
	_, _, tierID, split, _, ready, exists := lobby.GetRun(runID)
	if !exists {
		return "Run does not exist.\n"
	}
	if floor < 1 || floor > tier.Floors(tierID) {
		return "That floor is outside this tier.\n"
	}
	if !ready {
		return "This run has not started.\n"
	}
	state := loadFloor(runID, floor)
	_, banked := keptRun(runID)
	out := ""
	switch {
	case state.codeAt != 0:
		code := puzzle.GenerateCode(seed(runID, floor), keyBytes(state.revealed), tierID, floor)
		out += "The code was **" + code.Word + "**.\n\n" + lights(code)
		if state.order != "" {
			out += "Switch order: **" + state.order + "**\n\n"
		}
	case banked:
		out += "The floors are clear. This floor was not played.\n\n"
	case !codeOpen(runID, floor):
		out += "This floor is not reached yet.\n\n"
	case split:
		out += page.Alert(page.Note, "Sealed", "Each player holds half of this clue in the player app. It is shown here once the code is solved.")
	default:
		code := puzzle.GenerateCode(seed(runID, floor), puzzle.OpenKey(), tierID, floor)
		out += "Read each light as its letter to spell the code.\n\n" + lights(code)
	}
	attempts := "no limit"
	if limit := tier.Attempts(tierID); limit > 0 {
		attempts = strconv.Itoa(limit) + " per room"
	}
	return out + page.Table([]string{"Room", "Solved", "Misses", "Hints"}, [][]string{
		{"Code", page.Block(state.codeAt), strconv.Itoa(state.missCode), strconv.Itoa(state.hintCode)},
		{"Switches", page.Block(state.sequenceAt), strconv.Itoa(state.missSequence), strconv.Itoa(state.hintSequence)},
	}) + "Attempts: " + attempts + ".\n"
}

// lights is the clue's row of lights and its legend.
func lights(code puzzle.Code) string {
	var chips []string
	for _, c := range code.Sequence {
		chips = append(chips, "`"+c+"`")
	}
	var rows [][]string
	for i := range code.Letters {
		rows = append(rows, []string{"**" + code.Letters[i] + "**", code.Colors[i]})
	}
	return "Lights: " + strings.Join(chips, " → ") + "\n\n" + page.Table([]string{"Letter", "Colour"}, rows)
}

func missLine(runID int64, floor int) string {
	missCode, missSequence, hintCode, hintSequence, _, _, _, _ := Floor(runID, floor)
	return "Misses · " + strconv.Itoa(missCode) + " code, " + strconv.Itoa(missSequence) + " sequence\n\n" +
		"Hints · " + strconv.Itoa(hintCode) + " code, " + strconv.Itoa(hintSequence) + " sequence\n"
}

// Render shows how the room works, or one run's room when path is its number.
func Render(path string) string {
	if path == "" {
		return rulesPage()
	}
	id, err := strconv.ParseInt(path, 10, 64)
	if err != nil || id < 1 || strconv.FormatInt(id, 10) != path {
		return missingRun()
	}
	_, _, tierID, split, accepted, ready, exists := lobby.GetRun(id)
	if !exists {
		return missingRun()
	}
	out := page.Trail(worldName+" runs", page.Web(prefix()+"hub/v1"), "Run "+path, page.At(prefix()+"hub/v1", path), "Signal Room") +
		"# Signal Room · run " + path + "\n\n"
	if !ready {
		body := "Player B has not accepted the invitation yet."
		if accepted {
			body = "The run is waiting for its stake."
		}
		return out + page.Alert(page.Note, "Not started", body+" "+page.Link("See the invitation", page.At(prefix()+"lobby/v1", path))+".")
	}
	floor, room := stageOf(id, tierID)
	switch room {
	case "ended":
		reason, _, _ := Ended(id)
		out += page.Alert(page.Caution, "This run ended on floor "+strconv.Itoa(floor), page.Failure(reason)+" "+page.Link("See the run", page.At(prefix()+"hub/v1", path))+".")
	case "banked", "finale":
		out += page.Alert(page.Success, "The floors are clear", "Either player can open the vault.\n\n"+
			page.Button(page.Help(doorPath(), "OpenVault", "runID", path), "Open the vault", ""))
	case "sequence":
		actor := "Player A"
		if run.Seat(floor, run.Sequence) == run.SeatB {
			actor = "Player B"
		}
		out += page.Alert(page.Tip, "Floor "+strconv.Itoa(floor)+": the code is solved", actor+" sets the switches next.\n\n"+
			page.Button(page.At(switchPath(), path), "Open the Switch Room", ""))
	default:
		out += page.Alert(page.Info, "Floor "+strconv.Itoa(floor)+": "+seatName(run.Seat(floor, run.Code))+" enters the code", codeBody(id, floor, tierID, split, path))
	}
	return out + "## Floor " + strconv.Itoa(floor) + "\n\n" + Scene(id, floor)
}

func codeBody(id int64, floor int, tierID string, split bool, path string) string {
	state := loadFloor(id, floor)
	body := "Only that player's wallet can enter it. " + triesLine(tierID, state.missCode) + " " +
		"Hints taken: " + strconv.Itoa(state.hintCode) + " of " + strconv.Itoa(tier.HintLevels(tierID)) + "."
	if budget := tier.Budget(tierID); budget > 0 {
		if start := floorStart(id, floor); start > 0 {
			body += " The floor's budget ends at " + page.Block(start+int64(budget)) + "."
		}
	}
	body += "\n\n"
	f := strconv.Itoa(floor)
	if split {
		return body + "This run is split. Enter the code from the player app, which holds your floor key.\n\n" +
			page.Button(page.Help(packagePath, "Hint", "runID", path, "floor", f), "Take a hint", "outline")
	}
	return body + page.Buttons(
		page.Button(page.Help(packagePath, "Solve", "runID", path, "floor", f), "Enter the code", ""),
		page.Button(page.Help(packagePath, "Hint", "runID", path, "floor", f), "Take a hint", "outline"),
	)
}

func triesLine(tierID string, misses int) string {
	limit := tier.Attempts(tierID)
	if limit == 0 {
		return "Tries: no limit."
	}
	left := limit - misses
	if left < 0 {
		left = 0
	}
	return "Tries left: " + strconv.Itoa(left) + " of " + strconv.Itoa(limit) + "."
}

func floorStart(runID int64, floor int) int64 {
	if floor > 1 {
		return loadFloor(runID, floor-1).sequenceAt
	}
	_, at, _ := lobby.Heights(runID)
	return at
}

func seatName(seat string) string {
	if seat == run.SeatB {
		return "Player B"
	}
	return "Player A"
}

func rulesPage() string {
	out := "# Signal Room\n\n" +
		"Each " + worldName + " floor has two rooms, played by the two players in turn.\n\n" +
		"1. **Signal Room.** One player reads a row of coloured lights and a legend of letters, and enters the word the lights spell.\n" +
		"2. **Switch Room.** Solving the code reveals a switch order. The other player sets the switches in that order.\n" +
		"3. **Next floor.** The players swap rooms on every floor. Between floors they can agree to bank the floors cleared so far.\n\n" +
		"A wrong code or order is recorded as a miss. Hints help and add blocks to the score. " +
		"On a split run each player sees only half of every clue, so the two have to talk.\n\n" +
		"## Tiers\n\n"
	var rows [][]string
	for _, id := range []string{tier.Gentle, tier.Standard, tier.Hard} {
		attempts, budget := "no limit", "no limit"
		if n := tier.Attempts(id); n > 0 {
			attempts = strconv.Itoa(n)
		}
		if n := tier.Budget(id); n > 0 {
			budget = page.Count(n, "block")
		}
		clue := "split or open"
		if tier.SplitLocked(id) {
			clue = "split"
		}
		rows = append(rows, []string{"**" + page.Tier(id) + "**", strconv.Itoa(tier.Floors(id)), attempts, strconv.Itoa(tier.HintLevels(id)), budget, clue})
	}
	out += page.Table([]string{"Tier", "Floors", "Tries per room", "Hints per room", "Budget per floor", "Clue"}, rows)
	return out + "Open a run's room by adding a colon and its number to this page's address, or "+
		page.Link("follow a run", page.Web(prefix()+"hub/v1")) + ".\n\n" +
		page.Buttons(page.Button(page.Web(prefix()+"lobby/v1"), "Start in the Lobby", ""))
}

func missingRun() string {
	return page.Trail("Signal Room", page.Web(packagePath), "Not found") + "# Run not found\n\n" +
		page.Alert(page.Caution, "Run does not exist.", "Use a run number from the "+page.Link("Lobby", page.Web(prefix()+"lobby/v1"))+".")
}

// prefix is this world's path, ending in a slash.
func prefix() string {
	return strings.TrimSuffix(packagePath, "signal/v1")
}

func acceptKey(cur realm, runID int64, split bool, have, key string) string {
	if !split {
		if key == "" {
			return openKey
		}
		got, ok := canon(key)
		if !ok || got != openKey {
			panic("That floor key doesn't match this run.")
		}
		return openKey
	}
	got, ok := canon(key)
	if !ok {
		panic("That floor key doesn't match this run.")
	}
	if have != "" {
		if got != have {
			panic("That floor key doesn't match this run.")
		}
		return have
	}
	lobby.NoteHead(cross(cur), runID, got)
	return got
}

func readyRun(runID int64) (playerA, playerB address, tierID string, split, ready bool) {
	var accepted, exists bool
	playerA, playerB, tierID, split, accepted, ready, exists = lobby.GetRun(runID)
	_ = accepted
	if !exists {
		panic("Run does not exist.")
	}
	if !ready {
		panic("This run is not ready.")
	}
	return playerA, playerB, tierID, split, ready
}

func inTier(tierID string, floor int) int {
	if floor < 1 || floor > tier.Floors(tierID) {
		panic("That floor is outside this tier.")
	}
	return floor
}

func codeOpen(runID int64, floor int) bool {
	if loadFloor(runID, floor).codeAt != 0 {
		return false
	}
	if floor == 1 {
		return true
	}
	return loadFloor(runID, floor-1).sequenceAt != 0
}

func sequenceOpen(runID int64, floor int) bool {
	state := loadFloor(runID, floor)
	if state.codeAt == 0 || state.sequenceAt != 0 {
		return false
	}
	if floor == 1 {
		return true
	}
	return loadFloor(runID, floor-1).sequenceAt != 0
}

func stageOf(runID int64, tierID string) (int, string) {
	if end, yes := ended(runID); yes {
		return end.floor, "ended"
	}
	if floors, yes := keptRun(runID); yes {
		return floors, "banked"
	}
	n := tier.Floors(tierID)
	for floor := 1; floor <= n; floor++ {
		state := loadFloor(runID, floor)
		if state.codeAt == 0 {
			return floor, "code"
		}
		if state.sequenceAt == 0 {
			return floor, "sequence"
		}
	}
	return n, "finale"
}

// BudgetExpired reports the same deadline used by room moves and settlement.
func BudgetExpired(runID int64, floor int) bool {
	_, _, tierID, _, _ := readyRun(runID)
	return budgetExpired(runID, inTier(tierID, floor), tierID)
}

// SettleBankDeadline lets the Vault record an expired landing atomically.
func SettleBankDeadline(cur realm, runID int64) bool {
	requireDoor(cur)
	_, _, tierID, _, _ := readyRun(runID)
	floor, room := stageOf(runID, tierID)
	return room == "code" && floor > 1 && tripBudget(runID, floor, tierID)
}

func tripBudget(runID int64, floor int, tierID string) bool {
	if _, yes := ended(runID); yes {
		return false
	}
	if !budgetExpired(runID, floor, tierID) {
		return false
	}
	saveEnd(runID, "budget", floor)
	return true
}

func budgetExpired(runID int64, floor int, tierID string) bool {
	budget := tier.Budget(tierID)
	if budget == 0 {
		return false
	}
	_, acceptedAt, ok := lobby.Heights(runID)
	if !ok || acceptedAt < 1 {
		return false
	}
	start := acceptedAt
	if floor > 1 {
		start = loadFloor(runID, floor-1).sequenceAt
	}
	if start < 1 {
		return false
	}
	return runtime.ChainHeight() >= start+int64(budget)
}

func seed(runID int64, floor int) []byte {
	return puzzle.Seed([]byte(Salt), runID, floor)
}

func keyBytes(revealed string) []byte {
	raw, err := hex.DecodeString(revealed)
	if err != nil {
		panic("That floor key doesn't match this run.")
	}
	return raw
}

func canon(text string) (string, bool) {
	if len(text) != hex.EncodedLen(32) {
		return "", false
	}
	raw, err := hex.DecodeString(text)
	if err != nil || len(raw) != 32 {
		return "", false
	}
	return hex.EncodeToString(raw), true
}

func seatOf(playerA, playerB, caller address) string {
	seat, _ := run.SeatOf(playerA, playerB, caller)
	return seat
}

func codeRefusal(actor string) string {
	if actor == run.SeatB {
		return "Only Player B can solve the Signal Room on this floor."
	}
	return "Only Player A can solve the Signal Room on this floor."
}

func requireUser(cur realm, msg string) address {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic(msg)
	}
	return cur.Previous().Address()
}

func requireSwitch(cur realm) {
	if !cur.IsCurrent() {
		panic("The Switch Room records the switches.")
	}
	prev := cur.Previous()
	if !prev.IsCode() || prev.IsEphemeral() || prev.PkgPath() != switchPath() {
		panic("The Switch Room records the switches.")
	}
}

func switchPath() string {
	return strings.TrimSuffix(packagePath, "signal/v1") + "switch_room/v1"
}

func requireDoor(cur realm) {
	if !cur.IsCurrent() {
		panic("The Vault seals a banked run.")
	}
	prev := cur.Previous()
	if !prev.IsCode() || prev.IsEphemeral() || prev.PkgPath() != doorPath() {
		panic("The Vault seals a banked run.")
	}
}

func doorPath() string {
	return strings.TrimSuffix(packagePath, "signal/v1") + "vault/v1"
}

func keptRun(runID int64) (int, bool) {
	floors, ok := kept.Get(strconv.FormatInt(runID, 10)).(int)
	return floors, ok
}

func floorKey(runID int64, floor int) string {
	return strconv.FormatInt(runID, 10) + "/" + strconv.Itoa(floor)
}

func loadFloor(runID int64, floor int) floorState {
	state, _ := floors.Get(floorKey(runID, floor)).(floorState)
	return state
}

func saveFloor(runID int64, floor int, state floorState) {
	floors.Set(floorKey(runID, floor), state)
}

func ended(runID int64) (ending, bool) {
	end, ok := endings.Get(strconv.FormatInt(runID, 10)).(ending)
	return end, ok
}

func saveEnd(runID int64, reason string, floor int) {
	endings.Set(strconv.FormatInt(runID, 10), ending{reason: reason, floor: floor})
}

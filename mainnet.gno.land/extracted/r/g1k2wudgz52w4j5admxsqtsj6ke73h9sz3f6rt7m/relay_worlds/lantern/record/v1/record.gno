// Package record is a world's record. The world values below are filled in per world by scripts/prepare-realms.
// Guest rooms read it. They never read the Vault, so a later Vault can be allowlisted
// without stranding them. Each allowed Vault is bound to one Lobby, and a result is
// stored under that Lobby and its run ID, so a replacement Lobby that restarts run
// numbering never collides with an earlier one. Every run read names the Lobby.
// Each tier and clue mode has a board of each pair's best result: more floors banked,
// then fewer score blocks. In a versus world, such as the Duel, the two seats play each
// other: a result names the winner, and each tier has a table of players instead.
package record

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/board/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/page/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/tier/v1"

	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/names/v1"
)

const (
	world       = "lantern" // world:id
	worldName   = "Lantern" // world:name
	packagePath = "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/lantern/record/v1"
	maxRows     = 50
	// openOnly is true for a world whose floors hide nothing, so every run is open.
	openOnly = false // world:open
	// maxPoints bounds a world's points, such as Orchard's harvest, so the board key stays fixed-width.
	maxPoints = 1_000_000_000
	// versus is true for a world whose seats play each other. Its results name a winner
	// and feed a table of players, not a board of pairs.
	versus = false // world:versus
)

// ResultDraft is the result a Vault submits. The record computes the score.
type ResultDraft struct {
	PlayerA    address
	PlayerB    address
	Tier       string
	Split      bool
	Banked     int
	Reached    int
	Outcome    string
	Failed     string
	AcceptedAt int64
	EndedAt    int64
	Misses     int
	Hints      int
	HintSum    int
	// Floors is this run's floor count, from the world's floor room.
	Floors int
	// Points is a world's own score, such as Orchard's harvest. More is better. A world without points sends 0.
	Points int64
	// Winner is "a", "b", or "" for a draw. How is the ending, such as "mate".
	// Both are set only in a versus world.
	Winner string
	How    string
}

type stored struct {
	lobby      string
	runID      int64
	playerA    address
	playerB    address
	tier       string
	split      bool
	banked     int
	reached    int
	outcome    string
	failed     string
	acceptedAt int64
	endedAt    int64
	misses     int
	hints      int
	hintSum    int
	elapsed    int64
	score      int64
	floors     int
	points     int64
	winner     string
	how        string
}

// standing is one player's games in one tier of a versus world.
type standing struct {
	player address
	wins   int
	draws  int
	losses int
}

var (
	results avl.Tree // lobby path and run id -> stored
	bests   avl.Tree // pair, tier and clue mode -> personal-best result key
	boards  avl.Tree // tier and clue mode -> result keys ordered by score
	vaults  avl.Tree // vault package path -> the lobby path it writes for
	lobbies avl.Tree // lobby path -> true, every Lobby a Vault was ever bound to
	players avl.Tree // tier and player -> standing, in a versus world
	tables  avl.Tree // tier -> rank keys ordered by score, in a versus world
)

// AllowVault lets one Vault package write results for one Lobby's runs.
// The operator calls it directly. The Vault cannot choose another Lobby later.
func AllowVault(cur realm, path, lobby string) {
	requireOperator(cur)
	validPath(path)
	validPath(lobby)
	if path == packagePath || lobby == packagePath {
		panic("The record cannot list itself.")
	}
	if path == lobby {
		panic("A vault and its Lobby are separate realms.")
	}
	if vaults.Has(path) {
		panic("That vault is already allowed.")
	}
	vaults.Set(path, lobby)
	lobbies.Set(lobby, true)
}

// DropVault removes a Vault package from the allowlist. Results already stored stay.
func DropVault(cur realm, path string) {
	requireOperator(cur)
	if !vaults.Has(path) {
		panic("That vault is not allowed.")
	}
	vaults.Remove(path)
}

// MakeDraft builds a result in this realm. Another realm cannot allocate the struct itself.
func MakeDraft(playerA, playerB address, tierID string, split bool, banked, reached int, outcome, failed string, acceptedAt, endedAt int64, misses, hints, hintSum, floors int, points int64, winner, how string) ResultDraft {
	return ResultDraft{
		PlayerA: playerA, PlayerB: playerB, Tier: tierID, Split: split,
		Banked: banked, Reached: reached, Outcome: outcome, Failed: failed,
		AcceptedAt: acceptedAt, EndedAt: endedAt,
		Misses: misses, Hints: hints, HintSum: hintSum,
		Floors: floors, Points: points,
		Winner: winner, How: how,
	}
}

// WriteResult stores one run under the calling Vault's Lobby.
// A second write of the same run is refused. A pair's slower win is stored and left off the board.
func WriteResult(cur realm, runID int64, draft ResultDraft) {
	lobby := requireVault(cur)
	if runID < 1 {
		panic("Run does not exist.")
	}
	id := resultKey(lobby, runID)
	if results.Has(id) {
		panic("That run is already recorded.")
	}
	entry := checked(draft)
	entry.lobby = lobby
	entry.runID = runID
	if versus {
		updateStandings(entry)
	} else if won(entry) {
		updateBest(id, entry)
	}
	results.Set(id, entry)
}

// HasWon reports whether the Lobby's run finished or banked at least one floor.
// In a versus world every recorded game is finished, so it reports that the game was played out.
func HasWon(lobby string, runID int64) bool {
	entry, ok := load(lobby, runID)
	return ok && won(entry)
}

// IsMember reports whether the wallet is a seat on the Lobby's recorded run.
func IsMember(lobby string, runID int64, wallet address) bool {
	entry, ok := load(lobby, runID)
	return ok && (wallet == entry.playerA || wallet == entry.playerB)
}

// WonAt reports the block height of a win. It is 0 when the run has no win.
func WonAt(lobby string, runID int64) int64 {
	entry, ok := load(lobby, runID)
	if !ok || !won(entry) {
		return 0
	}
	return entry.endedAt
}

// Result returns one of the Lobby's runs as JSON.
func Result(lobby string, runID int64) string {
	entry, ok := load(lobby, runID)
	if !ok {
		panic("Run does not exist.")
	}
	return resultJSON(entry)
}

// IsLobby reports whether a Vault was ever allowed to write for this Lobby.
func IsLobby(lobby string) bool { return lobbies.Has(lobby) }

// LeaderboardMode returns a page from the top 100 personal bests.
func LeaderboardMode(tierID string, split bool, offset, limit int) string {
	if !tier.Known(tierID) {
		panic("Unknown tier.")
	}
	if offset < 0 || limit < 1 || limit > maxRows {
		panic("Use a non-negative offset and a limit between 1 and 50.")
	}
	tree, _ := boards.Get(boardKey(tierID, split)).(*avl.Tree)
	if tree == nil || offset >= 100 || offset >= tree.Size() {
		return "[]"
	}
	if limit > 100-offset {
		limit = 100 - offset
	}
	var items []string
	tree.IterateByOffset(offset, limit, func(_ string, value any) bool {
		entry, _ := results.Get(value.(string)).(stored)
		items = append(items, rowJSON(entry, offset+len(items)+1))
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

// Standings returns a page of a versus world's table for one tier: more points first
// (a win is 2, a draw 1), then fewer losses. Other worlds return an empty page.
func Standings(tierID string, offset, limit int) string {
	if !tier.Known(tierID) {
		panic("Unknown tier.")
	}
	if offset < 0 || limit < 1 || limit > maxRows {
		panic("Use a non-negative offset and a limit between 1 and 50.")
	}
	tree, _ := tables.Get(tierID).(*avl.Tree)
	if tree == nil || offset >= tree.Size() {
		return "[]"
	}
	var items []string
	tree.IterateByOffset(offset, limit, func(_ string, value any) bool {
		row, _ := players.Get(playerKey(tierID, value.(address))).(standing)
		items = append(items, standingJSON(row, offset+len(items)+1))
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

// StandingOf returns one player's row in a versus world's tier, or {} before their first game.
func StandingOf(player address, tierID string) string {
	if !tier.Known(tierID) {
		panic("Unknown tier.")
	}
	row, ok := players.Get(playerKey(tierID, player)).(standing)
	if !ok {
		return "{}"
	}
	return standingJSON(row, 0)
}

// PairBest returns the pair's best result for a tier and clue mode.
func PairBest(a, b address, tierID string, split bool) string {
	if !tier.Known(tierID) {
		panic("Unknown tier.")
	}
	if !a.IsValid() || !b.IsValid() || a == b {
		return "{}"
	}
	id, _ := bests.Get(pairMode(a, b, tierID, split)).(string)
	entry, ok := results.Get(id).(stored)
	if !ok {
		return "{}"
	}
	return resultJSON(entry)
}

// RankOf returns the run's 1-based public rank, or zero outside the top 100.
// A run that is not its pair's best in its tier and clue mode is not ranked.
func RankOf(lobby string, runID int64) int {
	entry, ok := load(lobby, runID)
	if !ok {
		return 0
	}
	id := resultKey(lobby, runID)
	if best, _ := bests.Get(pairMode(entry.playerA, entry.playerB, entry.tier, entry.split)).(string); best != id {
		return 0
	}
	tree, _ := boards.Get(boardKey(entry.tier, entry.split)).(*avl.Tree)
	if tree == nil {
		return 0
	}
	index, rank := 0, 0
	tree.IterateByOffset(0, 100, func(_ string, value any) bool {
		index++
		if value.(string) == id {
			rank = index
			return true
		}
		return false
	})
	return rank
}

// Render shows the record, or one run ID's results for every bound Lobby.
func Render(path string) string {
	if path == "" {
		return homePage()
	}
	id, err := strconv.ParseInt(path, 10, 64)
	if err != nil || id <= 0 || strconv.FormatInt(id, 10) != path {
		return notFound()
	}
	var found []stored
	lobbies.Iterate("", "", func(lobby string, _ any) bool {
		if entry, ok := load(lobby, id); ok {
			found = append(found, entry)
		}
		return false
	})
	if len(found) == 0 {
		return page.Trail(worldName+" record", page.Web(packagePath), "Run "+path) +
			"# " + worldName + " run " + path + "\n\n" +
			page.Alert(page.Note, "Not recorded yet", "The door writes a run here once it ends. "+
				page.Link("Follow the run", page.At(prefix()+"hub/v1", path))+" until then.")
	}
	out := page.Trail(worldName+" record", page.Web(packagePath), "Run "+path) +
		"# " + worldName + " run " + path + "\n\n"
	for _, entry := range found {
		if len(found) > 1 {
			out += "## From " + page.Link(entry.lobby, page.Web(entry.lobby)) + "\n\n"
		}
		out += resultPage(entry)
	}
	return out
}

func homePage() string {
	out := "# " + worldName + " record\n\n" +
		"The door writes each " + worldName + " run here once, when it ends. Guest rooms read wins from this page's realm, " +
		"so a new door can be allowed later without stranding them.\n\n" +
		page.Buttons(
			page.Button(page.At(prefix()+"hub/v1", "board"), "Boards", ""),
			page.Button(page.Web(prefix()+"lobby/v1"), "Lobby", "outline"),
		)
	out += "## Boards\n\n"
	noun := "Ranked pairs"
	if versus {
		noun = "Players"
	}
	var rows [][]string
	for _, id := range []string{tier.Gentle, tier.Standard, tier.Hard} {
		size := boardSize(id, true) + boardSize(id, false)
		if tree, _ := tables.Get(id).(*avl.Tree); tree != nil {
			size = tree.Size()
		}
		rows = append(rows, []string{"**" + page.Tier(id) + "**", strconv.Itoa(size), page.Link("Open the board", page.At(prefix()+"hub/v1", "board/"+id))})
	}
	out += page.Table([]string{"Tier", noun, " "}, rows)
	out += "## Doors allowed to write\n\n"
	rows = nil
	vaults.Iterate("", "", func(vault string, value any) bool {
		rows = append(rows, []string{page.Link(vault, page.Web(vault)), page.Link(value.(string), page.Web(value.(string)))})
		return false
	})
	if len(rows) == 0 {
		return out + "No door is allowed yet.\n"
	}
	return out + "Only these doors can write a result. Each writes for one Lobby.\n\n" +
		page.Table([]string{"Door", "Lobby"}, rows)
}

func resultPage(entry stored) string {
	id := strconv.FormatInt(entry.runID, 10)
	var out string
	switch {
	case versus:
		out = page.Alert(page.Success, page.Verdict(entry.winner, entry.how), "Recorded at "+page.Block(entry.endedAt)+".")
	case entry.outcome == "finished":
		body := "Every floor was cleared."
		if entry.floors == 1 {
			body = "The run was played to the end."
		}
		out = page.Alert(page.Success, "Finished", body+" Recorded at "+page.Block(entry.endedAt)+".")
	case entry.outcome == "banked":
		out = page.Alert(page.Success, "Banked "+page.Count(entry.banked, "floor"), "The pair kept the floors they had cleared. Recorded at "+page.Block(entry.endedAt)+".")
	default:
		title := "Failed"
		if entry.floors > 1 {
			title += " on floor " + strconv.Itoa(entry.reached)
		}
		out = page.Alert(page.Caution, title, page.Failure(entry.failed)+" Recorded at "+page.Block(entry.endedAt)+".")
	}
	facts := []string{
		"Player A", who(entry.playerA),
		"Player B", who(entry.playerB),
		"Tier", page.Tier(entry.tier),
	}
	if !openOnly {
		clue := "Open"
		if entry.split {
			clue = "Split"
		}
		facts = append(facts, "Clue", clue)
	}
	if !versus {
		if entry.floors > 1 {
			facts = append(facts, "Floors", strconv.Itoa(entry.banked)+" of "+strconv.Itoa(entry.floors)+" kept")
		}
		if entry.points > 0 || openOnly {
			facts = append(facts, "Points", strconv.FormatInt(entry.points, 10))
		}
		facts = append(facts, "Score", page.Count(int(entry.score), "block"),
			"Misses", strconv.Itoa(entry.misses), "Hints", strconv.Itoa(entry.hints))
	}
	rank := "Not ranked"
	if r := RankOf(entry.lobby, entry.runID); r > 0 {
		rank = "#" + strconv.Itoa(r) + " on the " + page.Tier(entry.tier) + " board"
	}
	if !versus {
		facts = append(facts, "Rank", rank)
	}
	facts = append(facts, "Accepted", page.Block(entry.acceptedAt), "Ended", page.Block(entry.endedAt), "Lobby", page.Link(entry.lobby, page.Web(entry.lobby)))
	out += page.Facts(facts...)
	if entry.lobby == prefix()+"lobby/v1" {
		out += page.Buttons(page.Button(page.At(prefix()+"hub/v1", id), "See the run", "outline"))
	}
	return out
}

func notFound() string {
	return page.Trail(worldName+" record", page.Web(packagePath), "Not found") +
		"# Run not found\n\n" + page.Alert(page.Caution, "Run does not exist.", "Use a run number, such as "+page.Link("run 1", page.At(packagePath, "1"))+".")
}

// prefix is this world's path, ending in a slash.
func prefix() string {
	return strings.TrimSuffix(packagePath, "record/v1")
}

func checked(d ResultDraft) stored {
	if !d.PlayerA.IsValid() || !d.PlayerB.IsValid() || d.PlayerA == d.PlayerB {
		panic("The two seats must be different wallets.")
	}
	if !tier.Known(d.Tier) {
		panic("Unknown tier.")
	}
	if openOnly && d.Split {
		panic("This world's runs are open.")
	}
	if !openOnly && !d.Split && tier.SplitLocked(d.Tier) {
		panic("This tier keeps the clue split.")
	}
	floors := d.Floors
	if floors < 1 || floors > 64 {
		panic("A run has between 1 and 64 floors.")
	}
	if d.Points < 0 || d.Points >= maxPoints {
		panic("Points must be between 0 and a billion.")
	}
	switch d.Outcome {
	case "finished":
		if d.Failed != "" || d.Banked != floors || d.Reached != floors {
			panic("A finished run banks every floor.")
		}
	case "banked":
		if d.Failed != "" || d.Banked < 1 || d.Banked >= floors || d.Reached != d.Banked {
			panic("A banked run stops before the last floor.")
		}
	case "failed":
		if d.Banked != 0 || d.Reached < 1 || d.Reached > floors || !knownFailure(d.Failed) {
			panic("A failed run names its floor and why it ended.")
		}
	default:
		panic("Use finished, banked, or failed.")
	}
	if d.AcceptedAt < 1 || d.EndedAt < d.AcceptedAt {
		panic("The finish is before the acceptance.")
	}
	if d.Misses < 0 || d.Hints < 0 || d.HintSum < 0 {
		panic("Misses and hints must not be negative.")
	}
	if versus {
		if d.Outcome != "finished" {
			panic("A game is recorded once it is over.")
		}
		if !knownHow(d.How) || (d.Winner == "") != drawHow(d.How) || (d.Winner != "" && d.Winner != "a" && d.Winner != "b") {
			panic("Name the winner and how the game ended.")
		}
	} else if d.Winner != "" || d.How != "" {
		panic("Only a versus world names a winner.")
	}
	elapsed := board.Elapsed(d.AcceptedAt, d.EndedAt, true)
	score := board.Blocks(elapsed, d.Misses, tier.MissPenalty(d.Tier), d.HintSum)
	return stored{
		playerA: d.PlayerA, playerB: d.PlayerB, tier: d.Tier, split: d.Split,
		banked: d.Banked, reached: d.Reached, outcome: d.Outcome, failed: d.Failed,
		acceptedAt: d.AcceptedAt, endedAt: d.EndedAt,
		misses: d.Misses, hints: d.Hints, hintSum: d.HintSum,
		elapsed: elapsed, score: score,
		floors: floors, points: d.Points,
		winner: d.Winner, how: d.How,
	}
}

func knownHow(how string) bool {
	switch how {
	case "mate", "time", "resign":
		return true
	default:
		return drawHow(how)
	}
}

func drawHow(how string) bool {
	switch how {
	case "agreed", "stalemate", "material", "repetition", "fifty":
		return true
	default:
		return false
	}
}

// updateStandings adds one game to both players' rows and moves them in the tier's table.
func updateStandings(entry stored) {
	tree, _ := tables.Get(entry.tier).(*avl.Tree)
	if tree == nil {
		tree = avl.NewTree()
		tables.Set(entry.tier, tree)
	}
	for _, seat := range []string{"a", "b"} {
		player := entry.playerA
		if seat == "b" {
			player = entry.playerB
		}
		key := playerKey(entry.tier, player)
		row, ok := players.Get(key).(standing)
		if ok {
			tree.Remove(tableKey(row))
		} else {
			row = standing{player: player}
		}
		switch entry.winner {
		case "":
			row.draws++
		case seat:
			row.wins++
		default:
			row.losses++
		}
		players.Set(key, row)
		tree.Set(tableKey(row), player)
	}
}

func playerKey(tierID string, player address) string { return tierID + "|" + player.String() }

// tableKey orders more points first, then fewer losses, then the address.
func tableKey(row standing) string {
	return fixed(int64(maxPoints-(2*row.wins+row.draws))) + fixed(int64(row.losses)) + row.player.String()
}

func standingJSON(row standing, rank int) string {
	return `{"rank":` + strconv.Itoa(rank) +
		`,"player":"` + row.player.String() +
		`","wins":` + strconv.Itoa(row.wins) +
		`,"draws":` + strconv.Itoa(row.draws) +
		`,"losses":` + strconv.Itoa(row.losses) +
		`,"points":` + strconv.Itoa(2*row.wins+row.draws) + `}`
}

func knownFailure(reason string) bool {
	switch reason {
	case "attempts", "budget", "keys":
		return true
	default:
		return false
	}
}

func won(entry stored) bool {
	return entry.outcome == "finished" || entry.outcome == "banked"
}

func updateBest(id string, entry stored) {
	key := pairMode(entry.playerA, entry.playerB, entry.tier, entry.split)
	previous, _ := bests.Get(key).(string)
	nextKey := scoreKey(id, entry)
	previousKey := ""
	if other, ok := results.Get(previous).(stored); ok {
		previousKey = scoreKey(previous, other)
		if nextKey >= previousKey {
			return
		}
	}
	mode := boardKey(entry.tier, entry.split)
	tree, _ := boards.Get(mode).(*avl.Tree)
	if tree == nil {
		tree = avl.NewTree()
		boards.Set(mode, tree)
	}
	if previousKey != "" {
		tree.Remove(previousKey)
	}
	tree.Set(nextKey, id)
	bests.Set(key, id)
}

func boardSize(tierID string, split bool) int {
	tree, _ := boards.Get(boardKey(tierID, split)).(*avl.Tree)
	if tree == nil {
		return 0
	}
	return tree.Size()
}

func scoreKey(id string, entry stored) string {
	// More floors first, then more points, then fewer score blocks, then the earlier finish.
	return fixed(int64(entry.floors-entry.banked)) + fixed(maxPoints-entry.points) + fixed(entry.score) + fixed(entry.endedAt) + id
}

func fixed(n int64) string {
	text := strconv.FormatInt(n, 10)
	return strings.Repeat("0", 19-len(text)) + text
}

func boardKey(tierID string, split bool) string { return tierID + "|" + jsonBool(split) }

func pairMode(a, b address, tierID string, split bool) string {
	return board.PairKey(a, b) + "|" + boardKey(tierID, split)
}

// resultKey keeps each Lobby's run numbers apart. The fixed-width ID keeps one Lobby's
// runs in order, and a Lobby path never contains a space.
func resultKey(lobby string, runID int64) string {
	return lobby + " " + fixed(runID)
}

func load(lobby string, runID int64) (stored, bool) {
	if runID < 1 || lobby == "" {
		return stored{}, false
	}
	entry, ok := results.Get(resultKey(lobby, runID)).(stored)
	return entry, ok
}

func resultJSON(entry stored) string {
	rank := RankOf(entry.lobby, entry.runID)
	return `{"world":"` + world +
		`","lobby":"` + entry.lobby +
		`","runID":` + strconv.FormatInt(entry.runID, 10) +
		`,"tier":"` + entry.tier +
		`","split":` + jsonBool(entry.split) +
		`,"seats":{"a":"` + entry.playerA.String() + `","b":"` + entry.playerB.String() + `"}` +
		`,"banked":` + strconv.Itoa(entry.banked) +
		`,"reached":` + strconv.Itoa(entry.reached) +
		`,"outcome":"` + entry.outcome +
		`","failed":"` + entry.failed +
		`","acceptedAt":` + strconv.FormatInt(entry.acceptedAt, 10) +
		`,"endedAt":` + strconv.FormatInt(entry.endedAt, 10) +
		`,"elapsed":` + strconv.FormatInt(entry.elapsed, 10) +
		`,"misses":` + strconv.Itoa(entry.misses) +
		`,"hints":` + strconv.Itoa(entry.hints) +
		`,"hintSum":` + strconv.Itoa(entry.hintSum) +
		`,"score":` + strconv.FormatInt(entry.score, 10) +
		`,"floors":` + strconv.Itoa(entry.floors) +
		`,"points":` + strconv.FormatInt(entry.points, 10) +
		`,"winner":"` + entry.winner +
		`","how":"` + entry.how +
		`","ranked":` + jsonBool(rank > 0) +
		`,"rank":` + strconv.Itoa(rank) + `}`
}

func rowJSON(entry stored, rank int) string {
	return `{"rank":` + strconv.Itoa(rank) +
		`,"lobby":"` + entry.lobby +
		`","runID":` + strconv.FormatInt(entry.runID, 10) +
		`,"tier":"` + entry.tier +
		`","seats":{"a":"` + entry.playerA.String() + `","b":"` + entry.playerB.String() + `"}` +
		`,"banked":` + strconv.Itoa(entry.banked) +
		`,"score":` + strconv.FormatInt(entry.score, 10) +
		`,"points":` + strconv.FormatInt(entry.points, 10) +
		`,"elapsed":` + strconv.FormatInt(entry.elapsed, 10) + `}`
}

func requireOperator(cur realm) {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("Connect a wallet and call the record directly.")
	}
	if cur.Previous().Address() != operatorAddr() {
		panic("Only the operator can change the allowlist.")
	}
}

// requireVault returns the Lobby the calling Vault is bound to.
func requireVault(cur realm) string {
	if !cur.IsCurrent() {
		panic("Only an allowed vault can write the record.")
	}
	prev := cur.Previous()
	lobby, ok := vaults.Get(prev.PkgPath()).(string)
	if !prev.IsCode() || prev.IsEphemeral() || !ok {
		panic("Only an allowed vault can write the record.")
	}
	return lobby
}

func operatorAddr() address {
	rest := strings.TrimPrefix(packagePath, "gno.land/r/")
	i := strings.Index(rest, "/")
	if i < 1 {
		panic("The record path is not in a publisher namespace.")
	}
	return address(rest[:i])
}

func validPath(path string) {
	if len(path) < len("gno.land/r/x") || len(path) > 200 || !strings.HasPrefix(path, "gno.land/r/") {
		panic("Use a realm path.")
	}
	for i := 0; i < len(path); i++ {
		c := path[i]
		if c <= ' ' || c == '"' || c == '\\' {
			panic("Use a realm path.")
		}
	}
}

func jsonBool(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

// who is a player as gnoweb shows them: their name from the names realm, or the short address
// while the wallet has none yet.
func who(a address) string { return page.Player(names.NameOf(a), a) }

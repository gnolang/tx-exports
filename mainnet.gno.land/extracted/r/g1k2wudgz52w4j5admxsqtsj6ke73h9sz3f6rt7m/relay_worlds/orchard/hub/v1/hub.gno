// Package hub is a world's Run Hub.
// Progress is the one JSON snapshot. Render is the shared page: a run,
// a solved floor's replay, and the per-tier boards.
// A split floor stays sealed here until its code is solved. An open floor's
// clue is public, which is what GetClue already does.
package hub

import (
	"strconv"
	"strings"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/page/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/progress/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/run/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/tier/v1"
	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/orchard/lobby/v1"
	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/orchard/record/v1"
	floorRoom "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/orchard/hillside/v1" // world:floor
	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/orchard/vault/v1"
	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/names/v1"
)

const (
	world       = "orchard" // world:id
	worldName   = "Orchard" // world:name
	packagePath = "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/orchard/hub/v1"
	lobbyPath   = "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/orchard/lobby/v1"
	vaultPath   = "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/orchard/vault/v1"
	// openOnly is true for a world whose floors hide nothing, so every run is open.
	openOnly = true // world:open
	// versus is true for a world whose seats play each other. Its board is a table of players.
	versus = false // world:versus
)

// Progress is the run page's snapshot. format is the progress library's format.
func Progress(runID int64) string {
	if runID < 1 {
		panic("Run does not exist.")
	}
	playerA, playerB, tierID, split, accepted, ready, exists := lobby.GetRun(runID)
	if !exists {
		panic("Run does not exist.")
	}
	return progress.Encode(shot(runID, playerA, playerB, tierID, split, accepted, ready))
}

// Replay is one floor. The floor room decides what a spectator can read.
func Replay(runID int64, floor int) string {
	return floorRoom.Replay(runID, floor)
}

// Board is one tier's ranked finishes, as a gnoweb section.
func Board(tierID string) string {
	if !tier.Known(tierID) {
		return "Unknown tier.\n"
	}
	return boardSection(tierID)
}

// Render is the shared page. A bare path is the run. "board" and "board/<tier>"
// are the boards. "<run>/floor/<n>" is one floor.
func Render(path string) string {
	if path == "" {
		return homePage()
	}
	if path == "board" {
		return boardPage(tier.Gentle)
	}
	if strings.HasPrefix(path, "board/") {
		tierID := strings.TrimPrefix(path, "board/")
		if !tier.Known(tierID) {
			return page.Trail(worldName+" runs", page.Web(packagePath), "Boards") + "# Boards\n\n" +
				page.Alert(page.Caution, "Unknown tier.", "Pick "+tierLinks()+".")
		}
		return boardPage(tierID)
	}
	id, floor, replay, ok := parsePath(path)
	if !ok {
		return missingRun()
	}
	if _, _, _, _, _, _, exists := lobby.GetRun(id); !exists {
		return missingRun()
	}
	if replay {
		return floorPage(id, floor)
	}
	return runPage(id)
}

func homePage() string {
	return "# " + worldName + " runs\n\n" +
		"Every " + worldName + " run can be followed here by anyone: who is playing, where the run is, and what each floor held once it was solved. " +
		"Add a colon and a run's number to this page's address to open it, such as " + page.Link(":1", page.At(packagePath, "1")) + ".\n\n" +
		page.Buttons(
			page.Button(page.Web(lobbyPath), "Start or find a run", ""),
			page.Button(page.At(packagePath, "board"), "Boards", "outline"),
		) +
		"## Boards\n\n" + tierLinks() + "\n"
}

func tierLinks() string {
	var links []string
	for _, id := range []string{tier.Gentle, tier.Standard, tier.Hard} {
		links = append(links, page.Link(page.Tier(id), page.At(packagePath, "board/"+id)))
	}
	return strings.Join(links, " · ")
}

func boardPage(tierID string) string {
	out := page.Trail(worldName+" runs", page.Web(packagePath), "Boards") + "# " + worldName + " boards\n\n"
	var tabs []string
	for _, id := range []string{tier.Gentle, tier.Standard, tier.Hard} {
		variant := "outline"
		if id == tierID {
			variant = ""
		}
		tabs = append(tabs, page.Button(page.At(packagePath, "board/"+id), page.Tier(id), variant))
	}
	return out + page.Buttons(tabs...) + boardSection(tierID)
}

func missingRun() string {
	return page.Trail(worldName+" runs", page.Web(packagePath), "Not found") + "# Run not found\n\n" +
		page.Alert(page.Caution, "Run does not exist.", "Check the number, or find the latest runs in the "+page.Link("Lobby", page.Web(lobbyPath))+".")
}

func shot(runID int64, playerA, playerB address, tierID string, split, accepted, ready bool) progress.Snapshot {
	reason, endFloor, ended := floorRoom.Ended(runID)
	kept, sealed := floorRoom.Kept(runID)
	n := floorRoom.Floors(tierID)
	floors := make([]progress.Floor, n)
	if ready {
		for i := 1; i <= n; i++ {
			missCode, missSequence, hintCode, hintSequence, codeAt, sequenceAt, revealed, detail := floorRoom.View(runID, i)
			floors[i-1] = progress.Floor{
				MissCode: missCode, MissSequence: missSequence,
				HintCode: hintCode, HintSequence: hintSequence,
				CodeHeight: codeAt, SequenceHeight: sequenceAt, Key: revealed, Detail: detail,
			}
		}
	}
	stage, floor := place(runID, accepted, ready, ended, endFloor, sealed, kept, n)
	banked := 0
	if sealed {
		banked = kept
	} else if vault.HasWon(runID) {
		banked = n
	}
	bankSeat, bankAt := "", 0
	if accepted && !ended && !sealed {
		bankSeat, bankAt = proposal(runID, playerA, playerB)
	}
	keys := lobby.Keys(runID)
	hint, left, unlimited := tries(tierID, stage, floor, ended, floors)
	return progress.Snapshot{
		World: world, RunID: runID, Tier: tierID, Split: split,
		Stage: stage, Floor: floor, InviteDismissed: !accepted && lobby.InviteDismissed(runID),
		SeatA: playerA.String(), SeatB: playerB.String(),
		TriesLeft: left, TriesUnlimited: unlimited, HintLevel: hint,
		BudgetStart: budgetStart(runID, accepted, floor, floors),
		BudgetLen:   floorRoom.Budget(tierID),
		BankSeat:    bankSeat, BankAt: bankAt, Banked: banked,
		Failed: reasonIf(ended, reason), Rank: record.RankOf(lobbyPath, runID),
		PubA: jsonField(keys, "pubA"), PubB: jsonField(keys, "pubB"), Anchor: jsonField(keys, "anchor"),
		Guests: "[]", Floors: floors,
	}
}

func place(runID int64, accepted, ready, ended bool, endFloor int, sealed bool, kept int, floors int) (string, int) {
	if !accepted {
		return progress.StageInvitation, 0
	}
	if ended {
		return progress.StageEnded, endFloor
	}
	if vault.HasWon(runID) {
		return progress.StageComplete, keptOr(sealed, kept, floors)
	}
	if sealed {
		return progress.StageFinale, kept
	}
	if !ready {
		return progress.StageInvitation, 0
	}
	floor, room := floorRoom.Stage(runID)
	switch room {
	case "sequence":
		return progress.StageSequence, floor
	case "finale":
		return progress.StageFinale, floor
	case "orchard":
		return progress.StageOrchard, floor
	case "duel":
		return progress.StageDuel, floor
	default:
		return progress.StageCode, floor
	}
}

func keptOr(sealed bool, kept, floors int) int {
	if sealed {
		return kept
	}
	return floors
}

func tries(tierID, stage string, floor int, ended bool, floors []progress.Floor) (hint, left int, unlimited bool) {
	limit := tier.Attempts(tierID)
	if stage == progress.StageCode || stage == progress.StageSequence {
		item := floors[floor-1]
		used := item.MissCode
		hint = item.HintCode
		if stage == progress.StageSequence {
			used = item.MissSequence
			hint = item.HintSequence
		}
		if limit == 0 {
			return hint, 0, true
		}
		left = limit - used
		if left < 0 {
			left = 0
		}
		return hint, left, false
	}
	if limit == 0 {
		return 0, 0, true
	}
	if ended {
		return 0, 0, false
	}
	return 0, limit, false
}

func budgetStart(runID int64, accepted bool, floor int, floors []progress.Floor) int64 {
	if !accepted {
		return 0
	}
	_, at, ok := lobby.Heights(runID)
	if !ok {
		return 0
	}
	if floor > 1 && floor-1 <= len(floors) && floors[floor-2].SequenceHeight != 0 {
		return floors[floor-2].SequenceHeight
	}
	return at
}

func proposal(runID int64, playerA, playerB address) (string, int) {
	raw := vault.BankOf(runID)
	if raw == "" {
		return "", 0
	}
	by := jsonField(raw, "by")
	floors, _ := strconv.Atoi(jsonField(raw, "floors"))
	if by == playerA.String() {
		return run.SeatA, floors
	}
	if by == playerB.String() {
		return run.SeatB, floors
	}
	return "", floors
}

func reasonIf(ended bool, reason string) string {
	if !ended {
		return ""
	}
	return reason
}

func runPage(id int64) string {
	playerA, playerB, tierID, split, accepted, ready, _ := lobby.GetRun(id)
	key := strconv.FormatInt(id, 10)
	out := page.Trail(worldName+" runs", page.Web(packagePath), "Run "+key) + "# " + worldName + " run " + key + "\n\n"
	out += stateAlert(id, key, playerA, accepted, ready)
	facts := []string{"Player A", who(playerA), "Player B", who(playerB), "Tier", page.Tier(tierID)}
	if !openOnly {
		facts = append(facts, "Clue", page.Tier(splitLine(split)))
	}
	if _, at, ok := lobby.Heights(id); ok && at > 0 {
		facts = append(facts, "Accepted", page.Block(at))
	}
	if budget := floorRoom.Budget(tierID); budget > 0 {
		noun := "per floor"
		if floorRoom.Floors(tierID) == 1 {
			noun = "for the run"
		}
		facts = append(facts, "Budget", page.Count(budget, "block")+" "+noun)
	}
	out += page.Facts(facts...)
	if ready {
		n := floorRoom.Floors(tierID)
		if n == 1 {
			out += floorRoom.Scene(id, 1)
		} else {
			out += "## Floors\n\n" + floorTable(id, n)
		}
	}
	return out + "\n" + page.Buttons(
		page.Button(page.At(lobbyPath, key), "Invitation", "outline"),
		page.Button(page.At(vaultPath, key), "Vault", "outline"),
		page.Button(page.At(recordPath(), key), "Record", "outline"),
	)
}

// stateAlert says where the run is and offers the next step.
func stateAlert(id int64, key string, playerA address, accepted, ready bool) string {
	openVault := page.Button(page.Help(vaultPath, "OpenVault", "runID", key), "Open the vault", "")
	if !accepted {
		open, _, withdrawn := lobby.OpenSeat(id)
		if withdrawn {
			return page.Alert(page.Caution, "Invitation withdrawn", "Player A withdrew this run before anyone joined.")
		}
		if lobby.InviteDismissed(id) {
			return page.Alert(page.Caution, "Invitation dismissed", "Player B dismissed this invitation.")
		}
		if open {
			return page.Alert(page.Warning, "Seat B is open", "The first wallet other than Player A's to take seat B plays this run.\n\n"+
				page.Button(page.At(lobbyPath, key), "See the open seat", ""))
		}
		return page.Alert(page.Warning, "Awaiting acceptance", "Player B must accept the invitation from their own wallet.\n\n"+
			page.Button(page.At(lobbyPath, key), "See the invitation", ""))
	}
	if !ready {
		return page.Alert(page.Note, "Not ready", "This run is not ready.")
	}
	if reason, floor, yes := floorRoom.Ended(id); yes {
		body := page.Failure(reason)
		if !record.IsMember(lobbyPath, id, playerA) {
			body += " Either player can open the vault to write it to the record.\n\n" + openVault
		}
		title := "This run has ended"
		if floorRoom.Floors(tierOf(id)) > 1 {
			title += " on floor " + strconv.Itoa(floor)
		}
		return page.Alert(page.Caution, title, body)
	}
	if vault.HasWon(id) {
		body := "The result is in the record."
		if rank := record.RankOf(lobbyPath, id); rank > 0 {
			body = "Ranked #" + strconv.Itoa(rank) + " on its board."
		}
		if versus {
			winner, how := floorRoom.Winner(id)
			body = page.Verdict(winner, how) + " " + body
		}
		return page.Alert(page.Success, "Vault open", body+" Guest rooms for this world are listed in the directory.\n\n"+
			page.Button(page.At(recordPath(), key), "See the result", ""))
	}
	if kept, yes := floorRoom.Kept(id); yes {
		return page.Alert(page.Success, "Banked "+page.Count(kept, "floor"), "Either player can open the vault to write the result.\n\n"+openVault)
	}
	_, room := floorRoom.Stage(id)
	if room == "finale" && versus {
		winner, how := floorRoom.Winner(id)
		return page.Alert(page.Success, "The game is over.", page.Verdict(winner, how)+" Either player can open the vault to record it.\n\n"+openVault)
	}
	if room == "finale" {
		return page.Alert(page.Success, "Ready to open", "The run is over. Either player can open the vault to write the result.\n\n"+openVault)
	}
	body := floorRoom.RoomLine(id)
	if raw := vault.BankOf(id); raw != "" {
		body += "A bank is proposed. The other player can confirm it at the vault.\n\n" +
			page.Button(page.At(vaultPath, key), "See the proposal", "outline") + "\n"
	} else if _, yes := floorRoom.BankOpen(id); yes {
		body += "Between floors, either player can propose to bank the floors cleared so far.\n\n" +
			page.Button(page.At(vaultPath, key), "Bank the floors cleared so far", "outline") + "\n"
	}
	return page.Alert(page.Info, "In play", body)
}

func tierOf(id int64) string {
	_, _, tierID, _, _, _, _ := lobby.GetRun(id)
	return tierID
}

func floorTable(id int64, n int) string {
	var rows [][]string
	for floor := 1; floor <= n; floor++ {
		missCode, missSequence, hintCode, hintSequence, codeAt, sequenceAt, _, _ := floorRoom.View(id, floor)
		f := strconv.Itoa(floor)
		rows = append(rows, []string{
			"**" + page.Link(f, page.At(packagePath, strconv.FormatInt(id, 10)+"/floor/"+f)) + "**",
			solvedAt(codeAt), solvedAt(sequenceAt),
			strconv.Itoa(missCode + missSequence), strconv.Itoa(hintCode + hintSequence),
		})
	}
	return page.Table([]string{"Floor", "Code", "Switches", "Misses", "Hints"}, rows)
}

func solvedAt(height int64) string {
	if height == 0 {
		return "—"
	}
	return "Solved, " + page.Block(height)
}

func floorPage(id int64, floor int) string {
	_, _, tierID, _, _, _, _ := lobby.GetRun(id)
	key := strconv.FormatInt(id, 10)
	n := floorRoom.Floors(tierID)
	out := page.Trail(worldName+" runs", page.Web(packagePath), "Run "+key, page.At(packagePath, key), "Floor "+strconv.Itoa(floor)) +
		"# " + worldName + " run " + key + " · floor " + strconv.Itoa(floor) + "\n\n"
	if floor < 1 || floor > n {
		return out + page.Alert(page.Caution, "That floor is outside this tier.", "This run has "+page.Count(n, "floor")+".")
	}
	var nav []string
	if floor > 1 {
		nav = append(nav, page.Button(page.At(packagePath, key+"/floor/"+strconv.Itoa(floor-1)), "Floor "+strconv.Itoa(floor-1), "outline"))
	}
	nav = append(nav, page.Button(page.At(packagePath, key), "The run", "outline"))
	if floor < n {
		nav = append(nav, page.Button(page.At(packagePath, key+"/floor/"+strconv.Itoa(floor+1)), "Floor "+strconv.Itoa(floor+1), "outline"))
	}
	return out + floorRoom.Scene(id, floor) + "\n" + page.Buttons(nav...)
}

func boardSection(tierID string) string {
	if versus {
		return standingsSection(tierID)
	}
	if openOnly {
		return boardMode(tierID, false)
	}
	return boardMode(tierID, true) + boardMode(tierID, false)
}

// standingsSection is a versus world's table of players for one tier.
func standingsSection(tierID string) string {
	out := "## " + tierTitle(tierID) + "\n\n"
	rows := objects(record.Standings(tierID, 0, 50))
	if len(rows) == 0 {
		return out + "No games yet.\n\n"
	}
	var cells [][]string
	for _, row := range rows {
		cells = append(cells, []string{jsonField(row, "rank"), who(address(jsonField(row, "player"))),
			jsonField(row, "wins"), jsonField(row, "draws"), jsonField(row, "losses"), "**" + jsonField(row, "points") + "**"})
	}
	return out + "A win is 2 points and a draw is 1.\n\n" + page.Table([]string{"#", "Player", "Won", "Drawn", "Lost", "Points"}, cells)
}

func boardMode(tierID string, split bool) string {
	out := "## " + tierTitle(tierID)
	if !openOnly {
		out += " · " + splitLine(split)
	}
	out += "\n\n"
	rows := objects(record.LeaderboardMode(tierID, split, 0, 50))
	if len(rows) == 0 {
		return out + "No finishes yet.\n\n"
	}
	head := []string{"#", "Run", "Players", "Floors", "Blocks"}
	if openOnly {
		head = []string{"#", "Run", "Players", "Points", "Blocks"}
	}
	var cells [][]string
	for _, row := range rows {
		run := "Run " + jsonField(row, "runID")
		if jsonField(row, "lobby") == lobbyPath {
			run = page.Link(run, page.At(packagePath, jsonField(row, "runID")))
		} else {
			run += " (earlier Lobby)"
		}
		score := jsonField(row, "banked")
		if openOnly {
			score = jsonField(row, "points")
		}
		cells = append(cells, []string{jsonField(row, "rank"), run,
			who(address(jsonField(row, "a"))) + " & " + who(address(jsonField(row, "b"))),
			"**" + score + "**", jsonField(row, "score")})
	}
	return out + page.Table(head, cells)
}

func recordPath() string {
	return strings.TrimSuffix(lobbyPath, "lobby/v1") + "record/v1"
}

func splitLine(split bool) string {
	if split {
		return "split"
	}
	return "open"
}

func tierTitle(id string) string {
	switch id {
	case tier.Gentle:
		return "Gentle"
	case tier.Standard:
		return "Standard"
	case tier.Hard:
		return "Hard"
	default:
		return id
	}
}

func parsePath(path string) (id int64, floor int, replay, ok bool) {
	idPart := path
	floorPart := ""
	if i := strings.Index(path, "/floor/"); i >= 0 {
		idPart = path[:i]
		floorPart = path[i+len("/floor/"):]
		replay = true
		if floorPart == "" || strings.Contains(floorPart, "/") {
			return 0, 0, true, false
		}
	} else if strings.Contains(path, "/") {
		return 0, 0, false, false
	}
	n, err := strconv.ParseInt(idPart, 10, 64)
	if err != nil || n < 1 || strconv.FormatInt(n, 10) != idPart {
		return 0, 0, replay, false
	}
	if !replay {
		return n, 0, false, true
	}
	f, err := strconv.Atoi(floorPart)
	if err != nil || f < 0 || strconv.Itoa(f) != floorPart {
		return 0, 0, true, false
	}
	return n, f, true, true
}

func objects(raw string) []string {
	if len(raw) < 2 || raw[0] != '[' || raw[len(raw)-1] != ']' {
		return nil
	}
	body := raw[1 : len(raw)-1]
	var out []string
	depth := 0
	start := 0
	for i := 0; i < len(body); i++ {
		switch body[i] {
		case '{':
			if depth == 0 {
				start = i
			}
			depth++
		case '}':
			depth--
			if depth == 0 {
				out = append(out, body[start:i+1])
			}
		}
	}
	return out
}

func jsonField(body, name string) string {
	key := `"` + name + `":`
	i := strings.Index(body, key)
	if i < 0 {
		return ""
	}
	rest := body[i+len(key):]
	if len(rest) == 0 {
		return ""
	}
	if rest[0] == '"' {
		rest = rest[1:]
		j := strings.IndexByte(rest, '"')
		if j < 0 {
			return ""
		}
		return rest[:j]
	}
	j := 0
	for j < len(rest) && rest[j] != ',' && rest[j] != '}' {
		j++
	}
	return rest[:j]
}

// who is a player as gnoweb shows them: their name from the names realm, or the short address
// while the wallet has none yet.
func who(a address) string { return page.Player(names.NameOf(a), a) }

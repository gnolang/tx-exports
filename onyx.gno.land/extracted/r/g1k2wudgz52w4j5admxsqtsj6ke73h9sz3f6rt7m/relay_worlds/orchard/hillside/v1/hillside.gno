// Package hillside is Orchard's one floor room. A run is one hillside of eight seasons.
// Each season both players plant one tree from their own pouch, and the season's
// weather then strikes. Nothing is hidden: the hillside, both pouches and the whole
// almanac are public, so every run is open. The final harvest is the run's points.
package hillside

import (
	"strconv"
	"strings"

	chainpkg "chain"
	"chain/runtime"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/orchard/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/page/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/puzzle/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/run/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/tier/v1"
	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/orchard/lobby/v1"
)

const (
	// Salt is mixed into every hillside seed of this world.
	Salt        = "orchard-v1" // world:salt
	worldName   = "Orchard"    // world:name
	packagePath = "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/orchard/hillside/v1"
)

// plot is one run's garden. The hillside itself is drawn again from the seed on
// every call: it costs little, and nothing about it changes during a run.
type plot struct {
	planted  []int
	dried    []bool
	frostbit []bool
	handA    []int
	handB    []int
	drawn    int // packets taken from the bag, the two opening hands included
	turn     int // plantings so far
	reports  []string
	harvest  int64 // the block of the last planting, 0 until then
}

type ending struct {
	reason string
	floor  int
}

var (
	plots   avl.Tree
	endings avl.Tree
)

// Plant puts the packet at index packet of the planting seat's pouch on mound.
// outcome is "planted", "harvested" after the sixteenth planting, or "ended" when the budget has passed.
// gain is the harvest the planting added before the season's weather.
// weather is the season's report when this planting ended a season.
func Plant(cur realm, runID int64, packet, mound int) (outcome string, gain int, weather, reason string) {
	defer func() {
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "Plant", "outcome", outcome, "reason", reason)
	}()
	caller := requireUser(cur, "Connect a wallet and call the hillside directly.")
	playerA, playerB, tierID, _ := readyRun(runID)
	if _, yes := ended(runID); yes {
		panic("This run has ended.")
	}
	seat, ok := run.SeatOf(playerA, playerB, caller)
	if !ok {
		panic("Only a member of this run can plant.")
	}
	h := hillsideOf(runID, tierID)
	p := loadPlot(runID, h)
	if p.turn >= orchard.Plantings {
		panic("The harvest is in.")
	}
	if want := orchard.SeatFor(p.turn); seat != want {
		panic(turnRefusal(want))
	}
	if tripBudget(runID, tierID) {
		return "ended", 0, "", "This run has ended."
	}
	hand := p.handA
	if seat == run.SeatB {
		hand = p.handB
	}
	if packet < 0 || packet >= len(hand) {
		panic("Choose a seed packet from your pouch.")
	}
	if mound < 0 || mound >= len(h.Slots) {
		panic("There is no such mound.")
	}
	if p.planted[mound] != orchard.Empty {
		panic("That mound is already planted.")
	}
	g := gardenOf(p)
	before := orchard.Total(h, g)
	g.Planted[mound] = hand[packet]
	gain = orchard.Total(h, g) - before
	hand = append(append([]int{}, hand[:packet]...), hand[packet+1:]...)
	if p.drawn < len(h.Deck) {
		hand = append(hand, h.Deck[p.drawn])
		p.drawn++
	}
	if seat == run.SeatA {
		p.handA = hand
	} else {
		p.handB = hand
	}
	p.turn++
	if p.turn%2 == 0 {
		weather = orchard.Strike(h, &g, p.turn/2)
		p.reports = append(append([]string{}, p.reports...), weather)
	}
	p.planted, p.dried, p.frostbit = g.Planted, g.Dried, g.Frostbit
	outcome = "planted"
	if p.turn == orchard.Plantings {
		p.harvest = runtime.ChainHeight()
		outcome = "harvested"
	}
	savePlot(runID, p)
	return outcome, gain, weather, ""
}

// Settle records a passed budget. Orchard runs are open, so they never end for lost keys.
func Settle(cur realm, runID int64, reason string) {
	requireUser(cur, "Connect a wallet and call the hillside directly.")
	_, _, tierID, _ := readyRun(runID)
	if _, yes := ended(runID); yes {
		return
	}
	if _, room := Stage(runID); room == "finale" {
		panic("This run has not ended.")
	}
	if tripBudget(runID, tierID) {
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "Settle", "outcome", "ended", "reason", "The block budget has passed.")
		return
	}
	if reason == "keys" {
		panic("Only split runs can end for lost keys.")
	}
	if reason != "" {
		panic("Name why the run failed.")
	}
	panic("This run has not ended.")
}

// Hillside is the whole run for the player app: the ground, the garden, both pouches,
// the almanac, and what each season's weather did.
func Hillside(runID int64) string {
	_, _, tierID, _ := readyRun(runID)
	h := hillsideOf(runID, tierID)
	p := loadPlot(runID, h)
	g := gardenOf(p)
	grown := orchard.Grown(h, g)
	var b strings.Builder
	b.WriteString(`{"cols":` + strconv.Itoa(h.Cols) + `,"rows":` + strconv.Itoa(h.Rows))
	b.WriteString(`,"turn":` + strconv.Itoa(p.turn) + `,"season":` + strconv.Itoa(season(p.turn)))
	seat := ""
	if p.turn < orchard.Plantings {
		seat = orchard.SeatFor(p.turn)
	}
	b.WriteString(`,"seat":"` + seat + `","stream":` + ints(h.Stream) + `,"mounds":[`)
	for i, s := range h.Slots {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"slot":` + strconv.Itoa(s) + `,"nudge":` + strconv.Itoa(h.Nudge[i]) +
			`,"wet":` + flag(h.Wet[i]) + `,"dried":` + flag(g.Dried[i]) + `,"frostbit":` + flag(g.Frostbit[i]) +
			`,"tree":"` + orchard.TreeName(g.Planted[i]) + `","grown":` + strconv.Itoa(max0(grown[i])) + `,"paths":` + ints(h.Adj[i]) + `}`)
	}
	b.WriteString(`],"hands":{"a":` + names(p.handA) + `,"b":` + names(p.handB) + `}`)
	b.WriteString(`,"bag":` + strconv.Itoa(len(h.Deck)-p.drawn) + `,"almanac":[`)
	for i, w := range h.Weather {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"weather":"` + orchard.WeatherName(w.Kind) + `","place":"` + w.Place + `","hits":` + ints(w.Hits) + `}`)
	}
	b.WriteString(`],"reports":[`)
	for i, r := range p.reports {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`"` + r + `"`)
	}
	b.WriteString(`],"harvest":` + strconv.Itoa(orchard.Total(h, g)) + `,"harvestedAt":` + strconv.FormatInt(p.harvest, 10) + `}`)
	return b.String()
}

// View is the floor contract's shared record. Orchard has no misses and no hints,
// and its detail is the whole hillside.
func View(runID int64, floor int) (missA, missB, hintA, hintB int, atA, atB int64, key, detail string) {
	_, _, tierID, _ := readyRun(runID)
	inFloor(floor)
	p := loadPlot(runID, hillsideOf(runID, tierID))
	return 0, 0, 0, 0, p.harvest, p.harvest, "", Hillside(runID)
}

// Tally is the floor's misses and hints. An orchard has neither.
func Tally(runID int64, floor int) (missA, missB, hintA, hintB int) {
	inFloor(floor)
	return 0, 0, 0, 0
}

// FloorDetail is the hillside read, as the floor contract names it.
func FloorDetail(runID int64, floor int) string {
	inFloor(floor)
	return Hillside(runID)
}

// Replay is the hub's sentence for the hillside so far.
func Replay(runID int64, floor int) string {
	_, _, tierID, _, _, ready, exists := lobby.GetRun(runID)
	if !exists {
		return "Run does not exist.\n"
	}
	if floor != 1 {
		return "That floor is outside this tier.\n"
	}
	if !ready {
		return "This run is not ready.\n"
	}
	h := hillsideOf(runID, tierID)
	p := loadPlot(runID, h)
	text := "Season " + strconv.Itoa(season(p.turn)) + " of " + strconv.Itoa(orchard.Seasons) +
		" · " + strconv.Itoa(p.turn) + " trees planted · harvest " + strconv.Itoa(orchard.Total(h, gardenOf(p))) + "\n"
	for i, r := range p.reports {
		text += "\nSeason " + strconv.Itoa(i+1) + ": " + r + "\n"
	}
	return text
}

// RoomLine is the hub's sentence for the open hillside, with a button to it.
func RoomLine(runID int64) string {
	_, room := Stage(runID)
	if room != "orchard" {
		return ""
	}
	_, _, tierID, _ := readyRun(runID)
	p := loadPlot(runID, hillsideOf(runID, tierID))
	return "**Season " + strconv.Itoa(season(p.turn)) + " of " + strconv.Itoa(orchard.Seasons) + ".** " + seatName(orchard.SeatFor(p.turn)) + " plants.\n\n" +
		page.Buttons(page.Button(page.At(packagePath, strconv.FormatInt(runID, 10)), "Open the hillside", ""))
}

// Scene is the hillside for a gnoweb page: the map, both pouches and the almanac.
func Scene(runID int64, floor int) string {
	_, _, tierID, _, _, ready, exists := lobby.GetRun(runID)
	if !exists {
		return "Run does not exist.\n"
	}
	if floor != 1 {
		return "That floor is outside this tier.\n"
	}
	if !ready {
		return "This run has not started.\n"
	}
	h := hillsideOf(runID, tierID)
	p := loadPlot(runID, h)
	g := gardenOf(p)
	grown := orchard.Grown(h, g)
	out := "**Season " + strconv.Itoa(season(p.turn)) + " of " + strconv.Itoa(orchard.Seasons) + "** · " +
		page.Count(p.turn, "tree") + " planted · harvest **" + strconv.Itoa(orchard.Total(h, g)) + "**\n\n"
	out += "### The hillside\n\n"
	cells := make([]string, h.Cols*h.Rows)
	for i, slot := range h.Slots {
		cell := "`" + strconv.Itoa(i) + "` "
		if kind := g.Planted[i]; kind == orchard.Empty {
			cell += "·"
		} else {
			cell += treeMark(kind) + " " + strconv.Itoa(max0(grown[i]))
		}
		if orchard.ByStream(h, g, i) {
			cell += " 💧"
		}
		if g.Frostbit[i] {
			cell += " ❄"
		}
		cells[slot] = cell
	}
	head := make([]string, h.Cols)
	for c := range head {
		head[c] = string(rune('a' + c))
	}
	var rows [][]string
	for r := 0; r < h.Rows; r++ {
		rows = append(rows, cells[r*h.Cols:(r+1)*h.Cols])
	}
	out += page.Table(head, rows) +
		"Each mound shows its number, its tree and what that tree grows now. 🍎 apple · 🍒 cherry · 🌲 pine · 🐝 hive · 💧 by the stream · ❄ frost-bitten.\n\n"
	out += "### Pouches\n\n"
	var pouch [][]string
	for i := 0; i < orchard.Hand; i++ {
		pouch = append(pouch, []string{"`" + strconv.Itoa(i) + "`", packetName(p.handA, i), packetName(p.handB, i)})
	}
	out += page.Table([]string{"Packet", "Player A", "Player B"}, pouch) +
		strconv.Itoa(len(h.Deck)-p.drawn) + " packets are left in the bag.\n\n"
	out += "### Almanac\n\n"
	var almanac [][]string
	for i, w := range h.Weather {
		report := "—"
		if i < len(p.reports) {
			report = page.Text(p.reports[i])
		}
		almanac = append(almanac, []string{strconv.Itoa(i + 1), orchard.WeatherName(w.Kind), placeOr(w.Place), report})
	}
	return out + page.Table([]string{"Season", "Weather", "Where", "What happened"}, almanac)
}

func placeOr(place string) string {
	if place == "" {
		return "—"
	}
	return page.Text(place)
}

func treeMark(kind int) string {
	switch kind {
	case orchard.Apple:
		return "🍎"
	case orchard.Cherry:
		return "🍒"
	case orchard.Pine:
		return "🌲"
	case orchard.Hive:
		return "🐝"
	default:
		return ""
	}
}

func packetName(hand []int, i int) string {
	if i >= len(hand) {
		return "—"
	}
	return treeMark(hand[i]) + " " + orchard.TreeName(hand[i])
}

func seatName(seat string) string {
	if seat == run.SeatB {
		return "Player B"
	}
	return "Player A"
}

// Stage reports the open room: orchard while trees are still to plant, then finale, or ended.
func Stage(runID int64) (floor int, room string) {
	_, _, tierID, _ := readyRun(runID)
	if _, yes := ended(runID); yes {
		return 1, "ended"
	}
	if loadPlot(runID, hillsideOf(runID, tierID)).turn >= orchard.Plantings {
		return 1, "finale"
	}
	return 1, "orchard"
}

// Ended reports a failure.
func Ended(runID int64) (reason string, floor int, yes bool) {
	if _, _, _, _, _, _, exists := lobby.GetRun(runID); !exists {
		panic("Run does not exist.")
	}
	end, yes := ended(runID)
	return end.reason, end.floor, yes
}

// Cleared is 1 once the sixteenth tree is planted.
func Cleared(runID int64) int {
	if _, room := Stage(runID); room == "finale" {
		return 1
	}
	return 0
}

// Seal refuses: a hillside is one floor, harvested whole, so there is nothing to bank.
func Seal(cur realm, runID int64, floors int) {
	requireDoor(cur)
	panic("An orchard is harvested whole. There is nothing to bank.")
}

// Kept is never set. A hillside cannot be banked.
func Kept(runID int64) (floors int, yes bool) { return 0, false }

// RefuseKept has nothing to refuse. A hillside cannot be banked.
func RefuseKept(runID int64) {}

// Untouched reports a hillside nobody has planted yet.
func Untouched(runID int64, floor int) bool {
	_, _, tierID, _ := readyRun(runID)
	inFloor(floor)
	return loadPlot(runID, hillsideOf(runID, tierID)).turn == 0
}

// BankOpen is never true. There is no second floor to stop before.
func BankOpen(runID int64) (cleared int, yes bool) { return 0, false }

// BudgetExpired reports the same deadline Plant and Settle use.
func BudgetExpired(runID int64, floor int) bool {
	_, _, tierID, _ := readyRun(runID)
	inFloor(floor)
	return budgetExpired(runID, tierID)
}

// SettleBankDeadline is never true, because there is no bank to settle.
func SettleBankDeadline(cur realm, runID int64) bool {
	requireDoor(cur)
	return false
}

// Points is the harvest. The door sends it to the record, which ranks by it.
func Points(runID int64) int64 {
	_, _, tierID, _ := readyRun(runID)
	h := hillsideOf(runID, tierID)
	return int64(orchard.Total(h, gardenOf(loadPlot(runID, h))))
}

// Winner is always empty. Orchard's two players share one hillside.
func Winner(runID int64) (winner, how string) { return "", "" }

// Floors is 1 in every tier. A run is one hillside.
func Floors(tierID string) int { return 1 }

// Budget is the hillside's block budget. Zero is no limit.
func Budget(tierID string) int { return orchard.Budget(tierID) }

// PuzzleVersion is the hillside generator fingerprint.
func PuzzleVersion() string { return orchard.Version() }

// Tiers is this kind's difficulty table.
func Tiers() string { return orchard.Tiers() }

// Render explains the game, or shows one run's hillside when path is its number.
func Render(path string) string {
	prefix := strings.TrimSuffix(packagePath, "hillside/v1")
	hub := prefix + "hub/v1"
	if path == "" {
		return rulesPage(prefix)
	}
	id, err := strconv.ParseInt(path, 10, 64)
	if err != nil || id < 1 || strconv.FormatInt(id, 10) != path {
		return missingRun(prefix)
	}
	_, _, tierID, _, _, ready, exists := lobby.GetRun(id)
	if !exists {
		return missingRun(prefix)
	}
	out := page.Trail(worldName+" runs", page.Web(hub), "Run "+path, page.At(hub, path), "Hillside") +
		"# " + worldName + " · run " + path + "\n\n"
	if !ready {
		return out + page.Alert(page.Note, "Not started", "This run has not started. "+page.Link("See the invitation", page.At(prefix+"lobby/v1", path))+".")
	}
	vault := page.Button(page.At(prefix+"vault/v1", path), "Go to the vault", "")
	_, room := Stage(id)
	switch room {
	case "ended":
		out += page.Alert(page.Caution, "This run has ended", page.Failure("budget")+" The vault writes it to the record.\n\n"+vault)
	case "finale":
		out += page.Alert(page.Success, "The harvest is in", "Either player opens the vault to write the harvest to the record.\n\n"+vault)
	default:
		p := loadPlot(id, hillsideOf(id, tierID))
		body := "Only that player's wallet can plant. Pick a packet from the pouch by its number and an empty mound by its number."
		if budget := orchard.Budget(tierID); budget > 0 {
			if _, at, ok := lobby.Heights(id); ok {
				body += " The hillside's budget ends at " + page.Block(at+int64(budget)) + "."
			}
		}
		buttons := []string{page.Button(page.Help(packagePath, "Plant", "runID", path), "Plant", "")}
		if budgetExpired(id, tierID) {
			buttons = append(buttons, page.Button(page.Help(packagePath, "Settle", "runID", path, "reason", ""), "Record the passed budget", "caution"))
		}
		out += page.Alert(page.Info, "Season "+strconv.Itoa(season(p.turn))+": "+seatName(orchard.SeatFor(p.turn))+" plants", body+"\n\n"+page.Buttons(buttons...))
	}
	return out + Scene(id, 1)
}

func rulesPage(prefix string) string {
	out := "# " + worldName + "\n\n" +
		"Two players share one hillside of mounds for eight seasons. Each season both plant one tree from their own pouch of three packets, " +
		"then the season's weather strikes. Everything is in the open: the hillside, both pouches and the whole almanac. " +
		"The final harvest is the run's score.\n\n" +
		"## Trees\n\n" +
		"- 🍎 **Apple** grows 3 beside the stream and 1 elsewhere.\n" +
		"- 🍒 **Cherry** grows 1 for each planted neighbour.\n" +
		"- 🌲 **Pine** grows 4 with no planted neighbour, otherwise 1. It shelters the cherries next to it from frost.\n" +
		"- 🐝 **Hive** grows nothing, but apples and cherries next to it grow double.\n\n" +
		"## Weather\n\n" +
		"- **Frost** halves every cherry in its zone for good, unless a pine stands next to it.\n" +
		"- **Flood** washes away every hive by running water in its zone. The mound is free again.\n" +
		"- **Drought** dries its stretch of the stream for good.\n\n" +
		"## Tiers\n\n"
	var rows [][]string
	for _, id := range []string{tier.Gentle, tier.Standard, tier.Hard} {
		budget := "no limit"
		if n := orchard.Budget(id); n > 0 {
			budget = page.Count(n, "block")
		}
		rows = append(rows, []string{"**" + page.Tier(id) + "**", budget})
	}
	out += page.Table([]string{"Tier", "Budget for the hillside"}, rows) +
		"Harder tiers bring more frost, floods and droughts.\n\n"
	return out + "Open a run's hillside by adding a colon and its number to this page's address, or " +
		page.Link("follow a run", page.Web(prefix+"hub/v1")) + ".\n\n" +
		page.Buttons(page.Button(page.Web(prefix+"lobby/v1"), "Start in the Lobby", ""))
}

func missingRun(prefix string) string {
	return "# Run not found\n\n" + page.Alert(page.Caution, "Run does not exist.", "Use a run number from the "+page.Link("Lobby", page.Web(prefix+"lobby/v1"))+".")
}

func hillsideOf(runID int64, tierID string) orchard.Hillside {
	return orchard.Generate(puzzle.Seed([]byte(Salt), runID, 1), tierID)
}

func loadPlot(runID int64, h orchard.Hillside) plot {
	if p, ok := plots.Get(strconv.FormatInt(runID, 10)).(plot); ok {
		return p
	}
	n := len(h.Slots)
	return plot{
		planted: make([]int, n), dried: make([]bool, n), frostbit: make([]bool, n),
		handA: []int{h.Deck[0], h.Deck[2], h.Deck[4]},
		handB: []int{h.Deck[1], h.Deck[3], h.Deck[5]},
		drawn: 2 * orchard.Hand,
	}
}

func savePlot(runID int64, p plot) {
	plots.Set(strconv.FormatInt(runID, 10), p)
}

func gardenOf(p plot) orchard.Garden {
	return orchard.Garden{
		Planted:  append([]int{}, p.planted...),
		Dried:    append([]bool{}, p.dried...),
		Frostbit: append([]bool{}, p.frostbit...),
	}
}

func season(turn int) int {
	s := turn/2 + 1
	if s > orchard.Seasons {
		return orchard.Seasons
	}
	return s
}

func tripBudget(runID int64, tierID string) bool {
	if _, yes := ended(runID); yes {
		return false
	}
	if !budgetExpired(runID, tierID) {
		return false
	}
	endings.Set(strconv.FormatInt(runID, 10), ending{reason: "budget", floor: 1})
	return true
}

func budgetExpired(runID int64, tierID string) bool {
	budget := orchard.Budget(tierID)
	if budget == 0 {
		return false
	}
	_, acceptedAt, ok := lobby.Heights(runID)
	if !ok || acceptedAt < 1 {
		return false
	}
	return runtime.ChainHeight() >= acceptedAt+int64(budget)
}

func readyRun(runID int64) (playerA, playerB address, tierID string, split bool) {
	var ready, exists bool
	playerA, playerB, tierID, split, _, ready, exists = lobby.GetRun(runID)
	if !exists {
		panic("Run does not exist.")
	}
	if !ready {
		panic("This run is not ready.")
	}
	return
}

func inFloor(floor int) {
	if floor != 1 {
		panic("That floor is outside this tier.")
	}
}

func turnRefusal(seat string) string {
	if seat == run.SeatB {
		return "Player B plants now."
	}
	return "Player A plants now."
}

func ended(runID int64) (ending, bool) {
	end, ok := endings.Get(strconv.FormatInt(runID, 10)).(ending)
	return end, ok
}

func requireUser(cur realm, msg string) address {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic(msg)
	}
	return cur.Previous().Address()
}

func requireDoor(cur realm) {
	if !cur.IsCurrent() {
		panic("The Vault seals a banked run.")
	}
	prev := cur.Previous()
	if !prev.IsCode() || prev.IsEphemeral() || prev.PkgPath() != strings.TrimSuffix(packagePath, "hillside/v1")+"vault/v1" {
		panic("The Vault seals a banked run.")
	}
}

func ints(values []int) string {
	out := "["
	for i, n := range values {
		if i > 0 {
			out += ","
		}
		out += strconv.Itoa(n)
	}
	return out + "]"
}

func names(kinds []int) string {
	out := "["
	for i, k := range kinds {
		if i > 0 {
			out += ","
		}
		out += `"` + orchard.TreeName(k) + `"`
	}
	return out + "]"
}

func flag(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

func max0(n int) int {
	if n < 0 {
		return 0
	}
	return n
}


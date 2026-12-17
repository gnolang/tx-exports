package hearthstead

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// SiteURL is the home of the 3D game client and its landing page.
const SiteURL = "https://layer8labs8.github.io/Hearthstead/"

func onMainnet() bool { return runtime.ChainID() == "gnoland-1" }

// playURL opens the 3D client on the network this realm runs on.
func playURL() string {
	if onMainnet() {
		return SiteURL + "client/?chain=mainnet"
	}
	return SiteURL + "client/?chain=onyx"
}

// gnotHowTo tells a newcomer where their GNOT comes from on this network.
func gnotHowTo() string {
	if onMainnet() {
		return "Hold a little GNOT on Gno.land mainnet for fees"
	}
	return "Claim free testnet GNOT from the [Onyx Faucet](https://faucet.gno.land)"
}

func realmPath() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

// action links to gnoweb's function page with arguments filled in.
func action(fn string, args ...string) string {
	q := realmPath() + "$help&func=" + fn
	for i := 0; i+1 < len(args); i += 2 {
		q += "&" + args[i] + "=" + args[i+1]
	}
	return q
}

func page(p string) string { return realmPath() + ":" + p }

func mapLink(x, y int) string { return page("map/" + itoa(clampX(x)) + "/" + itoa(clampY(y))) }

func clampX(x int) int { return clamp(x, ViewW/2, WorldW-ViewW/2) }
func clampY(y int) int { return clamp(y, ViewH/2, WorldH-ViewH/2) }

func clamp(n, lo, hi int) int {
	if n < lo {
		return lo
	}
	if n > hi {
		return hi
	}
	return n
}

func villagerLink(a address) string {
	v, ok := villagers[a]
	if !ok {
		return "someone"
	}
	return "[" + v.Name + "](" + page("v/"+lowerStr(v.Name)) + ")"
}

func navBar() string {
	return "[🏡 Home](" + realmPath() + ") · [📜 Ledger](" + page("ledger") + ") · [🌍 World](" + page("world") + ") · [🌱 Farm](" + page("farm") + ") · [⚒️ Craft](" + page("craft") + ") · [🪙 Bank](" + page("bank") + ") · [💬 Chat](" + page("chat") + ") · [📐 Build](" + page("build") + ") · [👗 Wardrobe](" + page("wardrobe") + ") · [🏛️ Town Hall](" + page("town") + ")\n\n"
}

// Render serves:
//
//	""               the world around the central valley
//	"map/<x>/<y>"    the world around a tile (also "map?x=..&y=..")
//	"world"          the whole world as a minimap
//	"farm"           crop planting, watering, fertilizing & harvesting hub
//	"craft"          workshop: Planks/Bricks/Nails, 4-tier Tools & Stone Manors
//	"bank"           HEARTH token exchange (GNOT -> HEARTH), faucet & upgrades
//	"chat"           town square chat, direct mail & motto
//	"v/<name>"       a villager
//	"b/<id>"         a building's plaque
//	"build"          the building catalogue
//	"wardrobe"       visual cosmetic gallery & SetLook
//	"town"           treasury, market pool, building directory & API docs
//	"api/..."        machine-readable JSON endpoints for AI agents / gnomcp
func Render(path string) string {
	now := time.Now()
	q := ""
	if i := strings.Index(path, "?"); i >= 0 {
		path, q = path[:i], path[i+1:]
	}
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case parts[0] == "map":
		x, y := WorldW/2, WorldH/2
		if len(parts) == 3 {
			x, y = atoiOr(parts[1], x), atoiOr(parts[2], y)
		} else {
			x, y = atoiOr(queryValue(q, "x"), x), atoiOr(queryValue(q, "y"), y)
		}
		return renderMap(now, clampX(x), clampY(y))
	case len(parts) == 1 && parts[0] == "world":
		return renderWorld(now)
	case len(parts) == 1 && parts[0] == "farm":
		return renderFarm(now)
	case len(parts) == 1 && parts[0] == "craft":
		return renderCraft()
	case len(parts) == 1 && parts[0] == "bank":
		return renderBank() + renderLoans(now)
	case len(parts) == 1 && parts[0] == "chat":
		return renderChat(now)
	case len(parts) == 2 && parts[0] == "v":
		return renderVillager(parts[1], now)
	case len(parts) == 2 && parts[0] == "b":
		return renderBuilding(parts[1], now)
	case len(parts) == 1 && parts[0] == "build":
		return renderCatalogue()
	case len(parts) == 1 && parts[0] == "wardrobe":
		return renderWardrobe()
	case len(parts) == 1 && parts[0] == "town":
		return renderTown(now)
	case len(parts) == 1 && parts[0] == "ledger":
		return renderLedger(now)
	case len(parts) == 1 && parts[0] == "admin":
		return renderAdmin()
	case parts[0] == "api":
		return renderAPI(parts, now)
	}
	return renderHome(now)
}

func atoiOr(s string, def int) int {
	if len(s) == 0 || len(s) > 6 {
		return def
	}
	n, err := strconv.Atoi(s)
	if err != nil {
		return def
	}
	return n
}

func queryValue(q, name string) string {
	for _, kv := range strings.Split(q, "&") {
		if strings.HasPrefix(kv, name+"=") {
			return kv[len(name)+1:]
		}
	}
	return ""
}

// effectivelyHungry also counts a missed day that nobody has settled yet.
func effectivelyHungry(now time.Time) bool {
	return isHungry(now) || (needDay == dayOf(now)-1 && fedToday+granaryReserve < foodNeed())
}

func fedOn(now time.Time) int64 {
	if needDay == dayOf(now) {
		return fedToday
	}
	return 0
}

func bar(done, total int64) string {
	const width = 10
	if total <= 0 {
		return strings.Repeat("▓", width)
	}
	n := int(done * width / total)
	if n > width {
		n = width
	}
	return strings.Repeat("▓", n) + strings.Repeat("░", width-n)
}

func check(ok bool) string {
	if ok {
		return "✅"
	}
	return "⬜"
}

func statusLine(now time.Time) string {
	s := "**" + levelNames[level] + "** · 👥 " + i64(population()) + " people · " + strconv.Itoa(len(joinOrder)) + " villagers · " + seasonNames[seasonAt(now)] + " (" + dur(nextSeasonAt(now).Sub(now)) + " left) · " + weatherName(weatherFor(now))
	if isNight(now) {
		s += " night"
	}
	if festivalActive(now) {
		s += " · 🎉 **Festival active (" + dur(festivalEnd.Sub(now)) + " left): +25% yields & rep!**"
	}
	if effectivelyHungry(now) {
		s += " · ⚠️ **hungry: all work pays 80% today**"
	}
	return s + "\n\n"
}

// viewBlock is the map image with arrows to pan the camera.
func viewBlock(now time.Time, cx, cy int) string {
	return viewBlockFocus(now, cx, cy, "")
}

func viewBlockFocus(now time.Time, cx, cy int, focusAddr address) string {
	step := 8
	var sb strings.Builder
	sb.WriteString(svgImage("Hearthstead around "+coordName(cx, cy), mapSVGFocus(now, cx, cy, focusAddr)) + "\n\n")
	sb.WriteString("[⬅️ west](" + mapLink(cx-step, cy) + ") · [⬆️ north](" + mapLink(cx, cy-step) + ") · [⬇️ south](" + mapLink(cx, cy+step) + ") · [➡️ east](" + mapLink(cx+step, cy) + ") · [🗺️ whole world](" + page("world") + ") · centre " + coordName(cx, cy) + "\n\n")
	sb.WriteString("<gno-form path=\"map\">\n  <gno-input name=\"x\" type=\"number\" placeholder=\"x (0-127)\" />\n  <gno-input name=\"y\" type=\"number\" placeholder=\"y (0-127)\" />\n</gno-form>\n\n")
	return sb.String()
}

func renderHome(now time.Time) string {
	var sb strings.Builder
	sb.WriteString("# 🏡 Hearthstead\n\n")
	if paused {
		sb.WriteString("> ⏸️ **The village is paused by its admin** while something is fixed. Reading still works. [Details](" + page("admin") + ")\n\n")
	}
	if announce != "" {
		sb.WriteString("> 📣 **" + announce + "**\n\n")
	}
	if townMotto != "" {
		sb.WriteString("> *\"" + townMotto + "\"*\n\n")
	} else {
		sb.WriteString("*A village that every player builds together, run entirely by this realm: every tree, house, coin and Ledger page lives on chain.*\n\n")
	}
	sb.WriteString("**[▶ Play in 3D](" + playURL() + ")** · [🎮 Demo, no wallet](" + SiteURL + "client/) · [ℹ️ About](" + SiteURL + ") · or play right here with the links and forms below\n\n")
	sb.WriteString(navBar())
	sb.WriteString(statusLine(now))
	sb.WriteString(viewBlock(now, WorldW/2, WorldH/2))

	// Quick-jump bar to interesting live locations.
	m := merchantOffer(now)
	jumps := []string{"[🛒 Wandering Merchant (" + coordName(m.X, m.Y) + ")](" + mapLink(m.X, m.Y) + ")"}
	if b, ok := nearestBuildingOf(WorldW/2, WorldH/2, Tavern); ok {
		jumps = append(jumps, "[🍺 Tavern ("+coordName(b.X, b.Y)+")]("+mapLink(b.X, b.Y)+")")
	}
	if b, ok := nearestBuildingOf(WorldW/2, WorldH/2, Market); ok {
		jumps = append(jumps, "[⚖️ Market ("+coordName(b.X, b.Y)+")]("+mapLink(b.X, b.Y)+")")
	}
	if len(sites) > 0 {
		s := sites[len(sites)-1]
		jumps = append(jumps, "[🏗️ Latest site #"+strconv.Itoa(s.ID)+"]("+mapLink(s.X, s.Y)+")")
	}
	sb.WriteString("**Quick jump:** " + strings.Join(jumps, " · ") + "\n\n")

	// ---- 2-column live status dashboard (spacious layout for gnoweb viewports)
	sb.WriteString("<gno-columns>\n\n")

	// Col 1: Town progression & Festival
	if level < 4 {
		next := level + 1
		sb.WriteString("### 🎯 Next: " + levelNames[next] + "\n\n")
		switch next {
		case 2:
			sb.WriteString(check(population() >= 12) + " population " + i64(population()) + "/12\n\n" + check(hasBuilt(Well)) + " a Well\n\n")
		case 3:
			sb.WriteString(check(population() >= 32) + " population " + i64(population()) + "/32\n\n" + check(hasBuilt(Tavern)) + " a Tavern · " + check(hasBuilt(Market)) + " a Market\n\n")
		case 4:
			sb.WriteString(check(population() >= 60) + " population " + i64(population()) + "/60\n\n" + check(hasBuilt(TownHall)) + " a Town Hall\n\n")
		}
	} else {
		sb.WriteString("### 🏰 Hearthstead is a City\n\nRaise statues to its greatest builders!\n\n")
	}
	sb.WriteString("**Treasury:** " + treasury.String() + "\n\n")
	if festivalActive(now) {
		sb.WriteString("🎉 **Festival active** (" + dur(festivalEnd.Sub(now)) + " left) — +25% yields & rep!\n\n")
	} else {
		sb.WriteString("🎉 **Festival:** costs " + i64(FestivalCost) + " 🪙 (uses treasury first, Builder rank) · [Start Festival](" + action("StartFestival") + ")\n\n")
	}

	sb.WriteString("<gno-columns-sep />\n\n")

	// Col 2: Daily Granary & Reserve
	need, fed := foodNeed(), fedOn(now)
	sb.WriteString("### 🌾 Today's need: " + i64(need) + " food\n\n")
	sb.WriteString(bar(fed, need) + " " + i64(fed) + "/" + i64(need) + " fed\n\n")
	sb.WriteString("Reserve: " + bar(granaryReserve, reserveCap()) + " " + i64(granaryReserve) + "/" + i64(reserveCap()) + "\n\n")
	sb.WriteString("Full by 00:00 UTC → 1 🪙 per 10 food. Extra fills the reserve for lean days; unfed → 80% yields.\n\n")
	if room := feedRoomAt(now); room > 0 {
		q1 := minI64(room, 10)
		sb.WriteString("[Feed " + i64(q1) + "](" + action("Feed", "amount", i64(q1)) + ")")
		if room > 10 {
			q2 := minI64(room, 30)
			sb.WriteString(" · [Feed " + i64(q2) + "](" + action("Feed", "amount", i64(q2)) + ")")
		}
		sb.WriteString("\n\n")
	}
	sb.WriteString("<gno-form exec=\"Feed\">\n  <gno-input name=\"amount\" type=\"number\" placeholder=\"Food to give\" />\n</gno-form>\n\n")

	sb.WriteString("</gno-columns>\n\n")

	// ---- Wandering Merchant (& Tavern when built)
	if hasBuilt(Tavern) {
		sb.WriteString("<gno-columns>\n\n")
	}
	sb.WriteString("### 🛒 Wandering Merchant\n\n")
	sb.WriteString("Camped at [" + coordName(m.X, m.Y) + "](" + mapLink(m.X, m.Y) + ") this season. Offer: " + resEmoji[m.Res] + " **" + i64(m.Qty) + " " + resNames[m.Res] + "** → **" + i64(m.Gold) + " 🪙** + " + i64(MerchantRep) + " rep · [Visit Merchant](" + action("VisitMerchant") + ")\n\n")
	if hasBuilt(Tavern) {
		sb.WriteString("<gno-columns-sep />\n\n")
		o := orderFor(dayOf(now))
		left := OrderWinners - len(fillersOn(o.Day))
		sb.WriteString("### 🍺 The tavern\n\n> *\"" + innkeeperLine(o.Day) + "\"*\n\n")
		sb.WriteString("Today's order: " + resEmoji[o.ResA] + " " + i64(o.QtyA) + " " + resNames[o.ResA] + " and " + resEmoji[o.ResB] + " " + i64(o.QtyB) + " " + resNames[o.ResB] + " for **" + i64(o.Reward) + " 🪙**. Stand within 3 tiles of a tavern. ")
		if left > 0 {
			sb.WriteString(strconv.Itoa(left) + " of " + strconv.Itoa(OrderWinners) + " left · [deliver](" + action("FillOrder") + ")\n\n")
		} else {
			sb.WriteString("Filled for today.\n\n")
		}
		sb.WriteString("</gno-columns>\n\n")
	}

	// ---- Construction sites
	sb.WriteString(sitesBlock(now, sites, 8))

	// ---- Market AMM exchange (when Market stands)
	if hasBuilt(Market) {
		sb.WriteString(renderMarketPanel())
	}

	// ---- Live Town Square Chat & Planted Crops strip
	sb.WriteString("<gno-columns>\n\n")
	sb.WriteString("### 💬 Town Square Chat\n\n")
	if len(townChat) == 0 {
		sb.WriteString("Quiet in the square. Say hello to appear with a speech bubble on the map!\n\n")
	} else {
		lim := minInt(len(townChat), 5)
		for i := len(townChat) - 1; i >= len(townChat)-lim; i-- {
			cm := townChat[i]
			sb.WriteString("- **" + villagerLink(cm.From) + "** (" + cm.At.UTC().Format("15:04") + "): " + cm.Text + "\n")
		}
		sb.WriteString("\n")
	}
	sb.WriteString("<gno-form exec=\"Say\">\n  <gno-input name=\"message\" type=\"text\" placeholder=\"Say something to the village...\" />\n</gno-form>\n\n[Open full chat & mail →](" + page("chat") + ")\n\n")
	sb.WriteString("<gno-columns-sep />\n\n")
	sb.WriteString("### 🏝️ Island Farms (" + strconv.Itoa(growingCrops()) + " crops growing)\n\n")
	sb.WriteString("Claim **land of your own** (it rises from the sea when you arrive): buy plots with gold, plant **Turnips (10m)**, **Wheat (1h)**, **Pumpkins (3h)** or **Sunberries (6h)**, and fill your depot. Walk to a friend's farm and water their crops for **+2 🪙 & +8 rep**!\n\n")
	sb.WriteString("[🌾 Your farm →](" + page("farm") + ") · [🏕️ Go Home](" + action("GoHome") + ")\n\n")
	sb.WriteString("</gno-columns>\n\n")

	// ---- Quick-Start / Join + Wallet & HEARTH Token onboarding
	sb.WriteString("### 🧑‍🌾 Join & Play in 60 Seconds\n\n")
	sb.WriteString("1. **Connect Adena Wallet** (top bar). " + gnotHowTo() + ". Convert GNOT into **`HEARTH` Coin (`1 GNOT = 50 🪙`)** anytime in the [🪙 Token Bank](" + page("bank") + ").\n")
	sb.WriteString("2. **Arrive** with a name (3–16 letters, digits, `_` or `-`). You spawn in the central valley with " + StartBundle.String() + " and **" + itoa(MaxEnergy) + " instant daily energy**.\n\n")
	sb.WriteString("<gno-form exec=\"Join\">\n  <gno-input name=\"name\" type=\"text\" placeholder=\"Your name\" />\n</gno-form>\n\n")
	sb.WriteString("3. **Chop real trees (`Chop`), mine Iron (`Mine`), plant crops (`:farm`), and forge tiered tools (`:craft`):** Wooden → Stone → Iron → **Golden** tools boost yields up to **+110%** and shine on your map avatar!\n")
	sb.WriteString("4. **Build together:** [propose a building](" + page("build") + "), chip in with `ContributeBundle` (1 low-fee tx), or deliver crafted **Planks/Bricks/Nails** (`DeliverPart`) for **2× building credit & +50% rep**.\n\n")

	// ---- 2-column Leaders & Town Chronicle
	sb.WriteString("<gno-columns>\n\n")
	sb.WriteString("### 🏆 Pillars of Hearthstead\n\n" + renderLeaders() + "\n")
	sb.WriteString("<gno-columns-sep />\n\n")
	sb.WriteString("### 📜 News\n\n")
	if len(events) == 0 {
		sb.WriteString("All quiet. Be the first to arrive.\n\n")
	}
	for i := len(events) - 1; i >= 0; i-- {
		sb.WriteString("- " + events[i].At.UTC().Format("Jan 2 15:04") + " · " + events[i].Text + "\n")
	}
	sb.WriteString("\n</gno-columns>\n\n")

	sb.WriteString(strconv.Itoa(len(buildings)) + " buildings · [building catalogue](" + page("build") + ") · [wardrobe](" + page("wardrobe") + ") · [town hall](" + page("town") + ") · [whole world](" + page("world") + ") · [JSON API](" + page("api/world") + ") · [admin & moderation](" + page("admin") + ")\n")
	return sb.String()
}

func renderMarketPanel() string {
	var sb strings.Builder
	sb.WriteString("### ⚖️ Market Exchange (On-Chain AMM)\n\n")
	sb.WriteString("Stand within " + itoa(BoostRadius) + " tiles of a Market to swap resources dynamically (`x·y = k`, 5% fee stays in pool; " + i64(marketSwaps) + " swaps completed).\n\n")
	sb.WriteString("| Offer | Receive (live quote) |\n|---|---|\n")
	sb.WriteString("| 🪵 20 wood | 🪨 " + i64(swapQuoteRaw(Wood, Stone, 20)) + " stone · 🌾 " + i64(swapQuoteRaw(Wood, Food, 20)) + " food · 🪙 " + i64(swapQuoteRaw(Wood, Gold, 20)) + " gold |\n")
	sb.WriteString("| 🪨 20 stone | 🪵 " + i64(swapQuoteRaw(Stone, Wood, 20)) + " wood · 🌾 " + i64(swapQuoteRaw(Stone, Food, 20)) + " food · 🪙 " + i64(swapQuoteRaw(Stone, Gold, 20)) + " gold |\n")
	sb.WriteString("| 🌾 20 food | 🪵 " + i64(swapQuoteRaw(Food, Wood, 20)) + " wood · 🪨 " + i64(swapQuoteRaw(Food, Stone, 20)) + " stone · 🪙 " + i64(swapQuoteRaw(Food, Gold, 20)) + " gold |\n")
	sb.WriteString("| 🪙 5 gold | 🪵 " + i64(swapQuoteRaw(Gold, Wood, 5)) + " wood · 🪨 " + i64(swapQuoteRaw(Gold, Stone, 5)) + " stone · 🌾 " + i64(swapQuoteRaw(Gold, Food, 5)) + " food |\n\n")
	sb.WriteString("<gno-form exec=\"Swap\">\n")
	sb.WriteString(selectBlock("giveRes", resNames[:], 0))
	sb.WriteString(selectBlock("wantRes", resNames[:], 1))
	sb.WriteString("  <gno-input name=\"amount\" type=\"number\" placeholder=\"Amount\" />\n</gno-form>\n\n")
	return sb.String()
}

// sitesBlock lists up to max construction sites, newest first.
func sitesBlock(now time.Time, list []*Site, max int) string {
	var sb strings.Builder
	sb.WriteString("### 🏗️ Construction sites (" + strconv.Itoa(len(list)) + ")\n\n")
	if len(list) == 0 {
		sb.WriteString("Nothing is being built here. [Choose a building](" + page("build") + ").\n\n")
		return sb.String()
	}
	shown := 0
	for i := len(list) - 1; i >= 0 && shown < max; i-- {
		s := list[i]
		shown++
		k := kinds[s.Kind]
		sb.WriteString("**#" + strconv.Itoa(s.ID) + " " + k.Name + "** at [" + coordName(s.X, s.Y) + "](" + mapLink(s.X, s.Y) + "), started by " + villagerLink(s.By))
		if now.Sub(s.LastPay) >= AbandonAfter {
			sb.WriteString(" · ⚠️ abandoned, will be cleared")
		} else {
			sb.WriteString(" · abandoned in " + dur(AbandonAfter-now.Sub(s.LastPay)) + " without help")
		}
		canGrant := false
		for r := 0; r < numRes; r++ {
			if s.Need[r] > s.Paid[r] && treasury[r] > 0 {
				canGrant = true
			}
		}
		if canGrant {
			sb.WriteString(" · [🏛️ Mason Treasury Grant](" + action("TreasuryGrant", "site", strconv.Itoa(s.ID)) + ")")
		}
		sb.WriteString("\n\n| Resource | Progress | Quick Help |\n|---|---|---|\n")
		for r := 0; r < numRes; r++ {
			if s.Need[r] == 0 {
				continue
			}
			left := s.Need[r] - s.Paid[r]
			act := "✅ Done"
			if left > 0 {
				give := minI64(left, 10)
				act = "[give " + i64(give) + "](" + action("Contribute", "site", strconv.Itoa(s.ID), "resource", resNames[r], "amount", i64(give)) + ")"
			}
			sb.WriteString("| " + resEmoji[r] + " " + capFirst(resNames[r]) + " | " + bar(s.Paid[r], s.Need[r]) + " " + i64(s.Paid[r]) + "/" + i64(s.Need[r]) + " | " + act + " |\n")
		}
		sb.WriteString("\n")
	}
	if len(list) > max {
		sb.WriteString("…and " + strconv.Itoa(len(list)-max) + " more.\n\n")
	}
	sb.WriteString("<gno-columns>\n\n**Contribute one resource:**\n\n<gno-form exec=\"Contribute\">\n  <gno-input name=\"site\" type=\"number\" placeholder=\"Site number\" />\n" + selectBlock("resource", resNames[:], 0) + "  <gno-input name=\"amount\" type=\"number\" placeholder=\"Amount\" />\n</gno-form>\n\n<gno-columns-sep />\n\n**Batch contribute (1 tx, lower fee):**\n\n<gno-form exec=\"ContributeBundle\">\n  <gno-input name=\"site\" type=\"number\" placeholder=\"Site #\" />\n  <gno-input name=\"wood\" type=\"number\" placeholder=\"Wood (0)\" />\n  <gno-input name=\"stone\" type=\"number\" placeholder=\"Stone (0)\" />\n  <gno-input name=\"food\" type=\"number\" placeholder=\"Food (0)\" />\n  <gno-input name=\"gold\" type=\"number\" placeholder=\"Gold (0)\" />\n</gno-form>\n\n</gno-columns>\n\n")
	return sb.String()
}

func minI64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}

// topVillagers returns up to n villagers by reputation, earlier arrivals first
// on ties. Uses the O(1) cached leaderboard when indexed, with a linear scan
// fallback for tests that inject villagers directly.
func topVillagers(n int) []*Villager {
	if len(topBoard) > 0 && n <= maxLeaders {
		lim := minInt(n, len(topBoard))
		out := make([]*Villager, lim)
		for i := 0; i < lim; i++ {
			out[i] = villagers[topBoard[i]]
		}
		return out
	}
	var top []*Villager
	taken := map[address]bool{}
	for len(top) < n {
		var best *Villager
		for _, a := range joinOrder {
			v := villagers[a]
			if taken[a] {
				continue
			}
			if best == nil || v.Rep > best.Rep {
				best = v
			}
		}
		if best == nil {
			break
		}
		taken[best.Addr] = true
		top = append(top, best)
	}
	return top
}

// insertTop keeps list sorted by reputation, at most n long.
func insertTop(list []*Villager, v *Villager, n int) []*Villager {
	i := len(list)
	for i > 0 && list[i-1].Rep < v.Rep {
		i--
	}
	if i >= n {
		return list
	}
	list = append(list, nil)
	copy(list[i+1:], list[i:])
	list[i] = v
	if len(list) > n {
		list = list[:n]
	}
	return list
}

func renderLeaders() string {
	top := topVillagers(10)
	if len(top) == 0 {
		return "No villagers yet.\n"
	}
	var sb strings.Builder
	sb.WriteString("| # | Villager | Rank | Rep | Given |\n|---|---|---|---|---|\n")
	for i, v := range top {
		who := villagerLink(v.Addr)
		if v.Agent {
			who += " 🤖"
		}
		sb.WriteString("| " + strconv.Itoa(i+1) + " | " + who + " | " + rankOf(v.Rep) + " | " + i64(v.Rep) + " | " + v.Given.String() + " |\n")
	}
	return sb.String()
}

func renderMap(now time.Time, cx, cy int) string {
	var sb strings.Builder
	sb.WriteString("# 🗺️ Hearthstead around " + coordName(cx, cy) + "\n\n" + navBar())
	sb.WriteString(statusLine(now))
	sb.WriteString(viewBlock(now, cx, cy))
	ox, oy := viewOrigin(cx, cy)
	var here []*Site
	for _, s := range sites {
		if s.X >= ox && s.Y >= oy && s.X < ox+ViewW && s.Y < oy+ViewH {
			here = append(here, s)
		}
	}
	sb.WriteString(sitesBlock(now, here, 8))

	cx0, cx1 := clamp(ox>>chunkShift, 0, chunkCols-1), clamp((ox+ViewW-1)>>chunkShift, 0, chunkCols-1)
	cy0, cy1 := clamp(oy>>chunkShift, 0, chunkCols-1), clamp((oy+ViewH-1)>>chunkShift, 0, chunkCols-1)

	var bLinks []string
	for ccy := cy0; ccy <= cy1 && len(bLinks) < 20; ccy++ {
		base := ccy * chunkCols
		for ccx := cx0; ccx <= cx1 && len(bLinks) < 20; ccx++ {
			for _, b := range chunkBuildings[base+ccx] {
				if b.X >= ox && b.Y >= oy && b.X < ox+ViewW && b.Y < oy+ViewH {
					bLinks = append(bLinks, "["+kinds[b.Kind].Name+" ("+coordName(b.X, b.Y)+")]("+page("b/"+strconv.Itoa(b.ID))+")")
					if len(bLinks) == 20 {
						break
					}
				}
			}
		}
	}
	if len(bLinks) > 0 {
		sb.WriteString("**Buildings here:** " + strings.Join(bLinks, ", ") + "\n\n")
	}

	var names []string
	seenV := map[address]bool{}
	for _, a := range walkers {
		if len(names) >= 20 {
			break
		}
		if v, ok := villagers[a]; ok && v.walking(now) {
			wx, wy, _ := villagerPos(v, now)
			if wx >= ox && wy >= oy && wx < ox+ViewW && wy < oy+ViewH {
				seenV[a] = true
				names = append(names, villagerLink(a)+" ("+coordName(wx, wy)+" 🚶)")
			}
		}
	}
	for ccy := cy0; ccy <= cy1 && len(names) < 20; ccy++ {
		base := ccy * chunkCols
		for ccx := cx0; ccx <= cx1 && len(names) < 20; ccx++ {
			for _, a := range chunkVillagers[base+ccx] {
				if seenV[a] {
					continue
				}
				v := villagers[a]
				if v.X >= ox && v.Y >= oy && v.X < ox+ViewW && v.Y < oy+ViewH {
					names = append(names, villagerLink(a)+" ("+coordName(v.X, v.Y)+")")
					if len(names) == 20 {
						break
					}
				}
			}
		}
	}
	if len(names) > 0 {
		sb.WriteString("**Villagers here:** " + strings.Join(names, ", ") + "\n")
	}
	return sb.String()
}

func renderWorld(now time.Time) string {
	m := merchantOffer(now)
	var sb strings.Builder
	sb.WriteString("# 🌍 The world of Hearthstead\n\n" + navBar())
	sb.WriteString(svgImage("The whole world", minimapSVG(WorldW/2, WorldH/2)) + "\n\n")
	sb.WriteString("A " + itoa(WorldW) + "×" + itoa(WorldH) + " procedural world grown from a single seed (zero storage).\n\n")
	sb.WriteString("⬜ villagers · 🟥 buildings · 🟨 construction sites · ✨ rare landmarks (+30% yield) · 🩷 [Wandering Merchant (" + coordName(m.X, m.Y) + ")](" + mapLink(m.X, m.Y) + "). The yellow frame is the home view.\n\n")
	sb.WriteString("<gno-form path=\"map\">\n  <gno-input name=\"x\" type=\"number\" placeholder=\"x (0-127)\" />\n  <gno-input name=\"y\" type=\"number\" placeholder=\"y (0-127)\" />\n</gno-form>\n")
	return sb.String()
}

func nearestWalkableStep(x, y, dx, dy int) (int, int, bool) {
	for s := 4; s >= 1; s-- {
		tx, ty := clamp(x+dx*s, 0, WorldW-1), clamp(y+dy*s, 0, WorldH-1)
		if tx == x && ty == y {
			continue
		}
		t := terrainAt(tx, ty)
		b := buildingAt(tx, ty)
		if walkable(t) || (b != nil && b.Kind == Bridge) {
			return tx, ty, true
		}
	}
	return x, y, false
}

func renderVillager(name string, now time.Time) string {
	if !validName(name) {
		return notFound("Nobody by that name")
	}
	a, ok := byName[lowerStr(name)]
	if !ok {
		return notFound("Nobody by that name")
	}
	v := villagers[a]
	var sb strings.Builder
	sb.WriteString("# 🧑‍🌾 " + v.Name + "\n\n" + navBar())

	// ---- 2-column villager hero card
	sb.WriteString("<gno-columns>\n\n")
	sb.WriteString(svgImage(v.Name, avatarSVGTiered(v.Look, avatarToolTier(v))) + "\n\n")
	sb.WriteString("**" + rankOf(v.Rep) + "** · reputation " + i64(v.Rep) + " · arrived " + v.Joined.UTC().Format("Jan 2, 2006") + "\n\n")
	sb.WriteString("*" + capFirst(lookText(v.Look)) + ".*\n\n")
	if AgentPlaying(a) {
		sb.WriteString("🤖 **An AI agent is playing this villager right now.**\n\n")
	} else if v.Agent {
		sb.WriteString("🤖 *This villager has been played by an AI agent.*\n\n")
	}
	for i, need := range rankRep {
		if v.Rep < need {
			sb.WriteString("Next rank: **" + rankNames[i] + "** at " + i64(need) + " rep (" + bar(v.Rep, need) + ").\n\n")
			break
		}
	}

	sb.WriteString("<gno-columns-sep />\n\n")
	centerT, tMask, lmMask := scan3x3(v.X, v.Y)
	where := coordName(v.X, v.Y) + " (" + terrainNames[centerT] + ")"
	eLeft := v.energyLeft(now)
	sb.WriteString("⚡ **Daily Energy:** " + itoa(eLeft) + "/" + itoa(v.maxEnergy()) + " · 🌱 **Max Plots:** " + itoa(v.maxPlots()) + " · [🪙 Upgrade in Bank](" + page("bank") + ")\n\n")
	if lmMask != 0 {
		var lms []string
		for l := LAncientOak; l < numLandmarks; l++ {
			if lmMask&(1<<uint(l)) != 0 {
				lms = append(lms, landmarkNames[l])
			}
		}
		sb.WriteString("✨ **Near rare landmark (+30%):** " + strings.Join(lms, ", ") + "\n\n")
	}
	switch {
	case v.walking(now):
		sb.WriteString("🚶 **Walking** to " + where + ", arriving in " + dur(v.ArriveAt.Sub(now)) + ".\n\n")
	case v.Job == noJob:
		sb.WriteString("**Idle** at " + where + ".")
		if eLeft > 0 {
			_, fRes, fAmt, _ := forageInfo(v.X, v.Y, now, effectivelyHungry(now))
			sb.WriteString(" · [⚡ Forage (+" + i64(fAmt) + " " + resEmoji[fRes] + ")](" + action("Forage") + ")")
			// 1-click real tree chopping & mountain mining if standing within GatherReach!
			if tx, ty, ok := findNearbyNode(v.X, v.Y, TForest, now); ok {
				sb.WriteString(" · [🪓 Chop Tree (" + coordName(tx, ty) + ")](" + action("Chop", "x", itoa(tx), "y", itoa(ty)) + ")")
			}
			if mx, my, ok := findNearbyNode(v.X, v.Y, TMountain, now); ok {
				sb.WriteString(" · [⛏️ Mine Iron (" + coordName(mx, my) + ")](" + action("Mine", "x", itoa(mx), "y", itoa(my)) + ")")
			}
		}

		sb.WriteString("\n\n")
	case now.Before(v.JobEnd):
		j := jobs[v.Job]
		sb.WriteString(j.Emoji + " **" + capFirst(j.Verb) + "** at " + where + ", done in " + dur(v.JobEnd.Sub(now)) + ".\n\n")
	default:
		j := jobs[v.Job]
		sb.WriteString(j.Emoji + " **Finished " + j.Verb + "!** [✅ Collect](" + action("Collect") + ") · [🔁 Collect & Repeat (1 tx)](" + action("CollectAndStart", "job", j.Name) + ")\n\n")
	}
	sb.WriteString("**Workshop Parts:** 🪵 " + i64(v.Parts[PartPlanks]) + " planks · 🧱 " + i64(v.Parts[PartBricks]) + " bricks · 🔩 " + i64(v.Parts[PartNails]) + " nails · [⚒️ Craft →](" + page("craft") + ")\n\n")
	sb.WriteString("**Tools:** 🪓 " + toolTierNames[v.Tools[ToolAxe]] + " · ⛏️ " + toolTierNames[v.Tools[ToolPickaxe]] + " · 🌾 " + toolTierNames[v.Tools[ToolHoe]] + " · 🎣 " + toolTierNames[v.Tools[ToolRod]] + "\n\n")
	sb.WriteString("Given: " + v.Given.String() + " · jobs: " + i64(v.Jobs) + " · trees: " + i64(v.TreesChopped) + " · mines: " + i64(v.RocksMined) + " · harvests: " + i64(v.Harvests) + "\n\n")
	if mNear := merchantOffer(now); !v.walking(now) && dist(v.X, v.Y, mNear.X, mNear.Y) <= MerchantReach {
		sb.WriteString("🛒 **Wandering Merchant is right here!** " + resEmoji[mNear.Res] + " " + i64(mNear.Qty) + " → " + i64(mNear.Gold) + " 🪙 · [Visit Merchant](" + action("VisitMerchant") + ")\n\n")
	}
	if recentSpeaker(v, now) {
		sb.WriteString("💬 *\"" + v.LastSaid + "\"*\n\n")
	}
	sb.WriteString("</gno-columns>\n\n")

	// Full-width inventory table so column headers never wrap mid-word.
	sb.WriteString("| 🪵 Wood | 🪨 Stone | ⚙️ Iron | 🌾 Food | 🪙 HEARTH |\n|---|---|---|---|---|\n| " + i64(v.Res[Wood]) + " | " + i64(v.Res[Stone]) + " | " + i64(v.Iron) + " | " + i64(v.Res[Food]) + " | " + i64(v.Res[Gold]) + " |\n\n")

	sb.WriteString(viewBlockFocus(now, clampX(v.X), clampY(v.Y), v.Addr))

	var names []string
	for _, bid := range v.Carved {
		if bid >= 1 && bid <= len(buildings) {
			b := buildings[bid-1]
			names = append(names, "["+kinds[b.Kind].Name+" at "+coordName(b.X, b.Y)+"]("+page("b/"+strconv.Itoa(b.ID))+")")
		}
	}
	if len(names) > 0 {
		sb.WriteString("**Name carved on:** " + strings.Join(names, ", ") + "\n\n")
	}

	// ---- Villager's island & direct mailbox
	is := peekIsland(v.Addr)
	growing, myRipe := 0, 0
	for _, p := range is.Plots {
		if p.Crop >= 0 {
			growing++
			if !now.Before(p.ReadyAt) {
				myRipe++
			}
		}
	}
	inbox := mailboxes[v.Addr]
	{
		sb.WriteString("<gno-columns>\n\n")
		sb.WriteString("#### 🌾 Farm (" + strconv.Itoa(len(is.Plots)) + "/" + strconv.Itoa(v.maxPlots()) + " plots, " + strconv.Itoa(growing) + " growing)\n\n")
		sb.WriteString("Depot " + i64(is.stored()) + "/" + i64(depotCap[is.DepotLevel]) + ":")
		for _, c := range crops {
			sb.WriteString(" " + c.Emoji + " " + i64(is.Produce[c.ID]))
		}
		sb.WriteString("\n\n")
		if myRipe > 0 {
			sb.WriteString("[🧺 Harvest All Ripe (" + strconv.Itoa(myRipe) + ") in 1 tx](" + action("HarvestAll") + ")\n\n")
		}
		if v.chestReady(now) {
			sb.WriteString("🎁 **Daily chest ready** (day " + itoa(chestStreakFor(v, dayOf(now))) + " of " + itoa(ChestStreakCycle) + "): [GoHome](" + action("GoHome") + ") and [OpenChest](" + action("OpenChest") + ")\n\n")
		} else if v.LastChest != "" {
			sb.WriteString("🎁 Today's chest (day " + itoa(v.ChestStreak) + "): " + v.LastChest + "\n\n")
		}
		sb.WriteString("[Open your farm →](" + page("farm") + ")\n\n")
		sb.WriteString(renderTasks(v, now))
		sb.WriteString("<gno-columns-sep />\n\n")
		sb.WriteString("#### 📬 Direct Mail (" + strconv.Itoa(len(inbox)) + ")\n\n")
		if len(inbox) == 0 {
			sb.WriteString("No mail yet.\n\n")
		} else {
			for i := len(inbox) - 1; i >= 0; i-- {
				msg := inbox[i]
				sb.WriteString("- **" + villagerLink(msg.From) + "** (" + msg.At.UTC().Format("Jan 2 15:04") + "): " + msg.Text + "\n")
			}
			sb.WriteString("\n")
		}
		sb.WriteString("</gno-columns>\n\n")
	}

	sb.WriteString("---\n\n### Your actions\n\nThese forms act on **your own** villager, whoever's page this is.\n\n")

	// ---- Full-width Work Here yield table (no narrow-column wrapping!)
	sb.WriteString("#### ⚒️ Work here\n\n")
	sb.WriteString("| Job | Availability | Boost | Est. Yield |\n|---|---|---|---|\n")
	hungry := effectivelyHungry(now)
	jobNames := make([]string, len(jobs))
	for i, j := range jobs {
		jobNames[i] = j.Name
		okHere := true
		switch j.ID {
		case Woodcutting:
			okHere = tMask&(1<<uint(TForest)) != 0
		case Quarrying:
			okHere = tMask&(1<<uint(TMountain)) != 0
		case Farming:
			okHere = centerT == TGrass || centerT == TFlowers
		case Fishing:
			okHere = tMask&(1<<uint(TWater)) != 0
		}
		bp := boostPctWithLM(j.ID, v.X, v.Y, lmMask) + toolBoostForJob(v, j.ID)
		est := j.Base * (100 + bp) / 100
		est = est * seasonPct(j.ID, now) / 100
		if festivalActive(now) {
			est = est * 125 / 100
		}
		if hungry {
			est = est * 80 / 100
		}
		if est < 1 {
			est = 1
		}
		status := "✅ [start](" + action("StartJob", "job", j.Name) + ")"
		if !okHere {
			status = "⬜ " + j.Where
		}
		sb.WriteString("| " + j.Emoji + " " + capFirst(j.Name) + " | " + status + " | +" + i64(bp) + "% | " + i64(est) + " " + resEmoji[j.Gives] + " |\n")
	}
	sb.WriteString("\n")

	// ---- Smart 1-click travel + StartJob form in 2 spacious columns
	sb.WriteString("<gno-columns>\n\n")
	sb.WriteString("#### 🧭 Walk (1-click or custom)\n\n")
	var steps []string
	for _, dir := range []struct {
		lbl    string
		dx, dy int
	}{{"⬅️ W", -1, 0}, {"⬆️ N", 0, -1}, {"⬇️ S", 0, 1}, {"➡️ E", 1, 0}} {
		if tx, ty, ok := nearestWalkableStep(v.X, v.Y, dir.dx, dir.dy); ok {
			steps = append(steps, "["+dir.lbl+" ("+coordName(tx, ty)+")]("+action("Travel", "x", itoa(tx), "y", itoa(ty))+")")
		}
	}
	if len(steps) > 0 {
		sb.WriteString("**Quick step:** " + strings.Join(steps, " · ") + "\n\n")
	}
	var dests []string
	spots := findNearestSpots(v.X, v.Y, 12)
	if spots.forest.ok && dist(v.X, v.Y, spots.forest.x, spots.forest.y) > 0 {
		d := dist(v.X, v.Y, spots.forest.x, spots.forest.y)
		dests = append(dests, "[🌲 Forest ("+coordName(spots.forest.x, spots.forest.y)+", "+dur(time.Duration(d)*TravelPerTile)+")]("+action("Travel", "x", itoa(spots.forest.x), "y", itoa(spots.forest.y))+")")
	}
	if spots.mountain.ok && dist(v.X, v.Y, spots.mountain.x, spots.mountain.y) > 0 {
		d := dist(v.X, v.Y, spots.mountain.x, spots.mountain.y)
		dests = append(dests, "[⛰️ Mountain ("+coordName(spots.mountain.x, spots.mountain.y)+", "+dur(time.Duration(d)*TravelPerTile)+")]("+action("Travel", "x", itoa(spots.mountain.x), "y", itoa(spots.mountain.y))+")")
	}
	if spots.water.ok && dist(v.X, v.Y, spots.water.x, spots.water.y) > 0 {
		d := dist(v.X, v.Y, spots.water.x, spots.water.y)
		dests = append(dests, "[💧 Water ("+coordName(spots.water.x, spots.water.y)+", "+dur(time.Duration(d)*TravelPerTile)+")]("+action("Travel", "x", itoa(spots.water.x), "y", itoa(spots.water.y))+")")
	}
	m := merchantOffer(now)
	if md := dist(v.X, v.Y, m.X, m.Y); md > 0 && md <= MaxTravel {
		dests = append(dests, "[🛒 Merchant ("+coordName(m.X, m.Y)+", "+dur(time.Duration(md)*TravelPerTile)+")]("+action("Travel", "x", itoa(m.X), "y", itoa(m.Y))+")")
	}
	if len(dests) > 0 {
		sb.WriteString("**Nearest spots:** " + strings.Join(dests, " · ") + "\n\n")
	}
	sb.WriteString("<gno-form exec=\"Travel\">\n  <gno-input name=\"x\" type=\"number\" placeholder=\"x\" />\n  <gno-input name=\"y\" type=\"number\" placeholder=\"y\" />\n</gno-form>\n\n")

	sb.WriteString("<gno-columns-sep />\n\n")
	sb.WriteString("#### ⚒️ Start a job\n\nPick any job valid on your current tile:\n\n<gno-form exec=\"StartJob\">\n" + selectBlock("job", jobNames, Farming) + "</gno-form>\n\n")
	sb.WriteString("</gno-columns>\n\n")

	// ---- Give resources + Send message + Dress Up
	sb.WriteString("<gno-columns>\n\n")
	sb.WriteString("#### 🤝 Gift to a villager\n\n<gno-form exec=\"Give\">\n  <gno-input name=\"toName\" type=\"text\" placeholder=\"Recipient name\" />\n" + selectBlock("resource", resNames[:], 0) + "  <gno-input name=\"amount\" type=\"number\" placeholder=\"Amount\" />\n</gno-form>\n\n")
	sb.WriteString("#### ✉️ Send direct mail\n\n<gno-form exec=\"Whisper\">\n  <gno-input name=\"toName\" type=\"text\" placeholder=\"Recipient name\" />\n  <gno-input name=\"message\" type=\"text\" placeholder=\"Short message...\" />\n</gno-form>\n\n")
	sb.WriteString("🪙 Need HEARTH? [BuyToken (1 GNOT = 50 🪙)](" + action("BuyToken") + ") · [🪙 Token Bank](" + page("bank") + ") · [API JSON](" + page("api/v/"+lowerStr(v.Name)) + ")\n\n")

	sb.WriteString("<gno-columns-sep />\n\n")
	sb.WriteString("#### 👗 Dress up\n\nWizard hat 50 🪙, golden gloves 30 🪙, flower crown for Builders, golden crown for Elders at 200 🪙. [Preview all in Wardrobe →](" + page("wardrobe") + ")\n\n")
	sb.WriteString(renderLookForm())
	sb.WriteString("\n</gno-columns>\n")
	return sb.String()
}

func renderLookForm() string {
	var sb strings.Builder
	sb.WriteString("<gno-form exec=\"Dress\">\n")
	sb.WriteString(selectBlock("skin", avatarOptions(0), 0))
	sb.WriteString(selectBlock("hair", avatarOptions(1), 0))
	sb.WriteString(selectBlock("hairColor", avatarOptions(2), 0))
	sb.WriteString(selectBlock("shirt", avatarOptions(3), 0))
	sb.WriteString(selectBlock("pants", avatarOptions(3), 5))
	sb.WriteString(selectBlock("hat", avatarOptions(4), 0))
	sb.WriteString(selectBlock("gloves", avatarOptions(5), 0))
	sb.WriteString(selectBlock("tool", avatarOptions(6), 1))
	sb.WriteString("</gno-form>\n")
	return sb.String()
}

func selectBlock(name string, options []string, selectedIdx int) string {
	var sb strings.Builder
	for i, o := range options {
		sb.WriteString("  <gno-select name=\"")
		sb.WriteString(name)
		sb.WriteString("\" value=\"")
		sb.WriteString(o)
		sb.WriteString("\"")
		if i == selectedIdx {
			sb.WriteString(" selected=\"true\"")
		}
		sb.WriteString(" />\n")
	}
	return sb.String()
}

func notFound(title string) string {
	return "# " + title + "\n\n[← Back to Hearthstead](" + realmPath() + ")\n"
}

func renderBuilding(id string, now time.Time) string {
	n := atoiOr(id, 0)
	if n < 1 || n > len(buildings) {
		return notFound("No such building")
	}
	b := buildings[n-1]
	k := kinds[b.Kind]
	var sb strings.Builder
	sb.WriteString("# 🏛️ " + k.Name)
	if b.Kind == House && b.Tier >= 1 {
		sb.WriteString(" (Stone Manor)")
	}
	sb.WriteString(" at " + coordName(b.X, b.Y) + "\n\n" + navBar())
	sb.WriteString(svgImage(k.Name+" on the map", mapSVGFocusTile(now, clampX(b.X), clampY(b.Y), "", b.X, b.Y)) + "\n\n")
	sb.WriteString("<gno-columns>\n\n")
	sb.WriteString("**Finished:** " + b.Built.UTC().Format("Jan 2, 2006 15:04 UTC") + "\n\n")
	sb.WriteString("**Effect:** " + k.Effect)
	if b.Kind == House && b.Tier >= 1 {
		sb.WriteString(" + **Manor Upgrade (+4 extra population!)**")
	}
	sb.WriteString("\n\n")
	if b.Kind == House && b.Tier == 0 {
		sb.WriteString("🏰 **Upgrade to Stone Manor (+4 pop, +60 rep):** needs 6 Planks, 6 Bricks, 4 Nails, 20 HEARTH · [Upgrade House](" + action("UpgradeHouse", "buildingID", strconv.Itoa(b.ID)) + ")\n\n")
	}
	sb.WriteString("[See it on the map](" + mapLink(b.X, b.Y) + ")\n\n")
	sb.WriteString("**Built by**\n\n")
	medals := []string{"🥇", "🥈", "🥉"}
	for i, a := range b.Top {
		sb.WriteString("- " + medals[i] + " " + villagerLink(a) + "\n")
	}
	if len(b.Top) == 0 {
		sb.WriteString("The founders of Hearthstead.\n")
	}
	sb.WriteString("\n<gno-columns-sep />\n\n")
	if len(b.Top) > 0 {
		if hero, ok := villagers[b.Top[0]]; ok {
			sb.WriteString("**Lead Builder**\n\n" + svgImage(hero.Name, avatarSVGTiered(hero.Look, avatarToolTier(hero))) + "\n\n" + villagerLink(hero.Addr) + " · " + rankOf(hero.Rep) + "\n")
		}
	} else {
		sb.WriteString("*A founding monument of Hearthstead.*\n")
	}
	sb.WriteString("\n</gno-columns>\n")
	return sb.String()
}

func renderCatalogue() string {
	var sb strings.Builder
	sb.WriteString("# 📐 What can Hearthstead build?\n\n" + navBar())
	sb.WriteString("Stand where you want to build, then propose within " + strconv.Itoa(BuildReach) + " tiles. Proposing costs " + i64(ProposeFee) + " 🪙 and opens a site anyone can pay into; you may have " + strconv.Itoa(MaxOwnSites) + " open at once. A site nobody helps for 3 days is abandoned and its materials enter the town treasury.\n\n")
	sb.WriteString("| Building | Cost | Needs | Spacing | Built | Effect |\n|---|---|---|---|---|---|\n")
	for _, k := range kinds {
		spacing := "—"
		if k.Radius > 0 {
			spacing = strconv.Itoa(k.Radius) + " tiles"
		}
		lock := ""
		if level < k.Level {
			lock = " 🔒"
		}
		sb.WriteString("| " + k.Name + lock + " | " + k.Cost.String() + " | " + levelNames[k.Level] + " | " + spacing + " | " + strconv.Itoa(built[k.ID]) + " | " + k.Effect + " |\n")
	}
	var avail []string
	for _, k := range kinds {
		if level >= k.Level {
			avail = append(avail, k.Name)
		}
	}
	sb.WriteString("\n<gno-form exec=\"Propose\">\n" + selectBlock("building", avail, 0) + "  <gno-input name=\"x\" type=\"number\" placeholder=\"x\" />\n  <gno-input name=\"y\" type=\"number\" placeholder=\"y\" />\n</gno-form>\n")
	sb.WriteString("\n---\n\n## 🧱 Sandbox Blocks (Valley & Private Island)\n\n")
	sb.WriteString("Build cabins, castles, torches, campfires, river bridges and readable signs anywhere within " + strconv.Itoa(BuildReach) + " tiles! Valley cap: " + strconv.Itoa(len(worldBlocks)) + "/" + strconv.Itoa(MaxValleyBlocks) + " (" + strconv.Itoa(MaxOwnValleyBlocks) + " per villager). Breaking refunds 100%.\n\n")
	sb.WriteString("| Block | Cost | Properties |\n|---|---|---|\n")
	var bNames []string
	for _, b := range blockSpecs {
		bNames = append(bNames, b.Name)
		props := "walkable"
		if b.Bridge {
			props = "walkable, bridge over water"
		} else if b.Solid && b.Light {
			props = "solid, glows at night"
		} else if b.Light {
			props = "walkable, glows at night"
		} else if b.Solid {
			props = "solid wall/obstacle"
		}
		sb.WriteString("| `" + b.Name + "` | " + b.Cost.String() + " | " + props + " |\n")
	}
	sb.WriteString("\n<gno-form exec=\"PlaceBlock\">\n" + selectBlock("kind", bNames, 6) + "  <gno-input name=\"x\" type=\"number\" placeholder=\"x\" />\n  <gno-input name=\"y\" type=\"number\" placeholder=\"y\" />\n</gno-form>\n")
	sb.WriteString("\n<gno-form exec=\"PlaceSign\">\n  <gno-input name=\"text\" type=\"text\" placeholder=\"Welcome to my cabin!\" />\n  <gno-input name=\"x\" type=\"number\" placeholder=\"x\" />\n  <gno-input name=\"y\" type=\"number\" placeholder=\"y\" />\n</gno-form>\n")
	sb.WriteString("\n<gno-form exec=\"BreakBlock\">\n  <gno-input name=\"x\" type=\"number\" placeholder=\"x\" />\n  <gno-input name=\"y\" type=\"number\" placeholder=\"y\" />\n</gno-form>\n")
	return sb.String()
}

func findNearbyNode(x0, y0, targetTerrain int, now time.Time) (int, int, bool) {
	for r := 1; r <= GatherReach; r++ {
		for dy := -r; dy <= r; dy++ {
			for dx := -r; dx <= r; dx++ {
				if abs(dx) != r && abs(dy) != r {
					continue
				}
				x, y := x0+dx, y0+dy
				if !inWorld(x, y) || terrainAt(x, y) != targetTerrain {
					continue
				}
				if targetTerrain == TForest && treeStage(x, y, now) == 2 {
					return x, y, true
				}
				if targetTerrain == TMountain && !rockMined(x, y, now) {
					return x, y, true
				}
			}
		}
	}
	return 0, 0, false
}

func renderCraft() string {
	var sb strings.Builder
	sb.WriteString("# ⚒️ Hearthstead Workshop & Forge\n\n" + navBar())
	sb.WriteString("Turn raw **Wood**, **Stone**, and **Iron** (mined from mountains via `Mine` or `Quarrying`) into building parts and **4-tier functional tools**. Crafted parts count for **2× material value & +50% bonus reputation** on construction sites (`DeliverPart`), and upgrade Houses into **Stone Manors**!\n\n")

	sb.WriteString("### 🧱 Building & Tool Parts (`Craft`)\n\n")
	sb.WriteString("| Part | Recipe (per batch) | Building Credit |\n|---|---|---|\n")
	sb.WriteString("| 🪵 **Planks** | 3 Wood → **2 Planks** | 1 Plank = 3 Wood (+50% rep) |\n")
	sb.WriteString("| 🧱 **Bricks** | 3 Stone → **2 Bricks** | 1 Brick = 3 Stone (+50% rep) |\n")
	sb.WriteString("| 🔩 **Nails** | 2 Iron + 1 Wood → **4 Nails** | 1 Nail = 2 Stone/Wood (+50% rep) |\n\n")

	sb.WriteString("### 🪓 4-Tier Functional Tools (`CraftTool`)\n\n")
	sb.WriteString("Upgrading a tool boosts its matching jobs/gathering AND changes your tool blade colour on the live map!\n\n")
	sb.WriteString("| Tier | Boost | Recipe |\n|---|---|---|\n")
	sb.WriteString("| 1. **Wooden** | +20% | 4 Planks + 5 HEARTH |\n")
	sb.WriteString("| 2. **Stone** | +45% | 4 Planks + 6 Bricks + 15 HEARTH |\n")
	sb.WriteString("| 3. **Iron** | +75% | 4 Planks + 6 Nails + 35 HEARTH |\n")
	sb.WriteString("| 4. **Golden** | +110% | 8 Nails + 90 HEARTH (Mason 200 rep) |\n\n")
	sb.WriteString("**Quick upgrade:** [🪓 Axe](" + action("CraftTool", "tool", "axe") + ") · [⛏️ Pickaxe](" + action("CraftTool", "tool", "pickaxe") + ") · [🌾 Hoe](" + action("CraftTool", "tool", "hoe") + ") · [🎣 Rod](" + action("CraftTool", "tool", "rod") + ")\n\n")

	sb.WriteString("<gno-columns>\n\n#### 🧱 Craft Parts\n\n")
	sb.WriteString("<gno-form exec=\"Craft\">\n" + selectBlock("part", partNames[:], 0) + "  <gno-input name=\"batches\" type=\"number\" placeholder=\"Batches (e.g. 2)\" />\n</gno-form>\n\n")
	sb.WriteString("<gno-columns-sep />\n\n#### 🪓 Upgrade a Tool\n\n")
	sb.WriteString("<gno-form exec=\"CraftTool\">\n" + selectBlock("tool", funcToolNames[:], 0) + "</gno-form>\n\n")
	sb.WriteString("</gno-columns>\n\n")

	sb.WriteString("<gno-columns>\n\n### 🏗️ Deliver Crafted Parts to a Site\n\n<gno-form exec=\"DeliverPart\">\n  <gno-input name=\"site\" type=\"number\" placeholder=\"Site #\" />\n" + selectBlock("part", partNames[:], 0) + "  <gno-input name=\"qty\" type=\"number\" placeholder=\"Quantity\" />\n</gno-form>\n\n")
	sb.WriteString("<gno-columns-sep />\n\n### 🏰 Upgrade a House to a Stone Manor\n\nCosts **6 Planks + 6 Bricks + 4 Nails + 20 HEARTH** → adds **+4 extra population**, **+60 rep**, and a grand Stone Manor on the map!\n\n<gno-form exec=\"UpgradeHouse\">\n  <gno-input name=\"buildingID\" type=\"number\" placeholder=\"House Building ID\" />\n</gno-form>\n\n</gno-columns>\n")
	return sb.String()
}

func renderBank() string {
	var sb strings.Builder
	sb.WriteString("# 🪙 HEARTH Coin Bank & Growth Upgrades\n\n" + navBar())
	sb.WriteString("**HEARTH** (`" + TokenName() + "`) is Hearthstead's native pure-Gno utility token (GRC20-compatible `BalanceOf`, `TotalSupply`, `Transfer`).\n\n")

	sb.WriteString("<gno-columns>\n\n### 🚰 GNOT → HEARTH\n\n")
	sb.WriteString("1. Connect **Adena Wallet** in the top bar.\n")
	sb.WriteString("2. " + gnotHowTo() + ".\n")
	sb.WriteString("3. Convert GNOT into HEARTH at **1 GNOT = 50 🪙 HEARTH** (`20,000 ugnot` per HEARTH):\n\n")
	sb.WriteString("[🪙 Convert GNOT → HEARTH (`BuyToken`)](" + action("BuyToken") + ")\n\n")
	sb.WriteString("| Metric | Value |\n|---|---|\n")
	sb.WriteString("| Token | `" + TokenName() + "` (`" + TokenSymbol() + "`) |\n")
	sb.WriteString("| Total Supply | **" + i64(TotalSupply()) + " HEARTH** |\n")
	sb.WriteString("| Town Treasury | **" + i64(TreasuryHearth()) + " HEARTH** |\n")
	sb.WriteString("| GNOT Vault | **" + i64(VaultUgnot()) + " ugnot** |\n\n")

	sb.WriteString("<gno-columns-sep />\n\n### 📈 Spend HEARTH to Grow\n\n")
	sb.WriteString("All upgrade fees flow straight into the **Town Treasury** to fund community festivals!\n\n")
	sb.WriteString("- **🌱 Expand Farm (+2 crop plots, up to 10):** 30 → 60 HEARTH · [ExpandFarm](" + action("ExpandFarm") + ")\n")
	sb.WriteString("- **⚡ Upgrade Daily Energy (+1 action/day, up to 6):** 40 → 80 HEARTH · [UpgradeEnergy](" + action("UpgradeEnergy") + ")\n")
	sb.WriteString("- **✨ Fertilize Crop (-60% grow time, +35% yield):** " + i64(FertilizeCost) + " HEARTH:\n\n")
	sb.WriteString("<gno-form exec=\"Fertilize\">\n  <gno-input name=\"x\" type=\"number\" placeholder=\"Crop x\" />\n  <gno-input name=\"y\" type=\"number\" placeholder=\"Crop y\" />\n</gno-form>\n\n")
	sb.WriteString("#### 🔁 Transfer HEARTH (by Gno address)\n\n<gno-form exec=\"Transfer\">\n  <gno-input name=\"to\" type=\"text\" placeholder=\"g1... recipient address\" />\n  <gno-input name=\"amount\" type=\"number\" placeholder=\"HEARTH amount\" />\n</gno-form>\n\n</gno-columns>\n")
	return sb.String()
}

func renderFarm(now time.Time) string {
	var sb strings.Builder
	sb.WriteString("# 🌾 Hearthstead Farms\n\n" + navBar())
	sb.WriteString("The island grows with its people. **ClaimLand** (send 1 GNOT) and the next " + itoa(CellSize) + "x" + itoa(CellSize) + " cell of land rises out of the sea as yours. " + itoa(len(parcels)) + " villagers have land so far. Your camp stands in the middle: sleep there and keep your chest.\n\n")
	sb.WriteString("1. [🏕️ GoHome](" + action("GoHome") + ") takes you back to your camp; **Visit** takes you to a friend's.\n")
	sb.WriteString("2. **BuyPlot** lays a plot of soil on grass. Your first plot costs " + i64(plotCosts[0]) + " 🪙, then " + i64(plotCosts[1]) + ", " + i64(plotCosts[2]) + ", " + i64(plotCosts[3]) + "... up to " + itoa(BasePlots) + " plots (" + itoa(BasePlots+2*MaxExtraPlots) + " with ExpandFarm).\n")
	sb.WriteString("3. **Plant** seeds on your plots, **Water** them (40% faster, +1 crop) and **Harvest** into your depot.\n")
	sb.WriteString("4. At the depot, **Sell** produce for gold or **Cook** it into food. **UpgradeDepot** stores more.\n")
	sb.WriteString("5. **OpenChest** once a day at your camp for a gift. Open it on consecutive days for a streak: every day gives more, and day " + itoa(ChestStreakCycle) + " is a big one.\n")
	sb.WriteString("6. **Visit** a friend's land to water their crops: +" + i64(NeighborWaterGold) + " 🪙 and +" + i64(NeighborWaterRep) + " rep, up to " + itoa(MaxNeighborWaters) + " a day.\n\n")
	sb.WriteString("| Crop | Seed | Grows | Harvest | Cook | Sell |\n|---|---|---|---|---|---|\n")
	for _, c := range crops {
		sb.WriteString("| " + c.Emoji + " **" + capFirst(c.Name) + "** | " + i64(c.SeedCost) + " " + resEmoji[c.SeedRes] + " | " + dur(c.GrowTime) + " | " + i64(c.Units) + " | " + i64(c.FoodValue) + " 🌾 each | " + i64(c.GoldValue) + " 🪙 each |\n")
	}
	sb.WriteString("\nDepot sizes: ")
	for l := 1; l <= MaxDepotLevel; l++ {
		sb.WriteString("level " + itoa(l) + " holds " + i64(depotCap[l]))
		if l > 1 {
			sb.WriteString(" (" + depotUpgrade[l].String() + ")")
		}
		if l < MaxDepotLevel {
			sb.WriteString(" · ")
		}
	}
	cropNames := make([]string, len(crops))
	for i, c := range crops {
		cropNames[i] = c.Name
	}
	sb.WriteString("\n\n<gno-columns>\n\n### 🌱 Plant\n\n<gno-form exec=\"Plant\">\n" + selectBlock("crop", cropNames, 0) + "  <gno-input name=\"x\" type=\"number\" placeholder=\"x\" />\n  <gno-input name=\"y\" type=\"number\" placeholder=\"y\" />\n</gno-form>\n\n")
	sb.WriteString("### 🟫 Buy a plot\n\n<gno-form exec=\"BuyPlot\">\n  <gno-input name=\"x\" type=\"number\" placeholder=\"x\" />\n  <gno-input name=\"y\" type=\"number\" placeholder=\"y\" />\n</gno-form>\n\n")
	sb.WriteString("<gno-columns-sep />\n\n### 🧺 Harvest, chest & depot\n\n[🧺 Harvest All](" + action("HarvestAll") + ") · [🎁 Open Daily Chest](" + action("OpenChest") + ") · [📦 Upgrade Depot](" + action("UpgradeDepot") + ")\n\n")
	sb.WriteString("<gno-form exec=\"Sell\">\n" + selectBlock("crop", cropNames, 0) + "  <gno-input name=\"qty\" type=\"number\" placeholder=\"Sell qty\" />\n</gno-form>\n\n")
	sb.WriteString("<gno-form exec=\"Cook\">\n" + selectBlock("crop", cropNames, 0) + "  <gno-input name=\"qty\" type=\"number\" placeholder=\"Cook qty\" />\n</gno-form>\n\n")
	sb.WriteString("<gno-form exec=\"Visit\">\n  <gno-input name=\"name\" type=\"text\" placeholder=\"Visit a villager\" />\n</gno-form>\n\n</gno-columns>\n\n")
	sb.WriteString("**" + strconv.Itoa(len(islands)) + " farms settled, " + strconv.Itoa(growingCrops()) + " crops growing.**\n")
	return sb.String()
}

func renderChat(now time.Time) string {
	var sb strings.Builder
	sb.WriteString("# 💬 Hearthstead Town Square & Mail\n\n" + navBar())
	if townMotto != "" {
		sb.WriteString("> **Town Motto:** *\"" + townMotto + "\"*\n\n")
	}
	sb.WriteString("Speak in the Town Square to pop an **animated pixel speech bubble** above your villager on the map for 30 minutes, or send direct mail to any villager.\n\n")

	sb.WriteString("<gno-columns>\n\n### 🗣️ Speak in Town Square\n\n")
	sb.WriteString("**Quick greetings:** [👋 Hello!](" + action("Say", "message", "Hello%20everyone!") + ") · [🏗️ Help build!](" + action("Say", "message", "Need%20help%20building%20here!") + ") · [💧 Watered!](" + action("Say", "message", "Watered%20the%20crops!") + ") · [🎉 Festival!](" + action("Say", "message", "Festival%20time!") + ")\n\n")
	sb.WriteString("<gno-form exec=\"Say\">\n  <gno-input name=\"message\" type=\"text\" placeholder=\"Write a message (1-120 chars)...\" />\n</gno-form>\n\n")
	sb.WriteString("<gno-columns-sep />\n\n### ✉️ Direct Mail (Whisper)\n\n<gno-form exec=\"Whisper\">\n  <gno-input name=\"toName\" type=\"text\" placeholder=\"Villager name\" />\n  <gno-input name=\"message\" type=\"text\" placeholder=\"Direct note (1-120 chars)...\" />\n</gno-form>\n\n")
	sb.WriteString("#### 📜 Pin Town Motto (Mason 200+ rep)\n\n<gno-form exec=\"SetMotto\">\n  <gno-input name=\"motto\" type=\"text\" placeholder=\"Town banner motto...\" />\n</gno-form>\n\n</gno-columns>\n\n")

	sb.WriteString("### 🪵 Recent Chatter (" + strconv.Itoa(len(townChat)) + ")\n\n")
	if len(townChat) == 0 {
		sb.WriteString("No messages yet. Break the ice!\n")
		return sb.String()
	}
	for i := len(townChat) - 1; i >= 0; i-- {
		cm := townChat[i]
		sb.WriteString("- **" + villagerLink(cm.From) + "** · *" + cm.At.UTC().Format("Jan 2 15:04") + "* — " + cm.Text + "\n")
	}
	return sb.String()
}

func renderWardrobe() string {
	var sb strings.Builder
	sb.WriteString("# 👗 Hearthstead Wardrobe\n\n" + navBar())
	sb.WriteString("Preview all seven hats, hairstyles, gloves and tools before saving your look. Premium items are purchased once and unlocked permanently; spent gold flows into the Town Treasury.\n\n")
	sb.WriteString(svgImage("Wardrobe showcase", wardrobeSVG()) + "\n\n")
	sb.WriteString("| # | Hat | Unlock |\n|---|---|---|\n")
	sb.WriteString("| 0 | None | Free |\n| 1 | Straw hat | Free |\n| 2 | Red cap | Free |\n| 3 | Green hood | Free |\n| 4 | Wizard hat | 50 🪙 |\n| 5 | Flower crown | Builder rank (50 rep) |\n| 6 | Golden crown | Elder rank (600 rep) + 200 🪙 |\n\n")
	sb.WriteString("**Gloves:** None (free) · Leather gloves (free) · Golden gloves (30 🪙).\n\n")
	sb.WriteString("### Change your look\n\n" + renderLookForm())
	return sb.String()
}

func renderTown(now time.Time) string {
	var sb strings.Builder
	sb.WriteString("# 🏛️ Hearthstead Town Hall\n\n" + navBar())
	sb.WriteString(statusLine(now))
	sb.WriteString("<gno-columns>\n\n")
	sb.WriteString("### 💰 Town Treasury\n\n")
	sb.WriteString("Held: **" + treasury.String() + "**\n\n")
	sb.WriteString("Funded by proposal fees, cosmetic purchases, and abandoned construction sites.\n\n")
	sb.WriteString("- **Builders (50+ rep)** can [🎉 Start a 24h Festival](" + action("StartFestival") + ") (" + i64(FestivalCost) + " 🪙 from treasury first).\n")
	sb.WriteString("- **Masons (200+ rep)** can call `TreasuryGrant(site)` to recycle treasury materials into open builds.\n")
	sb.WriteString("- Festivals hosted so far: **" + strconv.Itoa(festivalCount) + "**.\n\n")
	sb.WriteString("<gno-columns-sep />\n\n")
	sb.WriteString("### ⚖️ Market Pool\n\n")
	sb.WriteString("Reserves: **" + marketPool.String() + "**\n\n")
	sb.WriteString("Total swaps: **" + i64(marketSwaps) + "** · Status: ")
	if hasBuilt(Market) {
		sb.WriteString("**Open**\n\n")
	} else {
		sb.WriteString("Build a Market at Village level to open.\n\n")
	}
	sb.WriteString("### 🤖 Inter-Realm & AI API\n\n")
	sb.WriteString("- World JSON: [`api/world`](" + page("api/world") + ")\n")
	sb.WriteString("- Villager JSON: `api/v/<name>`\n")
	sb.WriteString("- Tile JSON: `api/tile/<x>/<y>`\n")
	sb.WriteString("- Embeddable SVGs: `RenderAvatarSVG(name)` & `RenderBadgeSVG(name)`\n\n")
	sb.WriteString("</gno-columns>\n\n")

	sb.WriteString("### 🏘️ Buildings Directory (" + strconv.Itoa(len(buildings)) + ")\n\n")
	if len(buildings) == 0 {
		sb.WriteString("No finished buildings yet. [Propose the first one](" + page("build") + ").\n")
		return sb.String()
	}
	sb.WriteString("| # | Building | Location | Finished | Top Builder |\n|---|---|---|---|---|\n")
	lim := minInt(len(buildings), 40)
	for i := len(buildings) - 1; i >= len(buildings)-lim; i-- {
		b := buildings[i]
		top := "Founders"
		if len(b.Top) > 0 {
			top = villagerLink(b.Top[0])
		}
		sb.WriteString("| [" + strconv.Itoa(b.ID) + "](" + page("b/"+strconv.Itoa(b.ID)) + ") | " + kinds[b.Kind].Name + " | [" + coordName(b.X, b.Y) + "](" + mapLink(b.X, b.Y) + ") | " + b.Built.UTC().Format("Jan 2") + " | " + top + " |\n")
	}
	return sb.String()
}

func capFirst(s string) string {
	if s == "" {
		return s
	}
	b := []byte(s)
	if 'a' <= b[0] && b[0] <= 'z' {
		b[0] -= 'a' - 'A'
	}
	return string(b)
}

// renderTasks lists today's tasks for a villager, with claim links.
func renderTasks(v *Villager, now time.Time) string {
	var sb strings.Builder
	sb.WriteString("**📋 Today's tasks** (everyone gets the same three; finishing all three pays +" + i64(TaskBonusGold) + " gold more)\n\n")
	for i, t := range dailyTasks(dayOf(now)) {
		got := taskProgress(v, t.Kind, now)
		if got > t.Goal {
			got = t.Goal
		}
		line := "- " + t.Text + " (" + i64(got) + "/" + i64(t.Goal) + ") · +" + i64(t.Gold) + " gold, +" + i64(t.Rep) + " rep"
		switch {
		case taskClaimed(v, i, now):
			line += " · ✅ claimed"
		case got >= t.Goal:
			line += " · [ClaimTask](" + action("ClaimTask", "i", strconv.Itoa(i)) + ")"
		}
		sb.WriteString(line + "\n")
	}
	return sb.String() + "\n"
}

package onthehouse

import (
	"strconv"
	"strings"

	"gno.land/p/g18ruq54n3h3ph72dgj4dammhyqqktc96kxp7ywr/tabmath"
)

// basePath is this realm's gnoweb path; sub-pages hang off it with ":page".
const basePath = "/r/g18ruq54n3h3ph72dgj4dammhyqqktc96kxp7ywr/onthehouse"

// mdSafe escapes markdown control characters in user-supplied text
// (names, tab titles, board posts) before it is written into rendered
// output, so a patron cannot inject links, images, or formatting into
// the tavern's pages.
func mdSafe(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	for _, c := range []string{"`", "*", "_", "[", "]", "(", ")", "#", "<", ">", "|"} {
		s = strings.ReplaceAll(s, c, "\\" + c)
	}
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return s
}

// Render is the realm's web face on gnoweb. Pages:
//
//	""          tavern home: stats, tonight's menu, how to join in
//	"menu"      the menu with item indexes used by Order/ClaimDrink
//	"tabs"      all tabs with their totals
//	"tab/<id>"  one tab: members, orders, total, even-split quote
//	"board"     the notice board, newest last
//	"regulars"  the regulars board: rounds bought, spent, drinks claimed
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "menu":
		return renderMenu()
	case path == "tabs":
		return renderTabs()
	case strings.HasPrefix(path, "tab/"):
		return renderTab(strings.TrimPrefix(path, "tab/"))
	case path == "board":
		return renderBoard()
	case path == "regulars":
		return renderRegulars()
	default:
		return "# On The House\n\nNo such page. Back to the [tavern](" + basePath + ").\n"
	}
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# On The House\n\n")
	sb.WriteString("A tavern that lives on-chain. Regulars open tabs, order from the menu " +
		"with real testnet GNOT, buy rounds for the whole house, and claim drinks " +
		"on the house from the rounds pool. Pull up a stool.\n\n")
	sb.WriteString("## Tonight at the tavern\n\n")
	sb.WriteString("- Regulars registered: " + strconv.Itoa(len(patronOrder)) + "\n")
	sb.WriteString("- Tabs opened: " + strconv.Itoa(len(tabs)) + "\n")
	sb.WriteString("- Orders served: " + strconv.FormatInt(totalOrders, 10) + "\n")
	sb.WriteString("- Rounds bought: " + strconv.FormatInt(totalRounds, 10) + "\n")
	sb.WriteString("- House pool: " + tabmath.FormatUGNOT(housePool) + "\n\n")
	sb.WriteString(renderMenuList())
	sb.WriteString("\n## Wander the tavern\n\n")
	sb.WriteString("- [All tabs](" + basePath + ":tabs)\n")
	sb.WriteString("- [Notice board](" + basePath + ":board)\n")
	sb.WriteString("- [Regulars board](" + basePath + ":regulars)\n\n")
	sb.WriteString("## Join in (gnokey)\n\n")
	sb.WriteString("Every interaction is a real transaction against this realm:\n\n")
	sb.WriteString("1. `Register` with a name (3-20 characters) to become a regular.\n")
	sb.WriteString("2. `OpenTab` to start a tab, `JoinTab` to join one.\n")
	sb.WriteString("3. `Order` a menu item by index, sending its price in ugnot.\n")
	sb.WriteString("4. `BuyRound` (send at least " + tabmath.FormatUGNOT(roundMin) + ") to fill the house pool.\n")
	sb.WriteString("5. `ClaimDrink` to take a menu item on the house, paid from the pool.\n")
	sb.WriteString("6. `PostMessage` to leave a note on the board.\n")
	return sb.String()
}

func renderMenuList() string {
	var sb strings.Builder
	sb.WriteString("## Menu\n\n")
	sb.WriteString("| # | Item | Price |\n|---|------|-------|\n")
	for i, item := range menu {
		sb.WriteString("| " + strconv.Itoa(i) + " | " + item.Name + " | " +
			tabmath.FormatUGNOT(item.Price) + " |\n")
	}
	return sb.String()
}

func renderMenu() string {
	return "# Menu\n\n" + renderMenuList() +
		"\nOrder with `Order(tabID, itemIndex)`, sending the listed price in ugnot. " +
		"Overpayments are refunded in the same transaction.\n\n[Back to the tavern](" + basePath + ")\n"
}

func renderTabs() string {
	var sb strings.Builder
	sb.WriteString("# Tabs\n\n")
	if len(tabs) == 0 {
		sb.WriteString("No tabs yet. The tavern is quiet.\n")
	}
	for _, t := range tabs {
		status := "open"
		if !t.Open {
			status = "closed"
		}
		sb.WriteString("- [Tab #" + strconv.Itoa(t.ID) + ": " + mdSafe(t.Title) + "](" +
			basePath + ":tab/" + strconv.Itoa(t.ID) + ") — " + status + ", " +
			strconv.Itoa(len(t.Members)) + " regulars, total " +
			tabmath.FormatUGNOT(TabTotal(t.ID)) + "\n")
	}
	sb.WriteString("\n[Back to the tavern](" + basePath + ")\n")
	return sb.String()
}

func renderTab(idStr string) string {
	id, err := strconv.Atoi(idStr)
	if err != nil || id < 0 || id >= len(tabs) {
		return "# Tab\n\nNo such tab.\n\n[All tabs](" + basePath + ":tabs)\n"
	}
	t := tabs[id]
	var sb strings.Builder
	sb.WriteString("# Tab #" + strconv.Itoa(t.ID) + ": " + mdSafe(t.Title) + "\n\n")
	if t.Open {
		sb.WriteString("Status: open\n\n")
	} else {
		sb.WriteString("Status: closed\n\n")
	}
	sb.WriteString("## At this tab\n\n")
	for _, m := range t.Members {
		sb.WriteString("- " + mdSafe(patrons[m].Name) + "\n")
	}
	sb.WriteString("\n## Orders\n\n")
	if len(t.Orders) == 0 {
		sb.WriteString("Nothing ordered yet.\n")
	}
	for _, o := range t.Orders {
		sb.WriteString("- " + mdSafe(patrons[o.Patron].Name) + " — " + menu[o.ItemIdx].Name +
			" (" + tabmath.FormatUGNOT(o.Price) + ", block " + strconv.FormatInt(o.Height, 10) + ")\n")
	}
	total := TabTotal(id)
	sb.WriteString("\nTotal: " + tabmath.FormatUGNOT(total) + "\n")
	if len(t.Members) > 1 && total > 0 {
		shares := tabmath.SplitEqual(total, len(t.Members))
		sb.WriteString("\nSplit evenly, that would be " + tabmath.FormatUGNOT(shares[0]) +
			" each (first share shown; shares differ by at most 0.000001 GNOT). " +
			"Orders here are pay-as-you-order, so the tab is always settled.\n")
	}
	sb.WriteString("\n[All tabs](" + basePath + ":tabs) · [Back to the tavern](" + basePath + ")\n")
	return sb.String()
}

func renderBoard() string {
	var sb strings.Builder
	sb.WriteString("# Notice board\n\n")
	if len(board) == 0 {
		sb.WriteString("The board is empty. Be the first to pin a note with `PostMessage`.\n")
	}
	start := 0
	if len(board) > 20 {
		start = len(board) - 20
		sb.WriteString("Latest 20 notes:\n\n")
	}
	for _, p := range board[start:] {
		sb.WriteString("- **" + mdSafe(p.AuthorName) + "** (block " + strconv.FormatInt(p.Height, 10) + "): " + mdSafe(p.Text) + "\n")
	}
	sb.WriteString("\n[Back to the tavern](" + basePath + ")\n")
	return sb.String()
}

func renderRegulars() string {
	var sb strings.Builder
	sb.WriteString("# Regulars\n\n")
	if len(patronOrder) == 0 {
		sb.WriteString("No regulars yet. Register and take a stool.\n")
		return sb.String()
	}
	// Rank by rounds bought (desc), then by total spent (desc):
	// simple insertion sort over the registration-ordered list.
	ranked := make([]address, len(patronOrder))
	copy(ranked, patronOrder)
	for i := 1; i < len(ranked); i++ {
		for j := i; j > 0 && moreRegular(patrons[ranked[j]], patrons[ranked[j-1]]); j-- {
			ranked[j], ranked[j-1] = ranked[j-1], ranked[j]
		}
	}
	sb.WriteString("| Regular | Rounds bought | Spent | Drinks on the house |\n")
	sb.WriteString("|---------|---------------|-------|---------------------|\n")
	for _, a := range ranked {
		p := patrons[a]
		sb.WriteString("| " + mdSafe(p.Name) + " | " + strconv.FormatInt(p.Rounds, 10) + " | " +
			tabmath.FormatUGNOT(p.Spent) + " | " + strconv.FormatInt(p.Claims, 10) + " |\n")
	}
	sb.WriteString("\n[Back to the tavern](" + basePath + ")\n")
	return sb.String()
}

// moreRegular reports whether a outranks b on the regulars board.
func moreRegular(a, b *Patron) bool {
	if a.Rounds != b.Rounds {
		return a.Rounds > b.Rounds
	}
	return a.Spent > b.Spent
}

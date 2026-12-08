package orchard

import (
	"chain/runtime"
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/g1kveflkr3w27s26v2ej700lvaka6qqnw8dhzk4a/growth"
)

const (
	perPage     = 10 // trees on a page of the orchard
	homeOffers  = 5  // offers shown on the front page
	originLabel = "planted by the realm"
)

func link(text, rel string) string { return "[" + text + "](" + RealmPath + ":" + rel + ")" }

// named is a link to a tree: its variety name and its number, since many trees share a name.
func named(t *tree) string {
	return link(t.name, "tree/"+itoa(t.id)) + " (tree " + itoa(t.id) + ")"
}

func short(a address) string {
	s := a.String()
	if len(s) > 14 {
		return s[:8] + "..." + s[len(s)-4:]
	}
	return s
}

func who(a address) string { return "`" + short(a) + "`" }

func by(t *tree) string {
	if t.founder {
		return originLabel
	}
	return "by " + who(t.owner)
}

func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return itoa(n) + " " + many
}

// pageOf reads the page number of a path part, 1 for none.
func pageOf(s string) (int, bool) {
	n, err := strconv.Atoi(s)
	return n, err == nil && n >= 1
}

func treeOf(s string) *tree {
	id, err := strconv.Atoi(s)
	if err != nil || !trees.Has(key(id)) {
		return nil
	}
	return get(id)
}

// Render serves the pages gnoweb shows: the orchard, the table of cuttings left
// for strangers, one tree, and the variety a tree belongs to.
func Render(path string) string {
	if path == "" {
		return home(1)
	}
	if path == "table" {
		return tablePage(1)
	}
	if rest, ok := strings.CutPrefix(path, "page/"); ok {
		if n, ok := pageOf(rest); ok {
			return home(n)
		}
	}
	if rest, ok := strings.CutPrefix(path, "table/"); ok {
		if n, ok := pageOf(rest); ok {
			return tablePage(n)
		}
	}
	if rest, ok := strings.CutPrefix(path, "tree/"); ok {
		if t := treeOf(rest); t != nil {
			return treePage(t)
		}
	}
	if rest, ok := strings.CutPrefix(path, "variety/"); ok {
		id, num, paged := strings.Cut(rest, "/")
		n, good := 1, true
		if paged {
			n, good = pageOf(num)
		}
		if t := treeOf(id); t != nil && good {
			return varietyPage(get(t.variety), n)
		}
	}
	return "# Not found\n\nThere is no such page. " + link("Back to the orchard", "") + "\n"
}

// pages is how many pages of size hold total entries, at least one.
func pages(total, size int) int {
	if total <= 0 {
		return 1
	}
	return (total + size - 1) / size
}

// turner writes the links between pages; prefix is the route a page number follows.
func turner(b *strings.Builder, n, last int, prefix, back, on string) {
	if last <= 1 {
		return
	}
	b.WriteString("\nPage " + itoa(n) + " of " + itoa(last) + ".")
	if n > 1 {
		b.WriteString(" " + link(back, prefix+itoa(n-1)))
	}
	if n < last {
		b.WriteString(" " + link(on, prefix+itoa(n+1)))
	}
	b.WriteString("\n")
}

func offerLine(o *offer) string {
	return "- Offer " + itoa(o.id) + ": " + named(get(o.tree)) + ", left " + by(get(o.tree)) + " with the wish: " + wishWords[o.wish] +
		". Starts at generation " + itoa(o.gen) + ".\n"
}

func home(n int) string {
	height := runtime.ChainHeight()
	total := trees.Size()
	last := pages(total, perPage)
	if n > last {
		n = last
	}
	var b strings.Builder
	b.WriteString("# Budwood\n\n")
	b.WriteString("Leave something that keeps growing: a cutting you leave grows on in other hands, and the chain remembers every one. ")
	b.WriteString("A tree grows as blocks pass. This realm takes no coins and has no administrator.\n\n")
	b.WriteString(plural(total, "tree", "trees") + " in the orchard, " + itoa(founders) + " of them founder trees planted by the realm to take cuttings from. Block " + i64(height) + ".\n\n")
	b.WriteString("## On the table\n\n")
	if table.Size() == 0 {
		b.WriteString("No cutting is waiting for a stranger.\n")
	} else {
		newestOnTable(0, homeOffers, func(o *offer) { b.WriteString(offerLine(o)) })
		b.WriteString("\n" + link("The whole table", "table") + ": " + plural(table.Size(), "cutting", "cuttings") + ".\n")
	}
	b.WriteString("\n## Trees, newest first\n\n")
	trees.ReverseIterateByOffset((n-1)*perPage, perPage, func(_ string, v any) bool {
		t := v.(*tree)
		age, _ := growth.AgeAt(height - t.plantedAt)
		b.WriteString("- " + named(t) + ", " + howOf(t) + ", " + by(t) + ", born at block " + i64(t.born) + ", generation " + itoa(age) + " of " + itoa(growth.MaxAge) + ", " + plural(len(t.live()), "limb", "limbs") + " grafted\n")
		return false
	})
	turner(&b, n, last, "page/", "Newer", "Older")
	b.WriteString("\n## Calls\n\n")
	b.WriteString("`Plant(name, habit, blossom, leaf)`, `Take(donor, branch)`, `Offer(tree, branch, to, wish)`, `Accept(offer)`, `Withdraw(offer)`, `Graft(tree, stock, donor, donorBranch)` and `Prune(tree)`.\n\n")
	b.WriteString("The wishes:")
	for i := 1; i < len(wishWords); i++ {
		if i > 1 {
			b.WriteString(",")
		}
		b.WriteString(" " + itoa(i) + " " + wishWords[i])
	}
	b.WriteString(". The source of this realm and of the growth rules is readable on chain.\n")
	return b.String()
}

func tablePage(n int) string {
	last := pages(table.Size(), MaxPage)
	if n > last {
		n = last
	}
	var b strings.Builder
	b.WriteString("# The table\n\n")
	b.WriteString("Cuttings left for a stranger, newest first. An address may accept from the table while its accepts from it are fewer than one plus the cuttings of its own that others have accepted: take one, leave one.\n\n")
	if table.Size() == 0 {
		b.WriteString("No cutting is waiting.\n")
	}
	newestOnTable((n-1)*MaxPage, MaxPage, func(o *offer) { b.WriteString(offerLine(o)) })
	turner(&b, n, last, "table/", "Newer", "Older")
	b.WriteString("\n" + link("Back to the orchard", "") + "\n")
	return b.String()
}

// origin says where a tree's wood came from.
func origin(t *tree) string {
	switch howOf(t) {
	case "founder":
		return "A founder tree: planted by the realm at block " + i64(t.born) + ", already grown, so there are branches to take cuttings from. Nobody can change it."
	case "seedling":
		return "A seedling raised by " + who(t.owner) + " at block " + i64(t.born) + ": the first tree of its variety."
	case "cut":
		return "Kept by " + who(t.owner) + ". Born at block " + i64(t.born) + ", cut from branch " + itoa(t.branch) + " of " + named(get(t.parent)) + "."
	}
	return "Kept by " + who(t.owner) + ". Born at block " + i64(t.born) + " from branch " + itoa(t.branch) + " of " + named(get(t.parent)) +
		", left by " + who(t.giver) + " with the wish: " + wishWords[t.wish] + "."
}

// writeHands names the hands a tree's wood came through, newest first.
func writeHands(b *strings.Builder, t *tree) {
	b.WriteString("\n## Hands before this tree\n\n")
	list, more := chainOf(t)
	if len(list) == 1 {
		b.WriteString("None: the wood starts here.\n")
		return
	}
	for i := 1; i < len(list); i++ {
		p, c := list[i], list[i-1]
		if c.wish != 0 {
			b.WriteString(itoa(i) + ". A gift from " + named(p) + ", " + by(p) + ", at block " + i64(c.born) + ", with the wish: " + wishWords[c.wish] + ".\n")
		} else {
			b.WriteString(itoa(i) + ". A cut from " + named(p) + ", " + by(p) + ", at block " + i64(c.born) + ".\n")
		}
	}
	if more {
		b.WriteString("\nThe wood goes further back.\n")
	}
}

// writeLine sums up what has grown from a tree.
func writeLine(b *strings.Builder, t *tree) {
	b.WriteString("\n## Its line\n\n")
	list, more := lineOf(t)
	if len(list) == 0 {
		b.WriteString("No tree has grown from this one by a cut or a gift yet.\n")
		return
	}
	far := deepest(t, list)
	if more {
		b.WriteString("At least " + plural(len(list), "tree has", "trees have") + " grown from this one by a cut or a gift, the farthest at least " + plural(far, "hand", "hands") + " away.\n")
		return
	}
	b.WriteString(plural(len(list), "tree has", "trees have") + " grown from this one by a cut or a gift, the farthest " + plural(far, "hand", "hands") + " away.\n")
}

func treePage(t *tree) string {
	height := runtime.ChainHeight()
	age, elong := growth.AgeAt(height - t.plantedAt)
	svg := growth.PictureSVG(growth.Grow(growthTree(t, height)))
	var b strings.Builder
	b.WriteString("# " + t.name + "\n\n")
	b.WriteString("![" + t.name + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")\n\n")
	b.WriteString(origin(t) + "\n\n")
	b.WriteString("Tree " + itoa(t.id) + " of " + link("the variety "+get(t.variety).name, "variety/"+itoa(t.variety)) + ". ")
	b.WriteString("Generation " + itoa(age) + " of " + itoa(growth.MaxAge) + " (" + itoa(elong/10) + " percent of its length). ")
	b.WriteString("Habit " + habitNames[t.habit] + ", blossom " + blossomNames[t.blossom] + ", leaf " + leafNames[t.leaf] + ". Block " + i64(height) + ".\n")
	writeHands(&b, t)
	writeLine(&b, t)
	if t.offer != 0 {
		o := getOffer(t.offer)
		b.WriteString("\n## A cutting set aside\n\n")
		whom := "on the table for a stranger"
		if o.to != "" {
			whom = "for " + who(o.to)
		}
		b.WriteString("Offer " + itoa(o.id) + ": branch " + itoa(o.branch) + ", " + whom + ", with the wish: " + wishWords[o.wish] + ". It starts at generation " + itoa(o.gen) + ".\n")
	}
	b.WriteString("\n## Cuttings grafted on this tree\n\n")
	live := t.live()
	if len(live) == 0 {
		b.WriteString("None now.\n")
	}
	for i, g := range live {
		d := get(g.from)
		b.WriteString(itoa(i+1) + ". A " + blossomNames[g.blossom] + " cutting from " + named(d) + ", its branch " + itoa(g.branch) +
			", bound on branch " + itoa(g.at) + " of this tree in generation " + itoa(g.bound) + " at block " + i64(g.height) + ".\n")
	}
	if gone := len(t.grafts) - len(live); gone > 0 {
		b.WriteString("\n" + plural(gone, "pruned cutting stays", "pruned cuttings stay") + " on record.\n")
	}
	b.WriteString("\n## Where this tree's wood went as limbs\n\n")
	n, more := carriers(t.id, MaxSpread, func(c *tree) {
		b.WriteString("- " + named(c) + ", " + by(c) + ", " + plural(limbsFrom(c, t.id), "limb", "limbs") + " from it\n")
	})
	if n == 0 {
		b.WriteString("No tree carries a cutting grafted from this one now.\n")
	}
	if more {
		b.WriteString("\nOther trees carry one too.\n")
	}
	b.WriteString("\n" + link("Back to the orchard", "") + "\n")
	return b.String()
}

// varietyPage is the journey of a line of wood: the trees that carry it, in order.
func varietyPage(root *tree, n int) string {
	v := getVariety(root.id)
	last := pages(v.steps, MaxPage)
	if n > last {
		n = last
	}
	var b strings.Builder
	b.WriteString("# The variety " + root.name + "\n\n")
	if root.founder {
		b.WriteString("A founder variety: it starts at " + named(root) + ", planted by the realm.\n\n")
	} else {
		b.WriteString("Raised by " + who(root.owner) + " at block " + i64(root.born) + ": " + named(root) + " is its first.\n\n")
	}
	b.WriteString(plural(v.trees, "tree", "trees") + ", " + plural(v.keepers, "keeper", "keepers") + ", " + plural(v.deepest, "hand", "hands") + " deep, " + plural(v.limbs, "limb", "limbs") + " on trees now.\n")
	if !root.founder && v.keepers == 1 {
		b.WriteString("\nOnly its breeder keeps it: be its second keeper.\n")
	}
	if v.keepers == 0 {
		b.WriteString("\nNobody keeps a tree of it yet: be its first keeper.\n")
	}
	b.WriteString("\n## Its journey\n\n")
	i := (n - 1) * MaxPage
	journey(root.id, i, MaxPage, func(t *tree, g *graft) {
		i++
		b.WriteString(itoa(i) + ". ")
		if g != nil {
			b.WriteString("Graft: a limb on " + named(t) + ", " + by(t) + ", from branch " + itoa(g.branch) + " of tree " + link(itoa(g.from), "tree/"+itoa(g.from)) + ", block " + i64(g.height))
			if g.pruned != 0 {
				b.WriteString(", pruned at block " + i64(g.pruned))
			}
			b.WriteString(".\n")
			return
		}
		from := ""
		if t.parent != 0 {
			from = ", from branch " + itoa(t.branch) + " of tree " + link(itoa(t.parent), "tree/"+itoa(t.parent))
		}
		wish := ""
		if t.wish != 0 {
			wish = ", with the wish: " + wishWords[t.wish]
		}
		b.WriteString(capital(howOf(t)) + ": " + named(t) + ", " + by(t) + from + ", block " + i64(t.born) + wish + ".\n")
	})
	turner(&b, n, last, "variety/"+itoa(root.id)+"/", "Earlier", "Later")
	b.WriteString("\n" + link("Back to the orchard", "") + "\n")
	return b.String()
}

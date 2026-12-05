package dungnome

// Halaman gnoweb (task 4.1–4.4). gnoweb memanggil Render(path) dengan bagian
// URL setelah ":", misalnya ".../dungnome:floor/f1" → path = "floor/f1".
// Semua teks yang berasal dari URL disanitasi sebelum ditampilkan (AC-VIEW-4).

import (
	"sort"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Jaringan yang dipakai di perintah contoh pada halaman.
const (
	chainID   = "onyx-1"
	remoteRPC = "https://rpc.onyx.testnets.gno.land:443"
	fence     = "```"
)

func Render(path string) string {
	path, _, _ = strings.Cut(path, "?")
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "":
		return renderHome()
	case parts[0] == "floor" && len(parts) == 2:
		return renderFloor(parts[1])
	case parts[0] == "hero" && len(parts) == 2:
		return renderHero(parts[1])
	case path == "hall":
		return renderHall()
	case path == "help":
		return renderHelp()
	}
	return renderNotFound(path)
}

// webPath: "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome" → "/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome" (untuk link gnoweb).
func webPath() string { return strings.TrimPrefix(realmPath, "gno.land") }

func link(sub string) string { return webPath() + ":" + sub }

func shortAddr(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "…" + a[len(a)-4:]
}

func heroLink(a string) string { return "[" + shortAddr(a) + "](" + link("hero/"+a) + ")" }

// ---------------- Beranda (AC-VIEW-1) ----------------

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Dungnome\n\n")
	b.WriteString("<gno-columns>\n")
	b.WriteString(heroImage(5) + "\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### Every floor is a realm you deploy.\n\n")
	b.WriteString("A dungeon that teaches Gno. Each floor asks you to **deploy your own realm** that implements an interface. ")
	b.WriteString("Dungnome calls your code on-chain with inputs you can't predict, and records your XP forever.\n\n")
	b.WriteString("<gno-button href=\"" + link("floor/f1") + "\" label=\"Enter floor 1\" />\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("## The tower\n\n")
	b.WriteString("| | Floor | You will learn | Reward |\n|---|---|---|---|\n")
	for i := len(floors) - 1; i >= 0; i-- { // lantai teratas di atas
		f := floors[i]
		b.WriteString("| " + badgeImage(f) + " | [" + strings.ToUpper(f.ID) + " · " + f.Title + "](" + link("floor/"+f.ID) + ")" +
			" · ⚔ " + strconv.Itoa(f.Clears) + " | " + f.Concept + " | " + strconv.Itoa(f.XP) + "&nbsp;XP |\n")
	}
	b.WriteString("\n**" + strconv.Itoa(heroes.Size()) + "** heroes · **" + strconv.Itoa(totalClears) + "** floors cleared")
	if paused {
		b.WriteString(" · ⚠️ the dungeon is closed for maintenance")
	}
	b.WriteString("\n\n[🏆 Hall of Fame](" + link("hall") + ") · [📜 How to play](" + link("help") + ")\n")
	return b.String()
}

// ---------------- Halaman lantai (AC-VIEW-2) ----------------

func renderFloor(id string) string {
	var f *Floor
	for _, x := range floors {
		if x.ID == id {
			f = x
		}
	}
	if f == nil {
		return renderNotFound("floor/" + id)
	}
	t := texts[f.Index]
	var b strings.Builder
	b.WriteString("# " + badgeImage(f) + " " + strings.ToUpper(f.ID) + " · " + f.Title + "\n\n")
	b.WriteString("> [!NOTE] Lore\n> " + t.Lore + "\n\n")
	b.WriteString("**Concept:** " + f.Concept + " · **Reward:** " + strconv.Itoa(f.XP) + " XP (+" + strconv.Itoa(firstBloodXP) + " for first blood)")
	if f.Index > 0 {
		b.WriteString(" · **Requires:** " + strings.ToUpper(floors[f.Index-1].ID))
	}
	b.WriteString("\n\n" + t.Lesson + "\n\n")

	b.WriteString("## Your quest\n\nImplement this interface (Gno interfaces are structural: no import needed):\n\n")
	b.WriteString(fence + "go\n" + t.Iface + "\n" + fence + "\n\n")

	b.WriteString("## Starter realm\n\n")
	b.WriteString(fence + "go\n" + starterCode(f) + "\n" + fence + "\n\n")
	b.WriteString("> [!TIP] Hint\n> " + t.Hint + "\n\n")

	b.WriteString("## Deploy & submit\n\n")
	b.WriteString("1. Test locally: `gno test .`\n")
	b.WriteString("2. Deploy under **your own address** (other namespaces are rejected):\n\n")
	b.WriteString(fence + "sh\ngnokey maketx addpkg -pkgpath \"gno.land/r/<your-address>/dungeon/" + f.ID + "\" -pkgdir . \\\n")
	b.WriteString("  -gas-fee 1000000ugnot -gas-wanted 30000000 -chainid " + chainID + " -remote " + remoteRPC + " <key>\n" + fence + "\n\n")
	b.WriteString("3. Call `Submit` on **your** realm, signed by the same address:\n\n")
	b.WriteString(fence + "sh\ngnokey maketx call -pkgpath \"gno.land/r/<your-address>/dungeon/" + f.ID + "\" -func Submit \\\n")
	b.WriteString("  -gas-fee 1000000ugnot -gas-wanted 30000000 -chainid " + chainID + " -remote " + remoteRPC + " <key>\n" + fence + "\n\n")

	b.WriteString("## Conquerors\n\n")
	if f.FirstBlood != "" {
		b.WriteString("🩸 First blood: " + heroLink(f.FirstBlood) + "\n\n")
	}
	if len(f.Recent) == 0 {
		b.WriteString("*Nobody has cleared this floor yet. Be the first.*\n\n")
	} else {
		for _, a := range f.Recent {
			b.WriteString("- " + heroLink(a) + "\n")
		}
		b.WriteString("\n")
	}

	nav := "[← tower](" + link("") + ")"
	if f.Index+1 < len(floors) {
		next := floors[f.Index+1]
		nav += " · [next: " + strings.ToUpper(next.ID) + " →](" + link("floor/"+next.ID) + ")"
	}
	b.WriteString(nav + "\n")
	return b.String()
}

// ---------------- Halaman hero (AC-VIEW-3, AC-VIEW-4) ----------------

func renderHero(raw string) string {
	if !address(raw).IsValid() {
		return "# Unknown hero\n\n" + sanitize.InlineText(raw) + " is not a valid address.\n\n[← tower](" + link("") + ")\n"
	}
	h := heroOrNil(raw)
	xp := 0
	if h != nil {
		xp = h.XP
	}
	lvl := levelFor(xp)

	var b strings.Builder
	b.WriteString("# Hero " + shortAddr(raw) + "\n\n")
	b.WriteString("<gno-columns>\n")
	b.WriteString(heroImage(lvl) + "\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### Level " + strconv.Itoa(lvl) + " · " + levelNames[lvl-1] + "\n\n")
	b.WriteString("`" + xpBar(xp) + "` " + strconv.Itoa(xp) + " XP")
	if lvl < len(levelThresholds) {
		b.WriteString(" / " + strconv.Itoa(levelThresholds[lvl]) + " for next level")
	}
	b.WriteString("\n\n`" + raw + "`\n")
	b.WriteString("</gno-columns>\n\n")

	if h == nil {
		b.WriteString("*This hero has not entered the dungeon yet.* [Start at floor 1](" + link("floor/f1") + ")\n")
		return b.String()
	}

	b.WriteString("## Badges\n\n| | Floor | Cleared at block |\n|---|---|---|\n")
	for _, f := range floors {
		if v := h.cleared.Get(f.ID); v != nil {
			b.WriteString("| " + badgeImage(f) + " | " + f.Title + " | " + strconv.FormatInt(v.(int64), 10) + " |\n")
		} else {
			b.WriteString("| " + lockImage() + " | " + f.Title + " | – |\n")
		}
	}
	if h.FirstBloods > 0 {
		b.WriteString("\n🩸 First blood on **" + strconv.Itoa(h.FirstBloods) + "** floor(s).\n")
	}
	b.WriteString("\n[← tower](" + link("") + ") · [🏆 Hall of Fame](" + link("hall") + ")\n")
	return b.String()
}

// xpBar: 10 kotak menuju level berikutnya.
func xpBar(xp int) string {
	lvl := levelFor(xp)
	if lvl >= len(levelThresholds) {
		return "██████████"
	}
	lo, hi := levelThresholds[lvl-1], levelThresholds[lvl]
	filled := (xp - lo) * 10 / (hi - lo)
	return strings.Repeat("█", filled) + strings.Repeat("░", 10-filled)
}

// ---------------- Hall of Fame (AC-VIEW-5) ----------------

const hallSize = 50

// heroList: urut XP menurun; seri → yang lebih dulu bermain di atas.
// (Gno belum punya sort.Slice, jadi pakai sort.Interface.)
type heroList []*Hero

func (l heroList) Len() int      { return len(l) }
func (l heroList) Swap(i, j int) { l[i], l[j] = l[j], l[i] }
func (l heroList) Less(i, j int) bool {
	if l[i].XP != l[j].XP {
		return l[i].XP > l[j].XP
	}
	return l[i].FirstSeen < l[j].FirstSeen
}

func renderHall() string {
	list := make([]*Hero, 0, heroes.Size())
	heroes.Iterate("", "", func(_ string, v any) bool {
		list = append(list, v.(*Hero))
		return false
	})
	sort.Sort(heroList(list))

	var b strings.Builder
	b.WriteString("# 🏆 Hall of Fame\n\n")
	if len(list) == 0 {
		b.WriteString("*The hall is empty. Clear a floor to carve your name here.*\n\n")
	} else {
		b.WriteString("| # | Hero | Level | XP | Floors |\n|---|---|---|---|---|\n")
		for i, h := range list {
			if i == hallSize {
				break
			}
			lvl := levelFor(h.XP)
			b.WriteString("| " + strconv.Itoa(i+1) + " | " + heroLink(h.Addr) + " | " + strconv.Itoa(lvl) + " · " +
				levelNames[lvl-1] + " | " + strconv.Itoa(h.XP) + " | " + strconv.Itoa(h.cleared.Size()) + "/" + strconv.Itoa(len(floors)) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## 🩸 First blood\n\n")
	for _, f := range floors {
		who := "*unclaimed*"
		if f.FirstBlood != "" {
			who = heroLink(f.FirstBlood)
		}
		b.WriteString("- " + strings.ToUpper(f.ID) + " · " + f.Title + ": " + who + "\n")
	}
	b.WriteString("\n[← tower](" + link("") + ")\n")
	return b.String()
}

// ---------------- Bantuan ----------------

func renderHelp() string {
	return "# 📜 How to play\n\n" +
		"1. **Get a wallet & test tokens.** Install `gnokey` (or Adena), create a key, and fund it at the faucet (network `" + chainID + "`).\n" +
		"2. **Pick a floor.** Read its quest and copy the starter realm.\n" +
		"3. **Write & test.** Fill in the TODOs and run `gno test .` locally.\n" +
		"4. **Deploy** to `gno.land/r/<your-address>/...`, your personal namespace. Dungnome rejects realms in someone else's namespace.\n" +
		"5. **Submit.** Call `Submit` on your realm with the same address. Dungnome runs your code with fresh inputs and awards XP.\n\n" +
		"> [!INFO] Why can't I just fake it?\n" +
		"> Inputs come from `sha256(block height | your address | floor)`, so hardcoded answers fail. " +
		"Your progress can only be written by Dungnome after your own deployed code passes, and anyone can verify it on-chain.\n\n" +
		"Other realms can read your progress with `Cleared(addr, floor)`, `Level(addr)` and `XP(addr)`.\n\n" +
		"[← tower](" + link("") + ")\n"
}

// ---------------- 404 (AC-VIEW-6) ----------------

func renderNotFound(path string) string {
	return "# Lost in the dungeon\n\nThere is no room called " + sanitize.InlineText(path) + ".\n\n[← back to the tower](" + link("") + ")\n"
}

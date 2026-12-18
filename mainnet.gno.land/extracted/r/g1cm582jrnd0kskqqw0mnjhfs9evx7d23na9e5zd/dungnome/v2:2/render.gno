package dungnome

// gnoweb pages. gnoweb calls Render(path) with the part of the URL after ":",
// e.g. ".../dungnome/v2:floor/f1" → path = "floor/f1". Any text that comes
// from the URL is sanitized before it is shown.

import (
	"strconv"
	"strings"

	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Network used in the example commands on the pages.
const (
	chainID   = "onyx-1"
	remoteRPC = "https://rpc.onyx.testnets.gno.land:443"
	fence     = "```"
)

var actNames = map[int]string{
	1: "Act I · The Workshop",
	2: "Act II · The Inner Halls",
	3: "Act III · The Deep",
}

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
	case parts[0] == "rune" && len(parts) == 2:
		return renderRune(parts[1])
	case path == "hall":
		return renderHall()
	case path == "familiar":
		return renderFamiliar()
	case path == "help":
		return renderHelp()
	}
	return renderNotFound(path)
}

// webPath: "gno.land/r/<ns>/dungnome/v2" → "/r/<ns>/dungnome/v2" (gnoweb link).
func webPath() string { return strings.TrimPrefix(realmPath, "gno.land") }

func link(sub string) string { return webPath() + ":" + sub }

func shortAddr(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "…" + a[len(a)-4:]
}

func heroLink(a string) string { return "[" + shortAddr(a) + "](" + link("hero/"+a) + ")" }

func actName(act int) string {
	if n, ok := actNames[act]; ok {
		return n
	}
	return "Act " + strconv.Itoa(act)
}

func callCmd(pkg, fn string, args ...string) string {
	cmd := "gnokey maketx call -pkgpath \"" + pkg + "\" -func " + fn
	for _, a := range args {
		cmd += " -args \"" + a + "\""
	}
	return fence + "sh\n" + cmd + " \\\n  -gas-fee 1000000ugnot -gas-wanted 30000000 -chainid " + chainID + " -remote " + remoteRPC + " <key>\n" + fence + "\n\n"
}

// ---------------- Home: the tower ----------------

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Dungnome\n\n")
	b.WriteString("<gno-columns>\n")
	b.WriteString(heroImage(5) + "\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### Learn to build on Gno, one floor at a time.\n\n")
	b.WriteString("Start with the builder's tools, then **deploy your own realms** that this dungeon tests on-chain with inputs you cannot predict. ")
	b.WriteString("Every clear is recorded forever.\n\n")
	b.WriteString("<gno-button href=\"" + link("floor/o1") + "\" label=\"Enter the tower\" />\n")
	b.WriteString("</gno-columns>\n\n")

	act := 0
	for _, f := range tower {
		if f.info.Act != act {
			act = f.info.Act
			b.WriteString("\n## " + actName(act) + "\n\n| | Floor | You will learn | Reward |\n|---|---|---|---|\n")
		}
		b.WriteString("| " + badgeImage(f) + " | [" + strings.ToUpper(f.info.ID) + " · " + f.info.Title + "](" + link("floor/"+f.info.ID) + ")" +
			" · ⚔ " + strconv.Itoa(f.Clears) + " | " + f.info.Concept + " | " + strconv.Itoa(f.info.XP) + "&nbsp;XP |\n")
	}
	b.WriteString("\n## ✨ Secret room · The Familiar's Den\n\nBuild with an AI agent over MCP and bind it to your hero. [Enter the den](" + link("familiar") + ")\n\n")

	b.WriteString("**" + strconv.Itoa(heroes.Size()) + "** heroes · **" + strconv.Itoa(totalClears) + "** floors cleared")
	if paused {
		b.WriteString(" · ⚠️ the dungeon is closed for maintenance")
	}
	b.WriteString("\n\n[🏆 Hall of Fame](" + link("hall") + ") · [📜 How to play](" + link("help") + ")\n")
	return b.String()
}

// ---------------- Floor page ----------------

func renderFloor(id string) string {
	f := floorOrNil(id)
	if f == nil {
		return renderNotFound("floor/" + id)
	}
	var b strings.Builder
	b.WriteString("# " + badgeImage(f) + " " + strings.ToUpper(f.info.ID) + " · " + f.info.Title + "\n\n")
	b.WriteString("*" + actName(f.info.Act) + "*\n\n")
	b.WriteString("> [!NOTE] Lore\n> " + f.info.Lore + "\n\n")
	b.WriteString("**Concept:** " + f.info.Concept + " · **Reward:** " + strconv.Itoa(f.info.XP) + " XP")
	if !f.quiz {
		b.WriteString(" (+" + strconv.Itoa(firstBloodXP) + " for first blood)")
	}
	if req := requiredFloor(f); req != nil {
		b.WriteString(" · **Requires:** " + strings.ToUpper(req.info.ID))
	}
	b.WriteString("\n\n" + f.info.Lesson + "\n\n")

	if f.quiz {
		writeQuizQuest(&b, f)
	} else {
		writeCodeQuest(&b, f)
	}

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
	if next := nextFloor(f); next != nil {
		nav += " · [next: " + strings.ToUpper(next.info.ID) + " →](" + link("floor/"+next.info.ID) + ")"
	}
	b.WriteString(nav + "\n")
	return b.String()
}

func writeQuizQuest(b *strings.Builder, f *floor) {
	b.WriteString("## Your proof\n\n")
	switch f.info.ID {
	case "o1":
		b.WriteString("Call `Enter` directly from your wallet. It creates your hero and clears this floor.\n\n")
		b.WriteString(callCmd(realmPath, "Enter"))
	case "o2":
		b.WriteString("Your rune is carved on a page that only exists for your address: open `" + link("rune/<your-address>") + "` in gnoweb, with your own `g1...` address. Answer with the phrase you find there.\n\n")
		b.WriteString(callCmd(realmPath, "Answer", "o2", "<your-rune>"))
	case "o3":
		b.WriteString("Find the block height of your `Enter` transaction in a block explorer, then answer with that number.\n\n")
		b.WriteString(callCmd(realmPath, "Answer", "o3", "<block-height>"))
	case "o4":
		b.WriteString("Save this as `forge_test.gno`, put in your **forge number** (it is on your hero card) and run `gno test -v .`:\n\n")
		b.WriteString(fence + "go\n" + f.info.Starter + "\n" + fence + "\n\n")
		b.WriteString(callCmd(realmPath, "Answer", "o4", "<logged-number>"))
	}
	b.WriteString("> [!TIP] Hint\n> " + f.info.Hint + "\n\n")
}

func writeCodeQuest(b *strings.Builder, f *floor) {
	b.WriteString("## Your quest\n\n")
	switch f.info.Format {
	case floorkit.FormatFix:
		b.WriteString("This realm has a bug. Find it and fix it, then submit.\n\n")
	case floorkit.FormatProject:
		b.WriteString("A guided project: build it step by step, then submit the whole thing. The trial tells you which step still fails.\n\n")
		for i, s := range f.info.Steps {
			b.WriteString("### Step " + strconv.Itoa(i+1) + " · " + s.Title + "\n\n" + s.Lesson + "\n\n")
			if s.Hint != "" {
				b.WriteString("> [!TIP] Hint\n> " + s.Hint + "\n\n")
			}
		}
	default:
		b.WriteString("Fill in the `TODO` lines, then submit.\n\n")
	}
	if f.info.Iface != "" {
		b.WriteString("Your solution implements **" + f.info.Interface + "** (Gno interfaces are structural: no import needed):\n\n")
		b.WriteString(fence + "go\n" + f.info.Iface + "\n" + fence + "\n\n")
	}
	b.WriteString("### Starter realm\n\n" + fence + "go\n" + starterCode(f) + "\n" + fence + "\n\n")
	if f.info.Hint != "" {
		b.WriteString("> [!TIP] Hint\n> " + f.info.Hint + "\n\n")
	}
	b.WriteString("### Deploy & submit\n\n")
	b.WriteString("1. Test locally: `gno test .`\n")
	b.WriteString("2. Deploy under **your own address** (other namespaces are rejected):\n\n")
	b.WriteString(fence + "sh\ngnokey maketx addpkg -pkgpath \"gno.land/r/<your-address>/dungeon/" + f.info.ID + "\" -pkgdir . \\\n")
	b.WriteString("  -gas-fee 1000000ugnot -gas-wanted 30000000 -chainid " + chainID + " -remote " + remoteRPC + " <key>\n" + fence + "\n\n")
	b.WriteString("3. Call `Submit` on **your** realm, signed by the same address:\n\n")
	b.WriteString(callCmd("gno.land/r/<your-address>/dungeon/"+f.info.ID, "Submit"))
	b.WriteString("*Tested by the floor pack* `" + f.pack + "`\n\n")
}

// ---------------- Hero page ----------------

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
	if h != nil && h.Familiar != "" {
		b.WriteString(familiarImage() + "\n")
	}
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### Level " + strconv.Itoa(lvl) + " · " + levelNames[lvl-1] + "\n\n")
	b.WriteString("`" + xpBar(xp) + "` " + strconv.Itoa(xp) + " XP")
	if lvl < len(levelThresholds) {
		b.WriteString(" / " + strconv.Itoa(levelThresholds[lvl]) + " for next level")
	}
	b.WriteString("\n\n`" + raw + "`\n\n")
	b.WriteString("🔥 Forge number: **" + strconv.Itoa(forgeNumber(raw)) + "**\n")
	b.WriteString("</gno-columns>\n\n")

	if h == nil {
		b.WriteString("*This hero has not entered the dungeon yet.* [Start at the camp](" + link("floor/o1") + ")\n")
		return b.String()
	}
	if h.Familiar != "" {
		b.WriteString("✨ Familiar: `" + h.Familiar + "`\n\n")
	}

	b.WriteString("## Badges\n\n| | Floor | Cleared |\n|---|---|---|\n")
	for _, f := range tower {
		name := "[" + strings.ToUpper(f.info.ID) + " · " + f.info.Title + "](" + link("floor/"+f.info.ID) + ")"
		if v := h.cleared.Get(f.info.ID); v != nil {
			b.WriteString("| " + badgeImage(f) + " | " + name + " | at block #" + strconv.FormatInt(v.(int64), 10) + " |\n")
		} else {
			b.WriteString("| " + lockImage() + " | " + name + " | not yet |\n")
		}
	}
	if h.FirstBloods > 0 {
		b.WriteString("\n🩸 First blood on **" + strconv.Itoa(h.FirstBloods) + "** floor(s).\n")
	}
	writeCertificates(&b, raw)
	b.WriteString("\n[← tower](" + link("") + ") · [🏆 Hall of Fame](" + link("hall") + ")\n")
	return b.String()
}

// xpBar draws 10 cells toward the next level.
func xpBar(xp int) string {
	lvl := levelFor(xp)
	if lvl >= len(levelThresholds) {
		return "██████████"
	}
	lo, hi := levelThresholds[lvl-1], levelThresholds[lvl]
	filled := (xp - lo) * 10 / (hi - lo)
	return strings.Repeat("█", filled) + strings.Repeat("░", 10-filled)
}

// ---------------- Rune page (proof for O2) ----------------

func renderRune(raw string) string {
	if !address(raw).IsValid() {
		return "# No rune here\n\n" + sanitize.InlineText(raw) + " is not a valid address. Use your own `g1...` address.\n\n[← tower](" + link("") + ")\n"
	}
	return "# The rune of " + shortAddr(raw) + "\n\n" +
		"Carved into the lookout wall, under your address:\n\n" +
		"## `" + runeWord(raw) + "`\n\n" +
		"Answer floor **O2** with this phrase, from the wallet `" + raw + "`.\n\n" +
		"[← O2 · The Lookout Tower](" + link("floor/o2") + ")\n"
}

// ---------------- Hall of Fame ----------------

func renderHall() string {
	list := rankedHeroes()
	var b strings.Builder
	b.WriteString("# 🏆 Hall of Fame\n\n")
	if len(list) == 0 {
		b.WriteString("*The hall is empty. Enter the tower to carve your name here.*\n\n")
	} else {
		b.WriteString("| # | Hero | Level | XP | Floors |\n|---|---|---|---|---|\n")
		for i, h := range list {
			if i == hallSize {
				break
			}
			lvl := levelFor(h.XP)
			name := heroLink(h.Addr)
			if h.Familiar != "" {
				name += " ✨"
			}
			b.WriteString("| " + strconv.Itoa(i+1) + " | " + name + " | " + strconv.Itoa(lvl) + " · " + levelNames[lvl-1] +
				" | " + strconv.Itoa(h.XP) + " | " + strconv.Itoa(h.cleared.Size()) + "/" + strconv.Itoa(len(tower)) + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("## 🩸 First blood\n\n")
	for _, f := range tower {
		if f.quiz {
			continue
		}
		who := "*unclaimed*"
		if f.FirstBlood != "" {
			who = heroLink(f.FirstBlood)
		}
		b.WriteString("- " + strings.ToUpper(f.info.ID) + " · " + f.info.Title + ": " + who + "\n")
	}
	b.WriteString("\n[← tower](" + link("") + ")\n")
	return b.String()
}

// ---------------- The Familiar's Den (MCP bonus room) ----------------

func renderFamiliar() string {
	return "# ✨ The Familiar's Den\n\n" +
		familiarImage() + "\n\n" +
		"An AI agent can build on Gno for you through **MCP** (Model Context Protocol). gnomcp gives an agent tools to read realms, deploy packages and call functions, " +
		"signing with **its own key**. Never hand an agent your seed phrase: give it a separate key with a small balance, or a session with a spending limit.\n\n" +
		"## Bind your familiar\n\n" +
		"1. Install gnomcp and add it to your MCP client:\n\n" +
		fence + "sh\ngo install github.com/gnoverse/gno-mcp/cmd/gnomcp@latest\n" + fence + "\n\n" +
		"2. Ask the agent to create its own key and fund it from the testnet faucet.\n" +
		"3. Ask the agent to call `BindFamiliar` with **your hero address**:\n\n" +
		"> Call BindFamiliar on " + realmPath + " with my address g1...\n\n" +
		"4. Accept it from **your** wallet with the agent's address:\n\n" +
		callCmd(realmPath, "AcceptFamiliar", "<agent-address>") +
		"Two different keys signed, so the link is proven on-chain. Your familiar appears on your hero card, and you earn " + strconv.Itoa(familiarXP) + " bonus XP the first time.\n\n" +
		"[← tower](" + link("") + ")\n"
}

// ---------------- Help ----------------

func renderHelp() string {
	return "# 📜 How to play\n\n" +
		"1. **Act I · The Workshop.** Get a wallet and test tokens (network `" + chainID + "`), call `Enter`, then prove you can use gnoweb, a block explorer and the local toolchain.\n" +
		"2. **Acts II and III.** Each coding floor gives you a starter realm. Fill in the TODOs (or fix the bug), test it with `gno test .`, " +
		"deploy it to `gno.land/r/<your-address>/...` and call `Submit` on it with the same address.\n" +
		"3. **Climb.** Every floor needs the one before it. Clears give XP, levels and badges; the first hero to clear a coding floor gets first blood.\n\n" +
		"> [!INFO] Why can't I just fake it?\n" +
		"> Coding floors test your deployed code with inputs from `sha256(block height | your address | floor)`, so hard-coded answers fail. " +
		"Quiz proofs are different for every address. Progress is only written after the checks pass, and anyone can verify it on-chain.\n\n" +
		"Other realms can read your progress with `Cleared(addr, floor)`, `Level(addr)`, `XP(addr)` and `FamiliarOf(addr)`.\n\n" +
		"[← tower](" + link("") + ")\n"
}

// ---------------- 404 ----------------

func renderNotFound(path string) string {
	return "# Lost in the dungeon\n\nThere is no room called " + sanitize.InlineText(path) + ".\n\n[← back to the tower](" + link("") + ")\n"
}

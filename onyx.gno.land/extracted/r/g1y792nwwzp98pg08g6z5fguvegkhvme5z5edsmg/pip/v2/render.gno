package pip

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

// Render is the gnoweb game UI for the realm. It IS the game: every
// pet renders with its SVG gnome art, stat bars, mood and age, and
// the page links to the $help call forms for Feed / Play / Rest /
// AdoptAbandoned, so the whole game is playable from the browser
// with no separate frontend.
//
// Routes:
//
//	""            — all pets + leaderboard
//	"pet/<id>"    — one pet, big art, full stats
//	"leaderboard" — happiest and most-cared pets
func Render(path string) string {
	if path == "leaderboard" {
		return renderLeaderboard()
	}
	if strings.HasPrefix(path, "pet/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "pet/"))
		if err != nil {
			return "# Pip\n\nUnknown pet."
		}
		v := pets.Get(strconv.FormatInt(int64(id), 10))
		if v == nil {
			return "# Pip\n\nUnknown pet."
		}
		return renderPetDetail(view(v.(*Pet)), "../pip$help")
	}
	if path != "" {
		return "# Pip\n\nUnknown page. Try the pet list, `pet/<id>`, or `leaderboard`."
	}
	out := "# Pip — your pocket gnome on Gno\n\n"
	out += "Hatch a little gnome. Block time makes him hungry, bored and tired — "
	out += "feed him, play with him, let him rest. If you go quiet too long, "
	out += "he gets lonely, becomes abandoned, and any stranger can adopt him. "
	out += "No servers, no backend — just a realm and a gnome who misses you.\n\n"
	if nextPet == 0 {
		out += "No pets yet. Adopt one with `AdoptPet(name)` — give your gnome a name (max 24 characters).\n\n"
		out += "## How it works\n\n"
		out += "1. `AdoptPet(name)` — hatch your gnome. One live pet per address, and it's free.\n"
		out += "2. `Feed(petID)` / `Play(petID)` / `Rest(petID)` — each restores 20 points, once a minute.\n"
		out += "3. Every stat drops 1 point per 10 minutes of chain time. Check the bars before he gets lonely.\n"
		out += "4. Baby → Grown (a day old, 10 cares) → Elder (a week old, 50 cares).\n"
		out += "5. Any stat at 0 and no care for over 24 hours: abandoned. The owner can revive him by caring; "
		out += "any stranger can call `AdoptAbandoned(petID)` and he is theirs.\n"
		return out
	}
	out += "## All pets\n\n"
	for i := int64(1); i <= nextPet; i++ {
		v := pets.Get(strconv.FormatInt(i, 10))
		if v == nil {
			continue
		}
		p := view(v.(*Pet))
		out += renderPetCard(p, "pip$help")
	}
	out += "\n"
	out += renderLeaderboard()
	return out
}

// renderPetCard is the compact pet listing used on the home page.
func renderPetCard(p Pet, helpPrefix string) string {
	out := ufmt.Sprintf("### %s — %s\n\n", p.Name, p.Stage())
	out += gnomeArt(p.Stage())
	out += "\n\n"
	out += ufmt.Sprintf("- Status: **%s**\n", p.Status())
	out += ufmt.Sprintf("- Age: %s — cared for %d times\n", formatAge(time.Now().Sub(p.BornAt)), p.CareCount)
	if p.Streak > 0 {
		out += ufmt.Sprintf("- Care streak: 🔥 %d days\n", p.Streak)
	}
	out += ufmt.Sprintf("- Owner: %s\n", truncAddr(p.Owner))
	out += textBar("Hunger", p.Hunger)
	out += textBar("Happiness", p.Happiness)
	out += textBar("Energy", p.Energy)
	out += "\n"
	out += ufmt.Sprintf("[See %s up close](pip:pet/%d) · ", p.Name, p.ID)
	if p.Abandoned {
		out += ufmt.Sprintf("[Adopt %s](%s&func=AdoptAbandoned&petID=%d)\n\n", p.Name, helpPrefix, p.ID)
	} else {
		out += ufmt.Sprintf("[Feed](%s&func=Feed&petID=%d) · [Play](%s&func=Play&petID=%d) · [Rest](%s&func=Rest&petID=%d)\n\n",
			helpPrefix, p.ID, helpPrefix, p.ID, helpPrefix, p.ID)
	}
	return out
}

// renderPetDetail is the full pet page.
func renderPetDetail(p Pet, helpPrefix string) string {
	out := ufmt.Sprintf("# %s — %s\n\n", p.Name, p.Stage())
	out += hatArt(p.Hat)
	out += "\n"
	out += gnomeArt(p.Stage())
	out += "\n\n"
	out += ufmt.Sprintf("- Status: **%s**\n", p.Status())
	out += ufmt.Sprintf("- Age: %s (hatched %s)\n", formatAge(time.Now().Sub(p.BornAt)), p.BornAt.Format(time.RFC3339))
	out += ufmt.Sprintf("- Cared for: %d times\n", p.CareCount)
	if p.Streak > 0 {
		out += ufmt.Sprintf("- Care streak: 🔥 %d days\n", p.Streak)
	} else {
		out += "- Care streak: no streak yet — care for him today!\n"
	}
	out += ufmt.Sprintf("- Owner: %s\n", truncAddr(p.Owner))
	out += ufmt.Sprintf("- Last care: %s\n", p.LastUpdate.Format(time.RFC3339))
	out += textBar("Hunger", p.Hunger)
	out += textBar("Happiness", p.Happiness)
	out += textBar("Energy", p.Energy)
	out += "\n"
	if p.Abandoned {
		out += ufmt.Sprintf("%s has been alone too long. [Adopt %s](%s&func=AdoptAbandoned&petID=%d) — or, if you are the owner, care for him to bring him back.\n\n",
			p.Name, p.Name, helpPrefix, p.ID)
	} else {
		out += "Care for him — each action restores 20 points, once a minute:\n\n"
		out += ufmt.Sprintf("- [Feed %s](%s&func=Feed&petID=%d)\n", p.Name, helpPrefix, p.ID)
		out += ufmt.Sprintf("- [Play with %s](%s&func=Play&petID=%d)\n", p.Name, helpPrefix, p.ID)
		out += ufmt.Sprintf("- [Let %s rest](%s&func=Rest&petID=%d)\n", p.Name, helpPrefix, p.ID)
	}
	out += "\n## Pip's diary\n\n"
	for _, e := range diaryList(&p) {
		out += "- " + e + "\n"
	}
	out += "\n[← All pets](../pip) · [Leaderboard](../pip:leaderboard)\n"
	return out
}

// renderLeaderboard lists the happiest and most-cared pets.
func renderLeaderboard() string {
	out := "## Leaderboard\n\n"
	if nextPet == 0 {
		out += "No pets yet — the leaderboard is waiting for its first gnome.\n"
		return out
	}
	// Happiest: highest Happiness, then most cares.
	bestHappy := int64(-1)
	bestHappyID := int64(-1)
	bestCare := int64(-1)
	bestCareID := int64(-1)
	bestStreak := int64(0)
	bestStreakID := int64(-1)
	for i := int64(1); i <= nextPet; i++ {
		v := pets.Get(strconv.FormatInt(i, 10))
		if v == nil {
			continue
		}
		p := view(v.(*Pet))
		if p.Happiness > bestHappy {
			bestHappy = p.Happiness
			bestHappyID = p.ID
		}
		if p.CareCount > bestCare {
			bestCare = p.CareCount
			bestCareID = p.ID
		}
		if p.Streak > bestStreak {
			bestStreak = p.Streak
			bestStreakID = p.ID
		}
	}
	if bestHappyID > 0 {
		v := pets.Get(strconv.FormatInt(bestHappyID, 10))
		p := view(v.(*Pet))
		out += ufmt.Sprintf("- Happiest: **%s** (%s) — Happiness %d\n", p.Name, p.Stage(), p.Happiness)
	}
	if bestCareID > 0 {
		v := pets.Get(strconv.FormatInt(bestCareID, 10))
		p := view(v.(*Pet))
		out += ufmt.Sprintf("- Most cared for: **%s** (%s) — %d cares\n", p.Name, p.Stage(), p.CareCount)
	}
	if bestStreakID > 0 {
		v := pets.Get(strconv.FormatInt(bestStreakID, 10))
		p := view(v.(*Pet))
		out += ufmt.Sprintf("- Longest streak: **%s** (%s) — 🔥 %d days\n", p.Name, p.Stage(), p.Streak)
	}
	out += "\n[See the leaderboard](pip:leaderboard)\n"
	return out
}

// gnomeArt draws the gnome as text art in a code block. Same art
// language on every stage — a triangle hat, a round face, a beard —
// only the details grow up: Baby is small and round with a tiny hat;
// Grown gets a beard and a bigger hat; Elder gets a long beard and a
// walking stick.
//
// NOTE: this is text art on purpose. The first version used inline
// SVG, but gnoweb's markdown sanitizer strips raw HTML/SVG from
// realm output ("<!-- raw HTML omitted -->"), so the SVG never
// rendered — only its text nodes survived. Text art renders
// everywhere gnoweb does.
var hatPalette = [8]string{"⬜", "⬛", "🟥", "🟧", "🟨", "🟩", "🟦", "🟪"}

func hatArt(hat [64]uint8) string {
	out := ""
	for y := 0; y < HatSize; y++ {
		for x := 0; x < HatSize; x++ {
			c := hat[y*HatSize+x]
			if int(c) >= len(hatPalette) {
				c = 0
			}
			out += hatPalette[c]
		}
		out += "\n"
	}
	return out
}

func gnomeArt(stage string) string {
	var art string
	switch stage {
	case "Grown":
		art = "   /\\\n" +
			"  /  \\\n" +
			" /____\\\n" +
			"( o  o )\n" +
			" |  ~  |\n" +
			" |||||||\n" +
			"(_______)"
	case "Elder":
		art = "    /\\\n" +
			"   /  \\\n" +
			"  /____\\\n" +
			" ( o  o )\n" +
			"  |  ~  |\n" +
			"  |||||   |\n" +
			"  |||||   |\n" +
			"  |||||   |\n" +
			" (_____)  |"
	default: // Baby
		art = "  /\\\n" +
			" /__\\\n" +
			"( o o )\n" +
			" \\ ~ /\n" +
			"( ___ )"
	}
	return "```\n" + art + "\n```"
}

// textBar renders one stat as a Unicode block bar with its number:
// Hunger: ████████████████░░░░ 80
func textBar(label string, value int64) string {
	filled := int(value / 5)
	if filled > 20 {
		filled = 20
	}
	if filled < 0 {
		filled = 0
	}
	return ufmt.Sprintf("%s: %s%s %d\n", label,
		strings.Repeat("█", filled), strings.Repeat("░", 20-filled), value)
}

// formatAge renders a duration as "3h 12m" / "2d 4h".
func formatAge(d time.Duration) string {
	if d < 0 {
		return "just hatched"
	}
	days := int64(d.Hours()) / 24
	hours := int64(d.Hours()) % 24
	mins := int64(d.Minutes()) % 60
	if days > 0 {
		return ufmt.Sprintf("%dd %dh", days, hours)
	}
	if hours > 0 {
		return ufmt.Sprintf("%dh %dm", hours, mins)
	}
	return ufmt.Sprintf("%dm", mins)
}

// truncAddr shortens an address for display: g1pzw2mc…yfpw9e.
func truncAddr(a address) string {
	s := string(a)
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-6:]
}

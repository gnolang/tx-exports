package michihack

import (
	"strconv"
	"strings"
	"time"

	kit "gno.land/p/g1plfqzv45fsjy0dklunm8efmvr87afwtelg822v/michikit/v1"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render is the gnoweb version of the app:
//
//	""          all hackathons
//	"h/0"       one hackathon
//	"h/0/p/3"   one project and its feedback
//	"cat/7"     one cat
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 2 && parts[0] == "h":
		if h := findHack(parts[1]); h != nil {
			return h.render()
		}
	case len(parts) == 4 && parts[0] == "h" && parts[2] == "p":
		if h := findHack(parts[1]); h != nil {
			if n, err := strconv.Atoi(parts[3]); err == nil && h.projects.Has(pad(n)) {
				return h.renderProject(h.project(n))
			}
		}
	case len(parts) == 2 && parts[0] == "cat":
		if n, err := strconv.Atoi(parts[1]); err == nil && cats.Has(pad(n)) {
			return mustCat(n).render()
		}
	}
	return "# Nothing here\n\nThe cat probably knocked it off the table. [Back to all hackathons](" + home() + ")\n"
}

func findHack(s string) *hack {
	n, err := strconv.Atoi(s)
	if err != nil || !hacks.Has(pad(n)) {
		return nil
	}
	return mustHack(n)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Michi Hack\n\nHackathons that fund and judge themselves. Your alien cat is your ticket.\n\n")
	cats.ReverseIterateByOffset(0, 1, func(_ string, v any) bool {
		c := v.(*cat)
		b.WriteString("[![Cat " + itoa(c.id) + "](" + c.picture() + ")](" + home() + ":cat/" + itoa(c.id) + ") ")
		return false
	})
	b.WriteString("\n\n## Hackathons\n\n")
	if hacks.Size() == 0 {
		b.WriteString("Nobody has entered yet. Be the first with `Enter`.\n")
	}
	hacks.ReverseIterateByOffset(0, 20, func(_ string, v any) bool {
		h := v.(*hack)
		if !h.hidden {
			b.WriteString("- [" + sanitize.InlineText(h.title) + "](" + home() + ":h/" + itoa(h.id) + "): " +
				gnot(h.pot) + " in prizes, " + itoa(h.cats.Size()) + " cats, " + h.stage() + "\n")
		}
		return false
	})
	b.WriteString("\n## Calendar\n\n| | Starts | Entries close | Ends |\n|---|---|---|---|\n")
	for kind, f := range formats {
		starts, buildEnds, ends := upcoming(kind, time.Now().Unix())
		b.WriteString("| " + f.name + " | " + utc(starts) + " | " + utc(buildEnds) + " | " + utc(ends) + " |\n")
	}
	b.WriteString("\nAll times are UTC.\n\n## How it works\n\n" +
		"1. Buy a cat. Its price goes to the prize, and it costs a little more for each cat sold.\n" +
		"2. Submit a video of your project before entries close. The ticket isn't refunded if you don't.\n" +
		"3. Judge nine random projects per round: mark the notebook for all of them and vote for the three that should go on.\n" +
		"4. The best ten reach the final, where every cat has one vote: the champion. Ties at the cut or for first place go to a runoff.\n" +
		"5. The champion takes 70% and the other finalists share the rest. Judges who never missed a round get their deposit back.\n")
	return b.String()
}

func utc(at int64) string { return time.Unix(at, 0).UTC().Format("2 Jan 2006 15:04") }

func (h *hack) stage() string {
	left := func(end int64) string {
		s := end - time.Now().Unix()
		if s <= 0 {
			return "waiting to move on"
		}
		if s >= 2*86400 {
			return i64(s/86400) + " days left"
		}
		if s >= 2*3600 {
			return i64(s/3600) + " hours left"
		}
		return i64(s/60+1) + " minutes left"
	}
	switch h.status {
	case building:
		return "building, " + left(h.buildEnds)
	case judging:
		name := "round " + itoa(h.round)
		if h.final {
			name = "final"
		}
		if h.tie > 0 {
			name += ", runoff " + itoa(h.tie)
		}
		return name + ", " + left(h.roundEnd)
	case finished:
		return "finished"
	}
	return "cancelled, refunds open"
}

func (h *hack) render() string {
	if h.hidden {
		return "# Hidden by the house\n"
	}
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(h.title) + "\n\n" + sanitize.InlineText(h.about) + "\n\n" +
		"| Prize | Cats | Projects | Stage |\n|---|---|---|---|\n| " + gnot(h.pot) + " | " + itoa(h.cats.Size()) +
		" | " + itoa(h.projects.Size()) + " | " + h.stage() + " |\n\n")
	if h.status == building {
		b.WriteString("The next cat costs " + gnot(h.priceNow()) + " plus a " + gnot(h.deposit) + " deposit you get back for judging every round.\n\n")
	}
	if h.status == finished {
		p := h.project(h.champion)
		b.WriteString("## Champion\n\n![Champion](" + mustCat(p.catID).picture() + ")\n\n" + h.projectLink(p) +
			" won " + gnot(mustCat(p.catID).prize) + ".\n\n")
	}
	if h.sponsors.Size() > 0 {
		b.WriteString("## Sponsors\n\n")
		h.sponsors.IterateByOffset(0, 50, func(_ string, v any) bool {
			s := v.(*sponsor)
			b.WriteString("- " + sanitize.InlineText(s.shown()) + ", " + gnot(s.amount) + "\n")
			return false
		})
		b.WriteString("\n")
	}
	b.WriteString("## Projects\n\n")
	if h.projects.Size() == 0 {
		b.WriteString("No projects yet. Be the first to submit one.\n")
	}
	h.projects.IterateByOffset(0, 100, func(_ string, v any) bool {
		p := v.(*project)
		b.WriteString("- " + h.projectLink(p))
		if p.out > 0 {
			b.WriteString(", out in round " + itoa(p.out))
		}
		b.WriteString("\n")
		return false
	})
	return b.String()
}

func (h *hack) projectLink(p *project) string {
	title := p.title
	if p.hidden {
		title = "Hidden by the house"
	}
	return "[" + sanitize.InlineText(title) + "](" + home() + ":h/" + itoa(h.id) + "/p/" + itoa(p.id) + ")"
}

func (h *hack) renderProject(p *project) string {
	if p.hidden || h.hidden {
		return "# Hidden by the house\n"
	}
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(p.title) + "\n\n![Cat](" + mustCat(p.catID).picture() + ")\n\n" +
		sanitize.InlineText(p.about) + "\n\n[Watch the video](https://www.youtube.com/watch?v=" + p.video + ")")
	if p.code != "" {
		b.WriteString(", [read the code](https://github.com/" + p.code + ")")
	}
	b.WriteString("\n\nProjects can only link to YouTube and GitHub. Never type your seed phrase on any site.\n\n## Feedback\n\n")
	n := 0
	h.eachNote(p.id, "", 400, func(_, _, _ int, text string) bool {
		if text == "" {
			return false
		}
		b.WriteString("- " + sanitize.InlineText(text) + "\n")
		n++
		return n >= 100
	})
	if n == 0 {
		b.WriteString("Judges haven't written anything yet.\n")
	}
	return b.String()
}

func (c *cat) render() string {
	t := kit.TraitsOf(c.dna)
	h := mustHack(c.hackID)
	out := "# Cat " + itoa(c.id) + "\n\n![Cat " + itoa(c.id) + "](" + c.picture() + ")\n\n" +
		"Owner: " + ownerOf(c.id).String() + "\n\n" +
		t.Table() + "| Planet | " + planets[skyOf(h.kind)] + " |\n"
	if c.crown > 0 {
		out += "| Legendary | " + metals[c.crown].name + " king |\n"
	}
	out += "\n"
	if !h.hidden {
		out += "Ticket to [" + sanitize.InlineText(h.title) + "](" + home() + ":h/" + itoa(h.id) + ").\n"
	}
	if art != "" {
		out += "\n## Its drawing\n\nThe portrait above is a photo kept outside the chain. This drawing of the same cat is made by the contract and lives here.\n\n![Drawing of cat " + itoa(c.id) + "](" + c.drawing() + ")\n"
	}
	return out
}

func gnot(amount int64) string {
	s := i64(amount / 1_000_000)
	if frac := amount % 1_000_000; frac > 0 {
		f := i64(1_000_000 + frac)[1:]
		s += "." + strings.TrimRight(f, "0")
	}
	return s + " GNOT"
}

// planets, by the sky their cats are born under. See skyOf.
var planets = []string{"Litterbox Prime, the daily one", "Yarnia, the weekly one", "Kibble Major, the monthly one", "none: born on the ship, at a special event"}

var selfPath string // set on deploy; links follow the realm wherever it lives

func home() string { return strings.TrimPrefix(selfPath, "gno.land") }

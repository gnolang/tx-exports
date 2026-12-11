package numberstand

import (
	"strconv"
	"strings"

	"chain/runtime/unsafe"
)

// fallbackPath is used when the realm renders outside a realm frame (a unit
// test helper). On chain the path comes from the frame.
const fallbackPath = "gno.land/r/simsue/numberstand"

func selfLink() string {
	p := fallbackPath
	if cur := unsafe.CurrentRealm().PkgPath(); cur != "" {
		p = cur
	}
	return "/" + strings.TrimPrefix(p, "gno.land/")
}

// Render is the whole UI: "" is the list of stands, "stand/N" is one queue.
func Render(path string) string {
	switch {
	case path == "" || path == "/":
		return renderHome()
	case strings.HasPrefix(path, "stand/"):
		id, ok := parseID(strings.TrimPrefix(path, "stand/"))
		if !ok || id > len(stands) {
			return notFound(path)
		}
		return renderStand(stands[id-1])
	}
	return notFound(path)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🎟 NumberStand\n\n")
	b.WriteString("An on-chain take-a-number queue. A shop opens a stand, customers take a number, ")
	b.WriteString("and the counter calls the next one. The order is fixed by the chain, every call and ")
	b.WriteString("skip stays on the record, and each stand is one link anyone can check.\n\n")

	b.WriteString("## Open a stand\n\n")
	b.WriteString("- [Open a stand](" + helpLink("OpenStand", "name") + ")\n")
	b.WriteString("- [Take a number at a stand](" + helpLink("Take", "standID", "displayName") + ")\n\n")

	b.WriteString("## Stands\n\n")
	if len(stands) == 0 {
		b.WriteString("_No stands yet. Open the first one._\n")
		return b.String()
	}
	b.WriteString("| Stand | Waiting | Now serving | Served | Skipped | Status |\n")
	b.WriteString("| --- | ---: | ---: | ---: | ---: | --- |\n")
	start := len(stands) - 1
	stop := start - 29
	if stop < 0 {
		stop = 0
	}
	for i := start; i >= stop; i-- {
		s := stands[i]
		status := "open"
		if s.Closed {
			status = "closed"
		}
		serving := "—"
		if s.Serving != 0 {
			serving = "#" + itoa(s.Serving)
		}
		b.WriteString("| [" + cleanLine(s.Name, MaxNameLen) + "](" + selfLink() + ":stand/" + itoa(s.ID) + ") | ")
		b.WriteString(itoa(len(s.Queue)) + " | " + serving + " | " + itoa(s.Served) + " | " + itoa(s.Skipped) + " | " + status + " |\n")
	}
	b.WriteString("\n---\n\n")
	b.WriteString("Built for the Gnome Tavern Hackathon. Source: [simsue-labs/numberstand](https://github.com/simsue-labs/numberstand).\n")
	return b.String()
}

func renderStand(s *Stand) string {
	var b strings.Builder
	b.WriteString("# 🎟 " + cleanLine(s.Name, MaxNameLen) + "\n\n")
	b.WriteString("Stand #" + itoa(s.ID) + " · counter " + shortAddr(s.Owner) + " · opened " + s.OpenedAt.Format("Jan 2, 2006") + "\n\n")

	if s.Closed {
		b.WriteString("**Closed.** Served " + itoa(s.Served) + ", skipped " + itoa(s.Skipped) + ".\n\n")
	} else if s.Serving != 0 {
		b.WriteString("**Now serving #" + itoa(s.Serving) + ".**\n\n")
	} else if len(s.Queue) == 0 {
		b.WriteString("**Open, nobody waiting.**\n\n")
	} else {
		b.WriteString("**Open.** Next to be called: #" + itoa(s.Queue[0].Number) + ".\n\n")
	}

	b.WriteString("| | |\n| --- | ---: |\n")
	b.WriteString("| Waiting | " + itoa(len(s.Queue)) + " |\n")
	b.WriteString("| Served | " + itoa(s.Served) + " |\n")
	b.WriteString("| Skipped (no-show) | " + itoa(s.Skipped) + " |\n")
	b.WriteString("| Last number handed out | " + itoa(s.Next) + " |\n\n")

	b.WriteString("## The queue\n\n")
	if len(s.Queue) == 0 {
		b.WriteString("_Empty._\n\n")
	} else {
		b.WriteString("| Place | Number | Name | Since |\n| ---: | ---: | --- | --- |\n")
		for i, t := range s.Queue {
			name := t.Name
			if name == "" {
				name = shortAddr(t.Holder)
			}
			mark := ""
			if t.Called {
				mark = " ← called"
			}
			b.WriteString("| " + itoa(i+1) + " | #" + itoa(t.Number) + mark + " | " + cleanLine(name, MaxDisplayLen) + " | " + t.TakenAt.Format("15:04") + " |\n")
		}
		b.WriteString("\n")
	}

	if !s.Closed {
		b.WriteString("## Act\n\n")
		b.WriteString("- [Take a number](" + helpLink("Take", "standID="+itoa(s.ID), "displayName") + ")\n")
		b.WriteString("- [Cancel my ticket](" + helpLink("Cancel", "standID="+itoa(s.ID)) + ")\n")
		b.WriteString("- Counter: [call next](" + helpLink("CallNext", "standID="+itoa(s.ID)) + ") · ")
		b.WriteString("[served](" + helpLink("Serve", "standID="+itoa(s.ID)) + ") · ")
		b.WriteString("[no-show](" + helpLink("Skip", "standID="+itoa(s.ID)) + ") · ")
		b.WriteString("[close stand](" + helpLink("CloseStand", "standID="+itoa(s.ID)) + ")\n")
	}
	b.WriteString("\n[← All stands](" + selfLink() + ")\n")
	return b.String()
}

func notFound(path string) string {
	return "# 404\n\nNo page `" + cleanLine(path, 60) + "` here.\n\n[← All stands](" + selfLink() + ")\n"
}

// helpLink builds a gnoweb help URL that opens a call form with argument names.
func helpLink(fn string, args ...string) string {
	s := selfLink() + "$help&func=" + fn
	for _, a := range args {
		if strings.Contains(a, "=") {
			s += "&" + a
		} else {
			s += "&" + a + "="
		}
	}
	return s
}

func parseID(s string) (int, bool) {
	if s == "" {
		return 0, false
	}
	for _, r := range s {
		if r < '0' || r > '9' {
			return 0, false
		}
	}
	v, err := strconv.Atoi(s)
	if err != nil || v < 1 {
		return 0, false
	}
	return v, true
}

func itoa(v int) string { return strconv.Itoa(v) }

// shortAddr keeps an address readable in a table without printing all of it.
func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:10] + "…" + s[len(s)-4:]
}

// cleanLine removes markdown-hostile characters and caps the length.
func cleanLine(s string, max int) string {
	s = strings.Join(strings.Fields(s), " ")
	s = strings.ReplaceAll(s, "|", "/")
	if len(s) > max {
		s = s[:max]
	}
	return s
}

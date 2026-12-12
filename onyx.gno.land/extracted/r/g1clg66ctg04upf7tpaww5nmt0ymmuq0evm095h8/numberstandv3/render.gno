package numberstandv3

import (
	"strconv"
	"strings"
	"time"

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

// Render is the whole UI: "" is the list of stands, "stand/N" is one queue,
// "stand/N/receipt/M" is one number's receipt, "about" is the design note.
func Render(path string) string {
	switch {
	case path == "" || path == "/":
		return renderHome()
	case path == "about":
		return renderAbout()
	case strings.HasPrefix(path, "stand/"):
		rest := strings.TrimPrefix(path, "stand/")
		if i := strings.Index(rest, "/receipt/"); i > 0 {
			id, ok := parseID(rest[:i])
			num, ok2 := parseID(rest[i+len("/receipt/"):])
			if !ok || !ok2 || id > len(stands) {
				return notFound(path)
			}
			return renderReceipt(stands[id-1], num)
		}
		id, ok := parseID(rest)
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
	b.WriteString("- [Take a number at a stand](" + helpLink("Take", "standID", "displayName") + ")\n")
	b.WriteString("- [How this works](" + selfLink() + ":about)\n\n")

	b.WriteString("## Stands\n\n")
	if len(stands) == 0 {
		b.WriteString("_No stands yet. Open the first one._\n")
		return b.String()
	}
	b.WriteString("| Stand | Waiting | Now serving | Served | No-shows | Avg service | Status |\n")
	b.WriteString("| --- | ---: | ---: | ---: | ---: | ---: | --- |\n")
	now := time.Now()
	start := len(stands) - 1
	stop := start - 29
	if stop < 0 {
		stop = 0
	}
	for i := start; i >= stop; i-- {
		s := stands[i]
		serving := "—"
		if s.Serving != 0 {
			serving = "#" + itoa(s.Serving)
		}
		avg := "—"
		if n, a, _, _ := observed(s); n > 0 {
			avg = humanSecs(a)
		}
		b.WriteString("| [" + cleanLine(s.Name, MaxNameLen) + "](" + selfLink() + ":stand/" + itoa(s.ID) + ") | ")
		b.WriteString(itoa(len(s.Queue)) + " | " + serving + " | " + itoa(s.Served) + " | ")
		b.WriteString(itoa(s.Skipped) + " | " + avg + " | " + status(s, now) + " |\n")
	}
	b.WriteString("\n---\n\n")
	b.WriteString("Built for the Gnome Tavern Hackathon. Source: [simsue-labs/numberstand](https://github.com/simsue-labs/numberstand).\n")
	return b.String()
}

func renderAbout() string {
	var b strings.Builder
	b.WriteString("# 🎟 How NumberStand works\n\n")
	b.WriteString("A paper roll answers one question — who is next — and forgets everything else. ")
	b.WriteString("NumberStand keeps the roll, and three things the roll never had.\n\n")

	b.WriteString("## 1. The stand publishes the service time it observed\n\n")
	b.WriteString("When the counter serves a called number, the realm stores how many seconds passed ")
	b.WriteString("between the call and the serve. The average, fastest and slowest of the last 20 serves ")
	b.WriteString("are on the stand page. There is no invented estimate: with no serves yet, the page ")
	b.WriteString("shows nothing rather than a number nobody measured.\n\n")

	b.WriteString("## 2. Anybody can put a silence on the record\n\n")
	b.WriteString("If a stand has people waiting and stops calling for longer than twice its own observed ")
	b.WriteString("service time (never less than 10 minutes), **any user — never the counter** — can call ")
	b.WriteString("`MarkStalled` and the stand page says so. The next call clears the mark. A shop can ")
	b.WriteString("explain a quiet counter; it cannot delete the record that the queue stood still.\n\n")

	b.WriteString("## 3. Every number keeps a receipt\n\n")
	b.WriteString("When a ticket leaves the queue — served, no-show, or cancelled — it becomes a receipt ")
	b.WriteString("with the number, the name, when it was taken, when it ended, and how long it was held. ")
	b.WriteString("A customer can link `stand/N/receipt/M` and settle \"I was here first\" by opening it.\n\n")

	b.WriteString("## The rest of the rules\n\n")
	b.WriteString("- Numbers are handed out in order and never reused: a no-show leaves a permanent gap.\n")
	b.WriteString("- One address holds at most one ticket per stand, so a phone cannot reserve a row.\n")
	b.WriteString("- The owner can add up to 8 counters, so two chairs are two keys on one queue.\n")
	b.WriteString("- A holder may hand their ticket to somebody else, keeping its number and place.\n")
	b.WriteString("- Only a user account can call the realm; a realm in between cannot act as one.\n\n")
	b.WriteString("[← All stands](" + selfLink() + ")\n")
	return b.String()
}

func renderStand(s *Stand) string {
	var b strings.Builder
	now := time.Now()
	b.WriteString("# 🎟 " + cleanLine(s.Name, MaxNameLen) + "\n\n")
	b.WriteString("Stand #" + itoa(s.ID) + " · counters " + counterList(s) + " · opened " + s.OpenedAt.Format("Jan 2, 2006") + "\n\n")

	if s.Closed {
		b.WriteString("**Closed.** Served " + itoa(s.Served) + ", no-shows " + itoa(s.Skipped) + ".\n\n")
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
	b.WriteString("| No-shows | " + itoa(s.Skipped) + " |\n")
	b.WriteString("| Cancelled | " + itoa(s.Cancelled) + " |\n")
	b.WriteString("| Last number handed out | " + itoa(s.Next) + " |\n")
	b.WriteString("| Last call | " + lastCall(s, now) + " |\n")
	b.WriteString("| Stalls on the record | " + itoa(s.Stalls) + " |\n\n")

	if !s.Closed && len(s.Queue) > 0 && quietSeconds(s, now) >= silenceThreshold(s) {
		b.WriteString("> ⏳ **This stand has been quiet for " + humanSecs(quietSeconds(s, now)) + " with " + itoa(len(s.Queue)) + " waiting.**\n")
		if !s.SilenceMark {
			b.WriteString("> Any customer can put that silence on the record: [mark this stand stalled](" + helpLink("MarkStalled", "standID="+itoa(s.ID)) + ").\n")
		}
		b.WriteString("\n")
	} else if s.SilenceMark {
		b.WriteString("> ⏳ **A silence is on the record** for this stand.\n\n")
	}

	b.WriteString("## Service time, observed\n\n")
	if n, avg, fastest, slowest := observed(s); n > 0 {
		b.WriteString("| | |\n| --- | ---: |\n")
		b.WriteString("| Serves measured | " + itoa(n) + " |\n")
		b.WriteString("| Average call → serve | " + humanSecs(avg) + " |\n")
		b.WriteString("| Fastest / slowest | " + humanSecs(fastest) + " / " + humanSecs(slowest) + " |\n")
		if len(s.Queue) > 0 {
			b.WriteString("| If the counter keeps this pace, #" + itoa(s.Queue[len(s.Queue)-1].Number) + " waits about | " + humanSecs(int64(len(s.Queue))*avg) + " |\n")
		}
		b.WriteString("\n")
		b.WriteString("_Measured from this stand's own calls and serves, not estimated._\n\n")
	} else {
		b.WriteString("_No serve has been measured yet, so no estimate is published._\n\n")
	}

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
			b.WriteString("| " + itoa(i+1) + " | [#" + itoa(t.Number) + "](" + selfLink() + ":stand/" + itoa(s.ID) + "/receipt/" + itoa(t.Number) + ")" + mark + " | " + cleanLine(name, MaxDisplayLen) + " | " + t.TakenAt.Format("15:04") + " |\n")
		}
		b.WriteString("\n")
	}

	if len(s.History) > 0 {
		b.WriteString("## Recent receipts\n\n")
		b.WriteString("| Number | Name | Outcome | Taken | Held |\n| ---: | --- | --- | --- | ---: |\n")
		from := len(s.History) - 5
		if from < 0 {
			from = 0
		}
		for i := len(s.History) - 1; i >= from; i-- {
			r := s.History[i]
			name := r.Name
			if name == "" {
				name = "—"
			}
			b.WriteString("| [#" + itoa(r.Number) + "](" + selfLink() + ":stand/" + itoa(s.ID) + "/receipt/" + itoa(r.Number) + ") | " + cleanLine(name, MaxDisplayLen) + " | " + r.Outcome + " | " + r.TakenAt.Format("15:04") + " | " + humanSecs(r.HeldSec) + " |\n")
		}
		b.WriteString("\n")
	}

	if !s.Closed {
		b.WriteString("## Act\n\n")
		b.WriteString("- [Take a number](" + helpLink("Take", "standID="+itoa(s.ID), "displayName") + ")\n")
		b.WriteString("- [Cancel my ticket](" + helpLink("Cancel", "standID="+itoa(s.ID)) + ")\n")
		b.WriteString("- [Hand my ticket to someone else](" + helpLink("Pass", "standID="+itoa(s.ID), "to") + ")\n")
		b.WriteString("- Counter: [call next](" + helpLink("CallNext", "standID="+itoa(s.ID)) + ") · ")
		b.WriteString("[served](" + helpLink("Serve", "standID="+itoa(s.ID)) + ") · ")
		b.WriteString("[no-show](" + helpLink("Skip", "standID="+itoa(s.ID)) + ") · ")
		b.WriteString("[close stand](" + helpLink("CloseStand", "standID="+itoa(s.ID)) + ")\n")
	}
	b.WriteString("\n[← All stands](" + selfLink() + ")\n")
	return b.String()
}

func renderReceipt(s *Stand, number int) string {
	var b strings.Builder
	b.WriteString("# 🧾 Receipt — " + cleanLine(s.Name, MaxNameLen) + " #" + itoa(number) + "\n\n")

	// A number still in the queue has no receipt yet; show where it stands.
	for i, t := range s.Queue {
		if t.Number != number {
			continue
		}
		b.WriteString("**Still in line.** Place " + itoa(i+1) + " of " + itoa(len(s.Queue)) + ".\n\n")
		b.WriteString("| | |\n| --- | --- |\n")
		b.WriteString("| Number | #" + itoa(t.Number) + " |\n")
		b.WriteString("| Name | " + receiptName(t.Name) + " |\n")
		b.WriteString("| Taken | " + t.TakenAt.Format("Jan 2, 2006 15:04") + " |\n")
		if t.Called {
			b.WriteString("| Called | " + t.CalledAt.Format("Jan 2, 2006 15:04") + " |\n")
		} else {
			b.WriteString("| Called | not yet |\n")
		}
		b.WriteString("\n[← Back to the stand](" + selfLink() + ":stand/" + itoa(s.ID) + ")\n")
		return b.String()
	}

	r, ok := findRecord(s, number)
	if !ok {
		b.WriteString("_This stand has no record of number #" + itoa(number) + ". Receipts are kept for the last " + itoa(MaxHistory) + " numbers._\n\n")
		b.WriteString("[← Back to the stand](" + selfLink() + ":stand/" + itoa(s.ID) + ")\n")
		return b.String()
	}
	b.WriteString("**" + r.Outcome + ".**\n\n")
	b.WriteString("| | |\n| --- | --- |\n")
	b.WriteString("| Number | #" + itoa(r.Number) + " |\n")
	b.WriteString("| Name | " + receiptName(r.Name) + " |\n")
	b.WriteString("| Taken | " + r.TakenAt.Format("Jan 2, 2006 15:04") + " |\n")
	b.WriteString("| Ended | " + r.EndedAt.Format("Jan 2, 2006 15:04") + " |\n")
	b.WriteString("| Held | " + humanSecs(r.HeldSec) + " |\n\n")
	b.WriteString("_Written by the realm when the ticket left the queue. The counter cannot edit it._\n\n")
	b.WriteString("[← Back to the stand](" + selfLink() + ":stand/" + itoa(s.ID) + ")\n")
	return b.String()
}

func notFound(path string) string {
	return "# 404\n\nNo page `" + cleanLine(path, 60) + "` here.\n\n[← All stands](" + selfLink() + ")\n"
}

// status summarizes a stand for the home table.
func status(s *Stand, now time.Time) string {
	if s.Closed {
		return "closed"
	}
	if len(s.Queue) > 0 && quietSeconds(s, now) >= silenceThreshold(s) {
		return "quiet " + humanSecs(quietSeconds(s, now))
	}
	if s.Serving != 0 {
		return "serving"
	}
	return "open"
}

func lastCall(s *Stand, now time.Time) string {
	if s.LastCallAt.IsZero() {
		return "nobody called yet"
	}
	return humanSecs(quietSeconds(s, now)) + " ago"
}

func counterList(s *Stand) string {
	out := make([]string, 0, len(s.Counters))
	for _, c := range s.Counters {
		out = append(out, shortAddr(c))
	}
	return strings.Join(out, ", ")
}

func receiptName(name string) string {
	if name == "" {
		return "—"
	}
	return cleanLine(name, MaxDisplayLen)
}

// humanSecs writes a duration in seconds as 45s, 4m 12s, or 1h 03m.
func humanSecs(sec int64) string {
	if sec < 60 {
		return itoa(int(sec)) + "s"
	}
	if sec < 3600 {
		return itoa(int(sec/60)) + "m " + pad2(int(sec%60)) + "s"
	}
	return itoa(int(sec/3600)) + "h " + pad2(int(sec%3600/60)) + "m"
}

func pad2(v int) string {
	if v < 10 {
		return "0" + itoa(v)
	}
	return itoa(v)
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

package a2a

import (
	"net/url"
	"strconv"
	"strings"
	"time"
)

// Escape makes s inert inline markdown: every ASCII punctuation byte is
// backslash-escaped and line breaks become spaces, so s cannot open a link,
// HTML tag, code span, table cell or block.
func Escape(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '\n' || c == '\r' || c == '\t':
			b.WriteByte(' ')
		case c < 0x20 || c == 0x7f:
		case c >= '!' && c <= '/', c >= ':' && c <= '@', c >= '[' && c <= '`', c >= '{' && c <= '~':
			b.WriteByte('\\')
			b.WriteByte(c)
		default:
			b.WriteByte(c)
		}
	}
	return b.String()
}

// GNOT formats ugnot as GNOT without trailing zeros.
func GNOT(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	s := strconv.FormatInt(ugnot/1000000, 10)
	if f := ugnot % 1000000; f != 0 {
		fs := strconv.FormatInt(f, 10)
		s += "." + strings.TrimRight(strings.Repeat("0", 6-len(fs))+fs, "0")
	}
	if neg {
		s = "-" + s
	}
	return s
}

// WebPath is the gnoweb path of a gno.land package path, or "" for other URLs.
func WebPath(pkgPath string) string {
	if !strings.HasPrefix(pkgPath, "gno.land/") {
		return ""
	}
	return strings.TrimPrefix(pkgPath, "gno.land")
}

// short abbreviates long ids for table cells.
func short(s string) string {
	if len(s) <= 20 {
		return s
	}
	return s[:10] + "…" + s[len(s)-6:]
}

func stamp(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC")
}

// StateLabel is the state name without its TASK_STATE_ prefix, lower case.
func StateLabel(s State) string {
	return strings.ToLower(strings.ReplaceAll(strings.TrimPrefix(string(s), "TASK_STATE_"), "_", " "))
}

// Recent returns copies of up to limit tasks, newest first.
func (s *Store) Recent(limit int) []*Task {
	out := []*Task{}
	if limit <= 0 {
		return out
	}
	s.order.ReverseIterateByOffset(0, limit, func(_ string, v any) bool {
		if t, ok := s.get(v.(string)); ok {
			out = append(out, t.clone())
		}
		return false
	})
	return out
}

// Size is the number of tasks stored.
func (s *Store) Size() int { return s.byID.Size() }

// TaskLink is the gnoweb link to the task page of a realm agent at pkgPath.
func TaskLink(pkgPath, id string) string {
	return WebPath(pkgPath) + ":task/" + url.PathEscape(id)
}

// Markdown renders the card for gnoweb. c.URL must be the realm's package path
// for the call links to be emitted.
func (c Card) Markdown() string {
	var b strings.Builder
	b.WriteString("# " + Escape(c.Name) + "\n\n" + Escape(c.Description) + "\n\n")
	b.WriteString("## Skills\n\n")
	for _, s := range c.Skills {
		b.WriteString("- **" + Escape(s.Name) + "** (`" + codeSafe(s.ID) + "`): " + Escape(s.Description))
		if len(s.Tags) > 0 {
			b.WriteString(" *" + Escape(strings.Join(s.Tags, ", ")) + "*")
		}
		b.WriteString("\n")
	}
	web := WebPath(c.URL)
	if web == "" {
		return b.String()
	}
	b.WriteString("\n## How to call\n\n")
	b.WriteString("- **A2A**: stock A2A clients use the Behalf bridge (`behalfd`), which serves this agent at `/agents/" +
		codeSafe(c.Name) + "/` and reads its card and tasks from this realm.\n")
	b.WriteString("- **Direct call** (MsgCall): ")
	for i, s := range c.Skills {
		if i > 0 {
			b.WriteString(", ")
		}
		b.WriteString("[SubmitTask " + Escape(s.ID) + "](" + web + "$help&func=SubmitTask&skillID=" + url.QueryEscape(s.ID) + ")")
	}
	b.WriteString(", [GetTaskStatus](" + web + "$help&func=GetTaskStatus), [CancelTask](" + web + "$help&func=CancelTask)\n")
	b.WriteString("- **Machine-readable**: `AgentCard()` returns the A2A card JSON and `GetTaskStatus(id)` the task JSON.\n")
	return b.String()
}

// codeSafe keeps s inside a code span.
func codeSafe(s string) string {
	s = strings.ReplaceAll(s, "`", "'")
	s = strings.ReplaceAll(s, "\n", " ")
	return strings.ReplaceAll(s, "\r", " ")
}

// RecentMarkdown renders up to limit newest tasks of a realm agent at pkgPath
// as a table with links to their task pages.
func (s *Store) RecentMarkdown(pkgPath string, limit int) string {
	tasks := s.Recent(limit)
	var b strings.Builder
	b.WriteString("## Recent tasks\n\n")
	if len(tasks) == 0 {
		b.WriteString("None yet.\n")
		return b.String()
	}
	b.WriteString("| task | skill | state | client | updated |\n|---|---|---|---|---|\n")
	for _, t := range tasks {
		b.WriteString("| [" + Escape(short(t.ID)) + "](" + TaskLink(pkgPath, t.ID) + ") | " + Escape(t.Skill) + " | " +
			StateLabel(t.State) + " | " + Escape(short(t.Client)) + " | " + stamp(t.History[len(t.History)-1].At) + " |\n")
	}
	if n := s.Size(); n > len(tasks) {
		b.WriteString("\nShowing the " + strconv.Itoa(len(tasks)) + " newest of " + strconv.Itoa(n) + " tasks.\n")
	}
	return b.String()
}

// Markdown renders the task for gnoweb; pkgPath is the agent realm.
func (t *Task) Markdown(pkgPath string) string {
	var b strings.Builder
	b.WriteString("# Task " + Escape(t.ID) + "\n\n")
	b.WriteString("| field | value |\n|---|---|\n")
	row := func(k, v string) { b.WriteString("| " + k + " | " + v + " |\n") }
	row("state", "**"+StateLabel(t.State)+"**")
	if t.Message != "" {
		row("status", Escape(t.Message))
	}
	row("skill", Escape(t.Skill))
	if t.ContextID != "" {
		row("context", Escape(t.ContextID))
	}
	row("client", Escape(t.Client))
	if t.PaymentID != "" {
		row("payment id", Escape(t.PaymentID))
	}
	if t.InputHash != "" {
		row("input hash", "`"+codeSafe(t.InputHash)+"`")
	}
	if t.ArtifactHash != "" {
		row("result hash", "`"+codeSafe(t.ArtifactHash)+"`")
	}
	if t.ArtifactURI != "" {
		row("result", Escape(t.ArtifactURI))
	}
	b.WriteString("\n## History\n\n| time | state | note |\n|---|---|---|\n")
	for _, e := range t.History {
		b.WriteString("| " + stamp(e.At) + " | " + StateLabel(e.State) + " | " + Escape(e.Note) + " |\n")
	}
	if web := WebPath(pkgPath); web != "" {
		b.WriteString("\n[All tasks](" + web + ") · raw JSON: `GetTaskStatus(taskID)`\n")
	}
	return b.String()
}

package shingle

import (
	"strconv"
	"strings"

	"gno.land/p/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const selfWebPath = "/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"

// Render routes. <rest> is a realm path without its "gno.land/r/" prefix,
// so ":r/gnoland/wugnot" shows gno.land/r/gnoland/wugnot. Any "?query" is
// dropped first.
//
//	""            own sign, pitch, stats, recent entries
//	"agent-card"  own card JSON
//	"r/<rest>"    stored sign for gno.land/r/<rest>
//	"card/<rest>" stored card JSON for gno.land/r/<rest>
//	"tasks"       task board
func Render(path string) string {
	if i := strings.Index(path, "?"); i >= 0 {
		path = path[:i]
	}
	switch {
	case path == "":
		return renderHome()
	case path == "agent-card":
		return cardJSON
	case path == "tasks":
		return renderTasks()
	case strings.HasPrefix(path, "r/"):
		return renderEntry(realmPrefix + path[len("r/"):])
	case strings.HasPrefix(path, "card/"):
		return CardJSON(realmPrefix + path[len("card/"):])
	}
	return notFound
}

const notFound = "# Not found\n\nNo such page.\n"

func renderHome() string {
	var b strings.Builder
	b.WriteString(cardSign)
	b.WriteString("\nHang out your shingle: any realm can tell agents what it serves.\n\n")

	b.WriteString("## Stats\n\n")
	b.WriteString("- Drafts: " + strconv.Itoa(nDraft) + "\n")
	b.WriteString("- Approved: " + strconv.Itoa(nApproved) + "\n")
	counts := tasks.CountByState()
	for _, s := range states {
		b.WriteString("- " + stateLabel(s) + ": " + strconv.Itoa(counts[s]) + "\n")
	}

	b.WriteString("\n## Recent signs\n\n")
	n := 0
	recent.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(string)
		e := getEntry(p)
		href := sanitize.URL(selfWebPath + ":r/" + p[len(realmPrefix):])
		b.WriteString("- [" + sanitize.InlineText(p) + "](" + href + ") **" + badge(e.Status) + "**\n")
		n++
		return n >= recentEntries
	})
	if n == 0 {
		b.WriteString("No signs yet.\n")
	}
	b.WriteString("\n[Task board](" + sanitize.URL(selfWebPath+":tasks") + ") · [Agent card](" + sanitize.URL(selfWebPath+":agent-card") + ")\n")
	return b.String()
}

func renderEntry(realmPath string) string {
	if pathError(realmPath) != "" {
		return notFound
	}
	e := getEntry(realmPath)
	if e == nil {
		return "# No card yet\n\nNo card yet for " + sanitize.InlineText(realmPath) + ".\n"
	}
	var b strings.Builder
	b.WriteString(entryCard(realmPath, e).Sign(badge(e.Status)))
	b.WriteString("\n")
	if e.Status == statusApproved {
		b.WriteString("Approved by " + sanitize.InlineText(e.ApprovedBy.String()) + " at height " + strconv.FormatInt(e.UpdatedHeight, 10) + ".\n")
	} else {
		b.WriteString("Community draft from task " + strconv.FormatUint(e.TaskID, 10) + ", not yet approved by the realm's author.\n")
	}
	return b.String()
}

func renderTasks() string {
	var b strings.Builder
	b.WriteString("# Task board\n\n")
	list := tasks.List(0, boardTasks)
	if len(list) == 0 {
		b.WriteString("No tasks yet.\n")
		return b.String()
	}
	b.WriteString("| ID | State | Realm | Updated height |\n")
	b.WriteString("| --- | --- | --- | --- |\n")
	for _, t := range list {
		b.WriteString("| " + strconv.FormatUint(t.ID, 10) +
			" | " + sanitize.TableCell(stateLabel(t.State)) +
			" | " + sanitize.TableCell(t.Input) +
			" | " + strconv.FormatInt(t.UpdatedHeight, 10) + " |\n")
	}
	return b.String()
}

func badge(status string) string {
	if status == statusApproved {
		return "APPROVED"
	}
	return "DRAFT"
}

// stateLabel turns "TASK_STATE_INPUT_REQUIRED" into "INPUT_REQUIRED".
func stateLabel(s shingle.State) string {
	return strings.TrimPrefix(string(s), "TASK_STATE_")
}

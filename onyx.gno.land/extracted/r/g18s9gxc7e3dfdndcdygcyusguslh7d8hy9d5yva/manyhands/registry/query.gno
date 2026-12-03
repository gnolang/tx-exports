package registry

import (
	"strconv"
	"strings"

	"gno.land/p/g18s9gxc7e3dfdndcdygcyusguslh7d8hy9d5yva/manyhands/flow"
)

// Read-only JSON views for the frontend (queried with vm/qeval) and a
// markdown Render for gnoweb.

const maxPage = 50

func (w *Workflow) json() string {
	return `{"id":` + strconv.Itoa(w.ID) +
		`,"ref":` + flow.JSONString(flow.FormatID(w.ID)) +
		`,"title":` + flow.JSONString(w.Title) +
		`,"description":` + flow.JSONString(w.Description) +
		`,"creator":` + flow.JSONString(w.Creator.String()) +
		`,"verifier":` + flow.JSONString(w.Verifier.String()) +
		`,"status":` + flow.JSONString(w.Status) +
		`,"createdAt":` + strconv.FormatInt(w.CreatedAt, 10) +
		`,"createdTime":` + strconv.FormatInt(w.CreatedTime, 10) +
		`,"updatedAt":` + strconv.FormatInt(w.UpdatedAt, 10) + `}`
}

func (e *Event) json() string {
	return `{"kind":` + flow.JSONString(e.Kind) +
		`,"workflowId":` + strconv.Itoa(e.WorkflowID) +
		`,"actor":` + flow.JSONString(e.Actor.String()) +
		`,"realm":` + flow.JSONString(e.Realm) +
		`,"height":` + strconv.FormatInt(e.Height, 10) +
		`,"time":` + strconv.FormatInt(e.Time, 10) + `}`
}

// WorkflowJSON returns one workflow, or "null" if it does not exist.
func WorkflowJSON(id int) string {
	if !Exists(id) {
		return "null"
	}
	return workflows[id-1].json()
}

// ListJSON returns up to limit workflows, newest first, skipping offset.
func ListJSON(offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	parts := []string{}
	for i := len(workflows) - 1 - offset; i >= 0 && len(parts) < limit; i-- {
		parts = append(parts, workflows[i].json())
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// EventsJSON returns up to limit activity events, newest first. If id > 0
// only that workflow's events are returned.
func EventsJSON(id, offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	parts := []string{}
	skipped := 0
	for i := len(events) - 1; i >= 0 && len(parts) < limit; i-- {
		e := events[i]
		if id > 0 && e.WorkflowID != id {
			continue
		}
		if skipped < offset {
			skipped++
			continue
		}
		parts = append(parts, e.json())
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// StatsJSON returns totals by status.
func StatsJSON() string {
	awaiting, approved, rejected, completed := counts()
	return `{"total":` + strconv.Itoa(len(workflows)) +
		`,"awaitingVerification":` + strconv.Itoa(awaiting) +
		`,"approved":` + strconv.Itoa(approved) +
		`,"rejected":` + strconv.Itoa(rejected) +
		`,"completed":` + strconv.Itoa(completed) +
		`,"events":` + strconv.Itoa(len(events)) + `}`
}

func counts() (awaiting, approved, rejected, completed int) {
	for _, w := range workflows {
		switch w.Status {
		case flow.StatusAwaitingVerification:
			awaiting++
		case flow.StatusApproved:
			approved++
		case flow.StatusRejected:
			rejected++
		case flow.StatusCompleted:
			completed++
		}
	}
	return
}

func clampPage(offset, limit int) (int, int) {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > maxPage {
		limit = maxPage
	}
	return offset, limit
}

// Render shows the registry in gnoweb. Path "" lists workflows; a numeric
// path shows one workflow.
func Render(path string) string {
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || !Exists(id) {
			return "# Workflow not found\n"
		}
		w := workflows[id-1]
		return "# " + flow.FormatID(id) + " — " + w.Title + "\n\n" +
			w.Description + "\n\n" +
			"- status: **" + w.Status + "**\n" +
			"- creator: " + w.Creator.String() + "\n" +
			"- verifier: " + w.Verifier.String() + "\n" +
			"- created at block " + strconv.FormatInt(w.CreatedAt, 10) + "\n"
	}
	awaiting, approved, rejected, completed := counts()
	var b strings.Builder
	b.WriteString("# manyhands · workflow registry\n\n")
	b.WriteString("Realm A. Creates workflows and owns their status. Only the verification realm can approve or reject; only the completion realm can complete.\n\n")
	b.WriteString("| total | awaiting | approved | rejected | completed |\n|---|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(len(workflows)) + " | " + strconv.Itoa(awaiting) + " | " +
		strconv.Itoa(approved) + " | " + strconv.Itoa(rejected) + " | " + strconv.Itoa(completed) + " |\n\n")
	for i := len(workflows) - 1; i >= 0 && i >= len(workflows)-20; i-- {
		w := workflows[i]
		b.WriteString("- [" + flow.FormatID(w.ID) + "](:" + strconv.Itoa(w.ID) + ") " + w.Title + " — " + w.Status + "\n")
	}
	return b.String()
}

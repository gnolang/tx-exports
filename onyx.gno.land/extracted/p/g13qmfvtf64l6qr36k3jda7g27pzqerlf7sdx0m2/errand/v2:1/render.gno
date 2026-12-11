package errand

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// RenderHome renders the card, the call links and the latest tasks.
// realmPath is the realm's package path, used to build gnoweb links.
func (in *Inbox) RenderHome(realmPath string) string {
	var b strings.Builder
	c := in.card
	b.WriteString("# " + sanitize.InlineText(c.Name) + "\n\n")
	if c.Description != "" {
		b.WriteString(sanitize.InlineText(c.Description) + "\n\n")
	}
	b.WriteString("This realm is an A2A agent. Its tasks, inputs, questions, results and every state change are stored here. " +
		"Call it from this page with a wallet, or from any A2A client through " +
		"[errand-bridge](https://github.com/zzunkie/errand#quick-start).\n\n")

	b.WriteString("## Skills\n\n")
	for _, s := range c.Skills {
		b.WriteString(renderSkill(realmPath, s))
	}

	b.WriteString("## Latest tasks\n\n")
	recent := in.Recent(0, 10)
	if len(recent) == 0 {
		b.WriteString("No task yet.\n\n")
	} else {
		b.WriteString(renderTable(realmPath, recent))
	}
	b.WriteString("Tasks: " + strconv.Itoa(in.tasks.Size()) +
		" · waiting for a worker: " + strconv.Itoa(in.queue.Size()) +
		" · [all tasks](" + pathOf(realmPath) + ":tasks)\n\n")
	if in.workers.Size() > 0 {
		var ws []string
		for _, w := range in.Workers() {
			ws = append(ws, w.String())
		}
		b.WriteString("Workers: " + strings.Join(ws, ", ") + "\n")
	}
	return b.String()
}

func renderSkill(realmPath string, s Skill) string {
	var b strings.Builder
	mode := "async, finished by a worker agent"
	if s.Sync {
		mode = "sync, finished by the realm in the same transaction"
	}
	b.WriteString("### " + sanitize.InlineText(s.Name) + " (`" + s.ID + "`)\n\n")
	if s.Description != "" {
		b.WriteString(sanitize.InlineText(s.Description) + "\n\n")
	}
	b.WriteString("*" + mode + "*\n\n")
	if s.Price > 0 {
		b.WriteString("Price: " + gnot(s.Price) + " per task, sent with SubmitTask. The coins wait in the task's own escrow address " +
			"and go to the worker when the task completes, or back to the requester if it fails, is rejected or is canceled.\n\n")
	}
	if len(s.Input) > 0 {
		b.WriteString("Input:\n\n")
		for _, f := range s.Input {
			kind := f.Type
			if f.Required {
				kind += ", required"
			}
			line := "- `" + f.Name + "` (" + kind + ")"
			if rule := ruleOf(f); rule != "" {
				line += ": " + rule
			}
			b.WriteString(line + "\n")
		}
		b.WriteString("\n")
	}
	example := "{}"
	if len(s.Examples) > 0 {
		example = s.Examples[0]
	}
	tx := txlink.Realm(realmPath).NewLink("SubmitTask").
		AddArgs("skill", s.ID, "input", example, "ref", "")
	if s.Price > 0 {
		tx = tx.SetSend(strconv.FormatInt(s.Price, 10) + Denom)
	}
	link := tx.URL()
	b.WriteString("[Submit a task](" + link + ") · example input: " + sanitize.InlineText(example) + "\n\n")
	return b.String()
}

func ruleOf(f Field) string {
	var parts []string
	if f.Description != "" {
		parts = append(parts, sanitize.InlineText(f.Description))
	}
	switch f.Type {
	case TypeString:
		max := f.MaxLength
		if max == 0 {
			max = DefaultMaxLength
		}
		parts = append(parts, "at most "+strconv.Itoa(max)+" bytes")
		if len(f.Enum) > 0 {
			parts = append(parts, "one of "+sanitize.InlineText(strings.Join(f.Enum, ", ")))
		}
	case TypeInteger:
		if f.HasRange {
			parts = append(parts, strconv.FormatInt(f.Min, 10)+" to "+strconv.FormatInt(f.Max, 10))
		}
	}
	return strings.Join(parts, "; ")
}

// RenderTasks renders one page of tasks, newest first. path is the part of
// the render path after "tasks", e.g. "" or "?page=2".
func (in *Inbox) RenderTasks(realmPath string, page int) string {
	const per = 20
	if page < 1 {
		page = 1
	}
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(in.card.Name) + ": tasks\n\n")
	tasks := in.Recent((page-1)*per, per)
	if len(tasks) == 0 {
		b.WriteString("No task on this page.\n\n")
	} else {
		b.WriteString(renderTable(realmPath, tasks))
	}
	if page > 1 {
		b.WriteString("[newer](" + pathOf(realmPath) + ":tasks?page=" + strconv.Itoa(page-1) + ") ")
	}
	if page*per < in.tasks.Size() {
		b.WriteString("[older](" + pathOf(realmPath) + ":tasks?page=" + strconv.Itoa(page+1) + ")")
	}
	b.WriteString("\n\n[back](" + pathOf(realmPath) + ")\n")
	return b.String()
}

func renderTable(realmPath string, tasks []Task) string {
	var b strings.Builder
	b.WriteString("| task | skill | state | requester | updated at block |\n|---|---|---|---|---|\n")
	for _, t := range tasks {
		b.WriteString("| [" + t.ID + "](" + pathOf(realmPath) + ":task/" + t.ID + ") | `" + t.Skill + "` | " +
			badge(t.State) + " | " + short(t.Requester) + " | " + strconv.FormatInt(t.Updated, 10) + " |\n")
	}
	b.WriteString("\n")
	return b.String()
}

// RenderTask renders one task with its input, result and history.
func (in *Inbox) RenderTask(realmPath, id string) string {
	t := in.task(id)
	if t == nil {
		return "# Task not found\n\nNo task " + sanitize.InlineText(id) + " in this realm.\n\n[back](" + pathOf(realmPath) + ")\n"
	}
	var b strings.Builder
	b.WriteString("# Task " + t.ID + ": " + badge(t.State) + "\n\n")
	b.WriteString("| field | value |\n|---|---|\n")
	b.WriteString("| skill | `" + t.Skill + "` |\n")
	b.WriteString("| A2A state | `" + t.State.Wire() + "` |\n")
	b.WriteString("| requester | " + t.Requester.String() + " |\n")
	if t.Worker != "" {
		b.WriteString("| worker | " + t.Worker.String() + " |\n")
	}
	if t.Ref != "" {
		b.WriteString("| ref | " + strings.ReplaceAll(sanitize.InlineText(t.Ref), "|", "\\|") + " |\n")
	}
	switch t.Pay.Status {
	case PayHeld:
		b.WriteString("| payment | " + gnot(t.Pay.Amount) + " held in escrow address " + t.Pay.Escrow.String() + " |\n")
	case PayPaid:
		b.WriteString("| payment | " + gnot(t.Pay.Amount) + " paid to the worker " + t.Pay.To.String() + " at block " + strconv.FormatInt(t.Pay.Height, 10) + " |\n")
	case PayRefunded:
		b.WriteString("| payment | " + gnot(t.Pay.Amount) + " refunded to the requester at block " + strconv.FormatInt(t.Pay.Height, 10) + " |\n")
	}
	b.WriteString("| submitted at block | " + strconv.FormatInt(t.Created, 10) + " |\n")
	b.WriteString("| updated at block | " + strconv.FormatInt(t.Updated, 10) + " |\n\n")

	b.WriteString("## Input\n\n" + sanitize.Blockquote(t.Input) + "\n")
	if t.State == StateInputRequired {
		b.WriteString("## Question for the requester\n\n" + sanitize.Blockquote(t.Note) + "\n")
		b.WriteString("[Answer](" + txlink.Realm(realmPath).NewLink("AnswerTask").AddArgs("id", t.ID, "reply", "").URL() + ")\n\n")
	}
	if t.State == StateFailed || t.State == StateRejected {
		b.WriteString("## Reason\n\n" + sanitize.Blockquote(t.Note) + "\n")
	}
	if t.Result != "" {
		b.WriteString("## Result\n\n" + sanitize.BlockquoteRich(hardBreaks(t.Result)) + "\n")
	}
	if !t.State.Terminal() {
		b.WriteString("[Cancel](" + txlink.Realm(realmPath).NewLink("CancelTask").AddArgs("id", t.ID).URL() + ") (requester only)\n\n")
	}

	b.WriteString("## History\n\n")
	for _, c := range t.History {
		line := "- block " + strconv.FormatInt(c.Height, 10) + ": " + string(c.State) + " by " + short(c.By)
		if c.Note != "" {
			line += ": " + sanitize.InlineText(clip(c.Note, 160))
		}
		b.WriteString(line + "\n")
	}
	b.WriteString("\n[back](" + pathOf(realmPath) + ")\n")
	return b.String()
}

// hardBreaks keeps single line breaks of a result visible: markdown would
// join "name: x" and "address: y" on one line otherwise.
func hardBreaks(s string) string {
	lines := strings.Split(s, "\n")
	for i := 0; i+1 < len(lines); i++ {
		if strings.TrimSpace(lines[i]) != "" && strings.TrimSpace(lines[i+1]) != "" {
			lines[i] = strings.TrimRight(lines[i], " ") + "  "
		}
	}
	return strings.Join(lines, "\n")
}

func badge(s State) string {
	switch s {
	case StateCompleted:
		return "✅ completed"
	case StateFailed:
		return "❌ failed"
	case StateRejected:
		return "⛔ rejected"
	case StateCanceled:
		return "⏹ canceled"
	case StateInputRequired:
		return "❓ input-required"
	case StateWorking:
		return "⚙️ working"
	}
	return "📥 submitted"
}

func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func clip(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "…"
}

// pathOf turns "gno.land/r/x/y" into "/r/x/y" for gnoweb links.
func pathOf(realmPath string) string {
	if i := strings.Index(realmPath, "/"); i >= 0 {
		return realmPath[i:]
	}
	return realmPath
}

// gnot formats an ugnot amount in GNOT, e.g. 100000 as "0.1 GNOT".
func gnot(ugnot int64) string {
	whole := strconv.FormatInt(ugnot/1000000, 10)
	frac := ugnot % 1000000
	if frac == 0 {
		return whole + " GNOT"
	}
	f := strconv.FormatInt(frac+1000000, 10)[1:]
	return whole + "." + strings.TrimRight(f, "0") + " GNOT"
}

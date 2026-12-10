package escrowdesk

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

const realmLink = "/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/escrowdesk"

// Render serves the native gnoweb board for EscrowDesk escrow jobs.
func Render(path string) string {
	clean := strings.Trim(path, "/")
	if clean == "" {
		return renderHome()
	}
	if clean == "workers" {
		return renderWorkers()
	}
	if strings.HasPrefix(clean, "j/") {
		idStr := strings.TrimPrefix(clean, "j/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# Job Not Found\n\nInvalid ID."
		}
		job, ok := getJob(id)
		if !ok {
			return "# Job Not Found\n\nNo job exists with ID #" + idStr + "."
		}
		return renderDetail(job)
	}
	return "# EscrowDesk\n\nUnknown route. [Back to board](" + realmLink + ")"
}

func getJob(id uint64) (*Job, bool) {
	if id == 0 {
		return nil, false
	}
	val := jobs.Get(padID(id))
	if val == nil {
		return nil, false
	}
	return val.(*Job), true
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# EscrowDesk — money held until work is done\n\n")
	b.WriteString(ufmt.Sprintf("**Jobs:** %d · **Escrowed:** %d ugnot · **Released:** %d ugnot · **Held now:** %d ugnot · [Top workers](" + realmLink + ":workers)\n\n",
		nextID, totalEscrowed, totalReleased, heldUgnot))
	b.WriteString("| Job | Escrow (ugnot) | Status | Poster | Worker | Submit by block |\n")
	b.WriteString("|---|---|---|---|---|---|\n")
	shown := 0
	jobs.ReverseIterate("", "", func(_ string, val interface{}) bool {
		if shown >= 30 {
			return true
		}
		job := val.(*Job)
		b.WriteString(ufmt.Sprintf("| [#%d %s](" + realmLink + ":j/%d) | %d | %s | `%s` | `%s` | %d |\n",
			job.ID, job.Title, job.ID, job.Amount, statusName(job.State), shortAddr(job.Poster), shortAddr(job.Worker), job.SubmitDeadline))
		shown++
		return false
	})
	return b.String()
}

func renderDetail(job *Job) string {
	var b strings.Builder
	b.WriteString("[← Board](" + realmLink + ") · [Top workers](" + realmLink + ":workers)\n\n")
	b.WriteString(ufmt.Sprintf("# #%d — %s\n\n", job.ID, job.Title))
	if job.Description != "" {
		b.WriteString(job.Description + "\n\n")
	}
	b.WriteString(ufmt.Sprintf("- **Status:** %s\n", statusName(job.State)))
	b.WriteString(ufmt.Sprintf("- **Escrow:** %d ugnot\n", job.Amount))
	b.WriteString(ufmt.Sprintf("- **Poster:** `%s`\n", job.Poster.String()))
	b.WriteString(ufmt.Sprintf("- **Worker:** `%s`\n", job.Worker.String()))
	b.WriteString(ufmt.Sprintf("- **Created at block:** %d\n", job.CreatedAt))
	b.WriteString(ufmt.Sprintf("- **Submit deadline block:** %d\n", job.SubmitDeadline))
	if job.ReviewDeadline > 0 {
		b.WriteString(ufmt.Sprintf("- **Review deadline block:** %d\n", job.ReviewDeadline))
	}
	if job.Proof != "" {
		b.WriteString(ufmt.Sprintf("- **Proof of work:** %s\n", job.Proof))
	}
	if job.State == stateReleased || job.State == stateRefunded {
		b.WriteString(ufmt.Sprintf("- **Worker share:** %d bps\n", job.WorkerShareBps))
	}
	return b.String()
}

func renderWorkers() string {
	earnings := map[string]int64{}
	names := map[string]address{}
	jobs.Iterate("", "", func(_ string, val interface{}) bool {
		job := val.(*Job)
		if job.State == stateReleased && job.Worker != "" {
			amt := job.Amount * int64(job.WorkerShareBps) / 10000
			key := job.Worker.String()
			earnings[key] += amt
			names[key] = job.Worker
		}
		return false
	})
	type row struct {
		addr     address
		earnings int64
	}
	var rows []row
	for key, amt := range earnings {
		rows = append(rows, row{names[key], amt})
	}
	for i := 1; i < len(rows); i++ {
		cur := rows[i]
		j := i - 1
		for j >= 0 && (rows[j].earnings < cur.earnings || (rows[j].earnings == cur.earnings && rows[j].addr.String() > cur.addr.String())) {
			rows[j+1] = rows[j]
			j--
		}
		rows[j+1] = cur
	}

	var b strings.Builder
	b.WriteString("[← Board](" + realmLink + ")\n\n")
	b.WriteString("# Top workers by escrow released\n\n")
	b.WriteString("| Rank | Worker | Released (ugnot) |\n")
	b.WriteString("|---|---|---|\n")
	for i, r := range rows {
		if i >= 25 {
			break
		}
		b.WriteString(ufmt.Sprintf("| %d | `%s` | %d |\n", i+1, shortAddr(r.addr), r.earnings))
	}
	return b.String()
}

func shortAddr(a address) string {
	s := a.String()
	if s == "" {
		return "—"
	}
	if len(s) <= 14 {
		return s
	}
	return s[:8] + ".." + s[len(s)-4:]
}

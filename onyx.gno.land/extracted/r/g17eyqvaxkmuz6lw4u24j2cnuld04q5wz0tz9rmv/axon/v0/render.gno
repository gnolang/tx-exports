package axon

import (
	"chain/runtime"
	"encoding/base64"
	"strconv"
	"strings"

	lib "gno.land/p/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon/v0"
)

// webBase is this realm's gnoweb address: gnoweb serves realms at
// /r/<deployer>/<name>/<version> (the gno.land domain is not part of
// the URL). Rendered links must be absolute paths with the colon
// subpath form — relative links like "./topics" resolve outside the
// realm and 404. (Verified against a local gnoweb.)
const webBase = "/r/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon/v0"

func navLinks() string {
	return "[jobs](" + webBase + ":jobs) · [topics](" + webBase + ":topics) · [dlq](" + webBase + ":dlq)\n"
}

// jobPhase derives a job's display state from core state ONLY. It
// never calls into the target realm: Render("") and Render("jobs")
// run for every visitor, and one target whose CheckUpkeep panics
// must not be able to take those pages down (there is no revive()
// on a real chain to shield the render).
func jobPhase(j *job) string {
	switch {
	case j.paused:
		return "PAUSED"
	case j.executing:
		return "EXECUTING"
	case j.balance < j.rewardUgnot:
		return "UNDERFUNDED"
	case runtime.ChainHeight() < j.nextRunHeight:
		return "COOLDOWN"
	default:
		return "DUE"
	}
}

// --- structured getters for the axon CLI (Phase 2) and qeval polling ---

func jobJSON(j *job) string {
	var b strings.Builder
	b.WriteString("{\"id\":")
	b.WriteString(strconv.FormatUint(j.id, 10))
	b.WriteString(",\"name\":\"")
	b.WriteString(j.name) // slug-validated at registration: safe
	b.WriteString("\",\"owner\":\"")
	b.WriteString(string(j.owner))
	b.WriteString("\",\"target\":\"")
	b.WriteString(j.targetPath)
	b.WriteString("\",\"intervalBlocks\":")
	b.WriteString(strconv.FormatInt(j.intervalBlocks, 10))
	b.WriteString(",\"rewardUgnot\":")
	b.WriteString(strconv.FormatInt(j.rewardUgnot, 10))
	b.WriteString(",\"balance\":")
	b.WriteString(strconv.FormatInt(j.balance, 10))
	b.WriteString(",\"paused\":")
	b.WriteString(strconv.FormatBool(j.paused))
	b.WriteString(",\"failures\":")
	b.WriteString(strconv.Itoa(j.failures))
	b.WriteString(",\"maxFailures\":")
	b.WriteString(strconv.Itoa(j.maxFailures))
	b.WriteString(",\"executions\":")
	b.WriteString(strconv.Itoa(j.executions))
	b.WriteString(",\"lastRunHeight\":")
	b.WriteString(strconv.FormatInt(j.lastRunHeight, 10))
	b.WriteString(",\"nextRunHeight\":")
	b.WriteString(strconv.FormatInt(j.nextRunHeight, 10))
	b.WriteString("}")
	return b.String()
}

// JobsJSON returns all jobs as a JSON array.
func JobsJSON() string {
	var b strings.Builder
	b.WriteString("[")
	for i, id := range jobIDs {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(jobJSON(jobs[id]))
	}
	b.WriteString("]")
	return b.String()
}

// DueJobsJSON returns jobs that are due and funded, judged from
// core state only (not paused, not executing, cooldown passed,
// balance >= reward). It NEVER calls into target realms, so no
// single broken target can make it fail: daemons poll this, then
// confirm each job with a per-job CheckJob call, isolating any
// target whose CheckUpkeep panics to that job alone.
func DueJobsJSON() string {
	var b strings.Builder
	b.WriteString("[")
	first := true
	for _, id := range jobIDs {
		if jobPhase(jobs[id]) == "DUE" {
			if !first {
				b.WriteString(",")
			}
			first = false
			b.WriteString(jobJSON(jobs[id]))
		}
	}
	b.WriteString("]")
	return b.String()
}

// ReadyJobsJSON returns the subset of jobs whose CheckJob is ready.
// WARNING: CheckJob calls into each target realm; one target whose
// CheckUpkeep panics aborts the whole call. Kept for convenience —
// daemons should prefer DueJobsJSON + per-job CheckJob.
func ReadyJobsJSON() string {
	var b strings.Builder
	b.WriteString("[")
	first := true
	for _, id := range jobIDs {
		if ready, _ := CheckJob(id); ready {
			if !first {
				b.WriteString(",")
			}
			first = false
			b.WriteString(jobJSON(jobs[id]))
		}
	}
	b.WriteString("]")
	return b.String()
}

// TopicsJSON returns all topics with their subscriptions as JSON.
func TopicsJSON() string {
	var b strings.Builder
	b.WriteString("[")
	for i, name := range topicNames {
		if i > 0 {
			b.WriteString(",")
		}
		t := topics[name]
		b.WriteString("{\"name\":\"")
		b.WriteString(t.name)
		b.WriteString("\",\"creator\":\"")
		b.WriteString(t.creator)
		b.WriteString("\",\"events\":")
		b.WriteString(strconv.FormatUint(t.events, 10))
		b.WriteString(",\"subscribers\":[")
		for k, subID := range t.subIDs {
			if k > 0 {
				b.WriteString(",")
			}
			s := subs[subID]
			b.WriteString("{\"id\":")
			b.WriteString(strconv.FormatUint(s.id, 10))
			b.WriteString(",\"handler\":\"")
			b.WriteString(s.handlerPath)
			b.WriteString("\",\"owner\":\"")
			b.WriteString(string(s.owner))
			b.WriteString("\",\"failures\":")
			b.WriteString(strconv.Itoa(s.failures))
			b.WriteString(",\"maxFailures\":")
			b.WriteString(strconv.Itoa(s.maxFailures))
			b.WriteString(",\"quarantined\":")
			b.WriteString(strconv.FormatBool(s.quarantined))
			b.WriteString(",\"received\":")
			b.WriteString(strconv.FormatUint(s.received, 10))
			b.WriteString("}")
		}
		b.WriteString("]}")
	}
	b.WriteString("]")
	return b.String()
}

// DLQJSON returns the dead-letter ring buffer as JSON.
func DLQJSON() string {
	var b strings.Builder
	b.WriteString("[")
	for i, e := range dlqBuf {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("{\"eventId\":")
		b.WriteString(strconv.FormatUint(e.EventID, 10))
		b.WriteString(",\"subId\":")
		b.WriteString(strconv.FormatUint(e.SubID, 10))
		b.WriteString(",\"topic\":\"")
		b.WriteString(e.Topic)
		b.WriteString("\",\"source\":\"")
		b.WriteString(e.Source)
		b.WriteString("\",\"payload\":\"")
		b.WriteString(lib.EscapeJSON(e.Payload))
		b.WriteString("\",\"height\":")
		b.WriteString(strconv.FormatInt(e.Height, 10))
		b.WriteString("}")
	}
	b.WriteString("]")
	return b.String()
}

// EventsSinceJSON returns outbox events with ID > afterID as a JSON
// array (oldest first), each with its still-pending subscriber IDs.
// The daemon's webhook relay polls this with a durable cursor, so it
// survives restarts and never misses an event inside the retention
// window (100 events).
func EventsSinceJSON(afterID uint64) string {
	var b strings.Builder
	b.WriteString("[")
	first := true
	for _, id := range outboxIDs {
		if id <= afterID {
			continue
		}
		st := outbox[id]
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString("{\"id\":")
		b.WriteString(strconv.FormatUint(st.ev.ID, 10))
		b.WriteString(",\"topic\":\"")
		b.WriteString(st.ev.Topic)
		b.WriteString("\",\"source\":\"")
		b.WriteString(st.ev.Source)
		b.WriteString("\",\"payload\":\"")
		b.WriteString(lib.EscapeJSON(st.ev.Payload))
		b.WriteString("\",\"height\":")
		b.WriteString(strconv.FormatInt(st.ev.Height, 10))
		b.WriteString(",\"pending\":[")
		pFirst := true
		for _, subID := range topics[st.ev.Topic].subIDs {
			if st.status[subID] == dlvPending {
				if !pFirst {
					b.WriteString(",")
				}
				pFirst = false
				b.WriteString(strconv.FormatUint(subID, 10))
			}
		}
		b.WriteString("]}")
	}
	b.WriteString("]")
	return b.String()
}

// PendingDeliveriesJSON returns every open delivery in the outbox as
// a JSON array of {"eventId","subId","topic"} — the delivery relayer's
// whole work queue in one qeval.
func PendingDeliveriesJSON() string {
	var b strings.Builder
	b.WriteString("[")
	first := true
	for _, id := range outboxIDs {
		st := outbox[id]
		for _, subID := range topics[st.ev.Topic].subIDs {
			if st.status[subID] != dlvPending {
				continue
			}
			if !first {
				b.WriteString(",")
			}
			first = false
			b.WriteString("{\"eventId\":")
			b.WriteString(strconv.FormatUint(id, 10))
			b.WriteString(",\"subId\":")
			b.WriteString(strconv.FormatUint(subID, 10))
			b.WriteString(",\"topic\":\"")
			b.WriteString(st.ev.Topic)
			b.WriteString("\"}")
		}
	}
	b.WriteString("]")
	return b.String()
}

// --- gnoweb rendering ---
// Names and topics are slug-validated at write time, so interpolating
// them into markdown here is safe by construction. Payloads (arbitrary
// text) are only rendered inside the DLQ page, HTML-escaped.

func esc(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	return s
}

func Render(path string) string {
	switch {
	case path == "":
		due := 0
		for _, id := range jobIDs {
			if jobPhase(jobs[id]) == "DUE" {
				due++
			}
		}
		totalSubs := 0
		for _, n := range topicNames {
			totalSubs += len(topics[n].subIDs)
		}
		svg := lib.SummarySVG(len(jobIDs), due, len(topicNames), totalSubs, len(dlqBuf))
		return "# axon — keeper & event bus\n\n" +
			"![axon status](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")\n\n" +
			"- jobs: " + strconv.Itoa(len(jobIDs)) + " (" + strconv.Itoa(due) + " due & funded)\n" +
			"- topics: " + strconv.Itoa(len(topicNames)) + ", subscriptions: " + strconv.Itoa(totalSubs) + "\n" +
			"- dead letters: " + strconv.Itoa(len(dlqBuf)) + "\n\n" +
			navLinks()
	case path == "jobs":
		var b strings.Builder
		b.WriteString("# axon jobs\n\n")
		for _, id := range jobIDs {
			j := jobs[id]
			b.WriteString("- [")
			b.WriteString(j.name)
			b.WriteString("](")
			b.WriteString(webBase)
			b.WriteString(":job/")
			b.WriteString(strconv.FormatUint(id, 10))
			b.WriteString(") — balance ")
			b.WriteString(strconv.FormatInt(j.balance, 10))
			b.WriteString(" ugnot, reward ")
			b.WriteString(strconv.FormatInt(j.rewardUgnot, 10))
			b.WriteString(", ")
			b.WriteString(jobPhase(j))
			b.WriteString("\n")
		}
		b.WriteString("\n")
		b.WriteString(navLinks())
		return b.String()
	case strings.HasPrefix(path, "job/"):
		n, err := strconv.Atoi(strings.TrimPrefix(path, "job/"))
		if err != nil || n < 1 {
			return "# unknown job\n"
		}
		j, ok := jobs[uint64(n)]
		if !ok {
			return "# unknown job\n"
		}
		ready, payload := CheckJob(j.id)
		var b strings.Builder
		b.WriteString("# job ")
		b.WriteString(j.name)
		b.WriteString("\n\n- owner: ")
		b.WriteString(string(j.owner))
		b.WriteString("\n- target: ")
		b.WriteString(j.targetPath)
		b.WriteString("\n- interval: ")
		b.WriteString(strconv.FormatInt(j.intervalBlocks, 10))
		b.WriteString(" blocks\n- reward: ")
		b.WriteString(strconv.FormatInt(j.rewardUgnot, 10))
		b.WriteString(" ugnot\n- balance: ")
		b.WriteString(strconv.FormatInt(j.balance, 10))
		b.WriteString(" ugnot\n- executions: ")
		b.WriteString(strconv.Itoa(j.executions))
		b.WriteString("\n- failures: ")
		b.WriteString(strconv.Itoa(j.failures))
		b.WriteString("/")
		b.WriteString(strconv.Itoa(j.maxFailures))
		b.WriteString("\n- paused: ")
		b.WriteString(strconv.FormatBool(j.paused))
		b.WriteString("\n- ready now: ")
		b.WriteString(strconv.FormatBool(ready))
		if ready {
			b.WriteString(" (payload: ")
			b.WriteString(esc(payload))
			b.WriteString(")")
		}
		b.WriteString("\n\n")
		b.WriteString(navLinks())
		return b.String()
	case path == "topics":
		var b strings.Builder
		b.WriteString("# axon topics\n\n")
		for _, name := range topicNames {
			t := topics[name]
			b.WriteString("- **")
			b.WriteString(t.name)
			b.WriteString("** — ")
			b.WriteString(strconv.Itoa(len(t.subIDs)))
			b.WriteString(" subscribers, ")
			b.WriteString(strconv.FormatUint(t.events, 10))
			b.WriteString(" events\n")
		}
		b.WriteString("\n")
		b.WriteString(navLinks())
		return b.String()
	case path == "dlq":
		var b strings.Builder
		b.WriteString("# axon dead letters (last ")
		b.WriteString(strconv.Itoa(len(dlqBuf)))
		b.WriteString(")\n\n")
		for _, e := range dlqBuf {
			b.WriteString("- event ")
			b.WriteString(strconv.FormatUint(e.EventID, 10))
			b.WriteString(" → sub ")
			b.WriteString(strconv.FormatUint(e.SubID, 10))
			b.WriteString(" on ")
			b.WriteString(e.Topic)
			b.WriteString(": ")
			b.WriteString(esc(e.Payload))
			b.WriteString("\n")
		}
		b.WriteString("\n")
		b.WriteString(navLinks())
		return b.String()
	}
	return "# axon\n\nunknown path: " + esc(path) + "\n"
}

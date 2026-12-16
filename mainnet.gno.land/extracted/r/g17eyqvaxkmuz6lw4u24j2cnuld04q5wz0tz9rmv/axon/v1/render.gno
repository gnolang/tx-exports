package axon

import (
	"chain/runtime"
	"encoding/base64"
	"strconv"
	"strings"

	lib "gno.land/p/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon/v1"
)

// webBase is this realm's gnoweb address: gnoweb serves realms at
// /r/<deployer>/<name>/<version> (the gno.land domain is not part of
// the URL). Rendered links must be absolute paths with the colon
// subpath form — relative links like "./topics" resolve outside the
// realm and 404. (Verified against a local gnoweb.)
const webBase = "/r/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon/v1"

// helpLink builds a gnoweb transaction-form link ($help&func=...),
// verified live on Onyx's gnoweb: it opens the realm's own maketx
// form with the arguments prefilled, so visitors can act from the
// browser with no external frontend.
func helpLink(label, fn, args string) string {
	return "[" + label + "](" + webBase + "$help&func=" + fn + args + ")"
}

func navLinks() string {
	return "[jobs](" + webBase + ":jobs) · [topics](" + webBase + ":topics) · [outbox](" + webBase + ":outbox) · [history](" + webBase + ":history) · [dlq](" + webBase + ":dlq) · " +
		helpLink("Claim Rewards", "ClaimRewards", "") + "\n"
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

// --- structured getters for the axon CLI and qeval polling ---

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
		b.WriteString("\",\"owner\":\"")
		b.WriteString(string(t.owner))
		b.WriteString("\",\"openPublish\":")
		b.WriteString(strconv.FormatBool(t.openPublish))
		b.WriteString(",\"events\":")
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
			b.WriteString(",\"deliveryRewardUgnot\":")
			b.WriteString(strconv.FormatInt(s.deliveryRewardUgnot, 10))
			b.WriteString(",\"balance\":")
			b.WriteString(strconv.FormatInt(s.balance, 10))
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

// EventsSinceJSON returns retained outbox events with ID > afterID
// as a JSON array (ascending by event ID — deterministic across the
// per-topic outboxes), each with its still-pending subscriber IDs.
// The daemon's webhook relay polls this with a durable cursor, so it
// survives restarts and never misses an event inside its topic's
// retention window (32 events per topic in v1).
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
			// Membership matters: a subscription created after the
			// event was published has no entry in the status map,
			// and the map's zero value is dlvPending — without the
			// ok check it would phantom-report as pending. (In v0
			// the global 100-event eviction masked this; v1's
			// per-topic retention exposes it.)
			if status, ok := st.status[subID]; ok && status == dlvPending {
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

// PendingDeliveriesJSON returns every open delivery in the outboxes
// as a JSON array — the delivery relayer's whole work queue in one
// qeval. v1 adds the delivery economics per entry: rewardUgnot (the
// subscription's per-delivery reward), subBalance (its funded
// escrow) and funded (whether this delivery can pay its relayer:
// always true for self-hosted subscriptions with reward 0), so the
// daemon can skip unfunded deliveries instead of burning gas on
// "insufficient-balance" results.
func PendingDeliveriesJSON() string {
	var b strings.Builder
	b.WriteString("[")
	first := true
	for _, id := range outboxIDs {
		st := outbox[id]
		for _, subID := range topics[st.ev.Topic].subIDs {
			if status, ok := st.status[subID]; !ok || status != dlvPending {
				continue // not snapshotted for this event, or resolved
			}
			s := subs[subID]
			if s == nil {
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
			b.WriteString("\",\"rewardUgnot\":")
			b.WriteString(strconv.FormatInt(s.deliveryRewardUgnot, 10))
			b.WriteString(",\"subBalance\":")
			b.WriteString(strconv.FormatInt(s.balance, 10))
			b.WriteString(",\"funded\":")
			b.WriteString(strconv.FormatBool(s.deliveryRewardUgnot == 0 || s.balance >= s.deliveryRewardUgnot))
			b.WriteString("}")
		}
	}
	b.WriteString("]")
	return b.String()
}

// --- gnoweb rendering (the on-chain Control Center) ---
// Names and topics are slug-validated at write time, so interpolating
// them into markdown here is safe by construction. Payloads and other
// arbitrary text go through esc(), which also neutralizes the table
// separator and newlines so a payload cannot break a table's columns.

// esc escapes a string for safe inclusion in rendered markdown,
// including inside tables: &, <, >, the column separator |, and
// CR/LF (flattened to spaces).
func esc(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, "|", "&#124;")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return s
}

func deliveryStatusName(v uint8) string {
	switch v {
	case dlvDelivered:
		return "delivered"
	case dlvFailed:
		return "failed"
	default:
		return "pending"
	}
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
		activeSubs, quarantined := 0, 0
		for _, n := range topicNames {
			for _, subID := range topics[n].subIDs {
				if s := subs[subID]; s != nil {
					if s.quarantined {
						quarantined++
					} else {
						activeSubs++
					}
				}
			}
		}
		hist := make([]bool, 0, 20)
		for _, r := range historyBuf {
			hist = append(hist, r.Success)
		}
		if len(hist) > 20 {
			hist = hist[len(hist)-20:]
		}
		known, okInv := invariantStatus()
		svg := lib.ControlSVG(len(jobIDs), due, len(topicNames), activeSubs, quarantined, len(dlqBuf), TotalObligations(), known, okInv, hist)
		return "# axon v1 — keeper & event bus\n\n" +
			"![axon status](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")\n\n" +
			"- jobs: " + strconv.Itoa(len(jobIDs)) + " (" + strconv.Itoa(due) + " due & funded)\n" +
			"- topics: " + strconv.Itoa(len(topicNames)) + ", active subscriptions: " + strconv.Itoa(activeSubs) + ", quarantined: " + strconv.Itoa(quarantined) + "\n" +
			"- escrowed obligations: " + strconv.FormatInt(TotalObligations(), 10) + " ugnot\n" +
			"- dead letters: " + strconv.Itoa(len(dlqBuf)) + "\n\n" +
			navLinks()
	case path == "jobs":
		var b strings.Builder
		b.WriteString("# axon jobs\n\n")
		b.WriteString("| ID | Name | Phase | Balance | Reward | Execs | Failures | Actions |\n")
		b.WriteString("|---|---|---|---:|---:|---:|---|---|\n")
		for _, id := range jobIDs {
			j := jobs[id]
			ids := strconv.FormatUint(id, 10)
			b.WriteString("| " + ids + " | [" + j.name + "](" + webBase + ":job/" + ids + ") | " + jobPhase(j) +
				" | " + strconv.FormatInt(j.balance, 10) + " | " + strconv.FormatInt(j.rewardUgnot, 10) +
				" | " + strconv.Itoa(j.executions) + " | " + strconv.Itoa(j.failures) + "/" + strconv.Itoa(j.maxFailures) + " | " +
				helpLink("Fund", "FundJob", "&id="+ids) + " " + helpLink("Execute", "ExecuteJob", "&id="+ids) + " |")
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
		ids := strconv.FormatUint(j.id, 10)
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
		b.WriteString("\n- allowed relayers: ")
		b.WriteString(strconv.Itoa(len(j.allowRelayers)))
		b.WriteString("\n- ready now: ")
		b.WriteString(strconv.FormatBool(ready))
		if ready {
			b.WriteString(" (payload: ")
			b.WriteString(esc(payload))
			b.WriteString(")")
		}
		b.WriteString("\n\nActions: ")
		b.WriteString(helpLink("Fund", "FundJob", "&id="+ids))
		b.WriteString(" · ")
		b.WriteString(helpLink("Execute", "ExecuteJob", "&id="+ids))
		b.WriteString(" · ")
		if j.paused {
			b.WriteString(helpLink("Resume", "ResumeJob", "&id="+ids))
		} else {
			b.WriteString(helpLink("Pause", "PauseJob", "&id="+ids))
		}
		b.WriteString(" · ")
		b.WriteString(helpLink("Withdraw", "WithdrawJob", "&id="+ids))
		b.WriteString("\n\n")
		b.WriteString(navLinks())
		return b.String()
	case path == "topics":
		var b strings.Builder
		b.WriteString("# axon topics\n\n")
		b.WriteString("| Topic | Mode | Events | Subs | Active | Quarantined |\n")
		b.WriteString("|---|---|---:|---:|---:|---:|\n")
		for _, name := range topicNames {
			t := topics[name]
			active, quar := 0, 0
			for _, subID := range t.subIDs {
				if s := subs[subID]; s != nil {
					if s.quarantined {
						quar++
					} else {
						active++
					}
				}
			}
			mode := "OPEN"
			if !t.openPublish {
				mode = "ACL"
			}
			b.WriteString("| " + t.name + " | " + mode + " | " + strconv.FormatUint(t.events, 10) +
				" | " + strconv.Itoa(len(t.subIDs)) + " | " + strconv.Itoa(active) + " | " + strconv.Itoa(quar) + " |\n")
		}
		b.WriteString("\n## subscriptions\n\n")
		b.WriteString("| Sub | Topic | Handler | Received | Failures | Quarantined | Balance | Reward/delivery | Actions |\n")
		b.WriteString("|---|---|---|---:|---|---:|---:|---:|---|\n")
		for _, name := range topicNames {
			t := topics[name]
			for _, subID := range t.subIDs {
				s := subs[subID]
				if s == nil {
					continue
				}
				sid := strconv.FormatUint(subID, 10)
				b.WriteString("| " + sid + " | " + t.name + " | " + s.handlerPath +
					" | " + strconv.FormatUint(s.received, 10) +
					" | " + strconv.Itoa(s.failures) + "/" + strconv.Itoa(s.maxFailures) +
					" | " + strconv.FormatBool(s.quarantined) +
					" | " + strconv.FormatInt(s.balance, 10) +
					" | " + strconv.FormatInt(s.deliveryRewardUgnot, 10) + " | " +
					helpLink("Fund", "FundSub", "&subID="+sid) + " " + helpLink("Reset Circuit", "ResetCircuit", "&subID="+sid) + " |\n")
			}
		}
		b.WriteString("\n")
		b.WriteString(navLinks())
		return b.String()
	case path == "outbox":
		var b strings.Builder
		b.WriteString("# axon outbox (most recent events)\n\n")
		b.WriteString("| Event | Topic | Source | Payload | Sub | Status | Action |\n")
		b.WriteString("|---|---|---|---|---|---|---|\n")
		start := 0
		if len(outboxIDs) > 20 {
			start = len(outboxIDs) - 20
		}
		for _, id := range outboxIDs[start:] {
			st := outbox[id]
			for _, subID := range topics[st.ev.Topic].subIDs {
				status, ok := st.status[subID]
				if !ok {
					continue
				}
				action := ""
				if status == dlvPending {
					action = helpLink("Deliver", "DeliverTo", "&eventID="+strconv.FormatUint(id, 10)+"&subID="+strconv.FormatUint(subID, 10))
				}
				b.WriteString("| " + strconv.FormatUint(id, 10) + " | " + st.ev.Topic + " | " + esc(st.ev.Source) +
					" | " + esc(st.ev.Payload) + " | " + strconv.FormatUint(subID, 10) +
					" | " + deliveryStatusName(status) + " | " + action + " |\n")
			}
		}
		b.WriteString("\n")
		b.WriteString(navLinks())
		return b.String()
	case path == "history":
		var b strings.Builder
		b.WriteString("# axon execution history\n\n")
		b.WriteString("| Height | Job | Keeper | Payload | Result |\n")
		b.WriteString("|---:|---|---|---|---|\n")
		for _, r := range historyBuf {
			name := "?"
			if j, ok := jobs[r.JobID]; ok {
				name = j.name
			}
			res := "success"
			if !r.Success {
				res = "FAILED"
			}
			b.WriteString("| " + strconv.FormatInt(r.Height, 10) + " | " + name + " | " + esc(r.Keeper) +
				" | " + esc(r.Payload) + " | " + res + " |\n")
		}
		b.WriteString("\n")
		b.WriteString(navLinks())
		return b.String()
	case path == "dlq":
		var b strings.Builder
		b.WriteString("# axon dead letters (last ")
		b.WriteString(strconv.Itoa(len(dlqBuf)))
		b.WriteString(")\n\n")
		b.WriteString("| Event | Sub | Topic | Source | Payload | Height | Action |\n")
		b.WriteString("|---|---|---|---|---|---:|---|\n")
		for _, e := range dlqBuf {
			b.WriteString("| " + strconv.FormatUint(e.EventID, 10) + " | " + strconv.FormatUint(e.SubID, 10) +
				" | " + e.Topic + " | " + esc(e.Source) + " | " + esc(e.Payload) +
				" | " + strconv.FormatInt(e.Height, 10) + " | " +
				helpLink("Reset Circuit", "ResetCircuit", "&subID="+strconv.FormatUint(e.SubID, 10)) + " |\n")
		}
		b.WriteString("\n")
		b.WriteString(navLinks())
		return b.String()
	}
	return "# axon\n\nunknown path: " + esc(path) + "\n"
}

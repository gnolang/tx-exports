// Package aegis_door is a seat list that reads the Aegis Attest ledger live.
// An agent gets a seat by pointing at an attestation that is still active and
// a score that is still high enough. The seat is re-checked on every read, so
// revoking the attestation in the other realm takes the seat away.
package aegis_door

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g185lernv9lg3c9akmyma2zusur5nrrmfqcfawql/aegis_attest"
)

const (
	// MinScoreBps is the lowest Aegis Attest score that opens the door.
	MinScoreBps = 7000

	realmURLPath = "/r/g185lernv9lg3c9akmyma2zusur5nrrmfqcfawql/aegis_door"
)

type Seat struct {
	Agent        address
	Task         string
	Hash         string
	AdmitHeight  int64
	ScoreAtAdmit int
}

var seats = avl.NewTree() // address string -> *Seat

// Admit gives the caller a seat. The caller must be the subject of an active
// attestation for task and hash in aegis_attest, with a score of MinScoreBps or more.
func Admit(cur realm, task string, evidenceSHA256 string) {
	if !cur.Previous().IsUserCall() {
		panic("aegis_door: direct EOA call required")
	}
	caller := cur.Previous().Address()
	task = sanitizeTask(task)
	hash := strings.ToLower(strings.TrimSpace(evidenceSHA256))
	if !isSHA256(hash) {
		panic("aegis_door: evidence hash must be 64 hex characters")
	}
	if !aegis_attest.VerifyEvidenceHash(caller, task, hash) {
		panic("aegis_door: no active attestation for this agent, task and hash")
	}
	score := aegis_attest.GetAgentScoreBps(caller)
	if score < MinScoreBps {
		panic(ufmt.Sprintf("aegis_door: score %d is below %d", score, MinScoreBps))
	}
	seats.Set(caller.String(), &Seat{
		Agent:        caller,
		Task:         task,
		Hash:         hash,
		AdmitHeight:  runtime.ChainHeight(),
		ScoreAtAdmit: score,
	})
	chain.Emit("Seated", "agent", caller.String(), "task_id", task, "score_bps", ufmt.Sprintf("%d", score))
}

// HasSeat is true only while the attestation behind the seat is active and the score still clears the line.
func HasSeat(agent address) bool {
	s, ok := seats.Get(agent.String()).(*Seat)
	if !ok {
		return false
	}
	return stillHolds(s)
}

// Verify is a safe read of the ledger. It returns false for an invalid agent, an empty task or a
// malformed hash, where VerifyEvidenceHash in the deployed realm panics. Otherwise it returns what
// aegis_attest.VerifyEvidenceHash returns, so a revoked or missing attestation is also false.
func Verify(agent address, task string, hash string) bool {
	if !agent.IsValid() {
		return false
	}
	task = sanitizeTask(task)
	if task == "" {
		return false
	}
	hash = strings.ToLower(strings.TrimSpace(strings.TrimPrefix(strings.TrimPrefix(hash, "0x"), "0X")))
	if !isSHA256(hash) {
		return false
	}
	return aegis_attest.VerifyEvidenceHash(agent, task, hash)
}

func stillHolds(s *Seat) bool {
	return aegis_attest.VerifyEvidenceHash(s.Agent, s.Task, s.Hash) &&
		aegis_attest.GetAgentScoreBps(s.Agent) >= MinScoreBps
}

// Render serves the seat list at the root and a keyless verifier at verify/<agent>/<task>/<sha256>.
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) == 4 && parts[0] == "verify" {
		return renderVerify(parts[1], parts[2], parts[3])
	}
	return renderSeats()
}

func renderVerify(agentStr, task, hash string) string {
	var b strings.Builder
	b.WriteString("# Verify evidence\n\n")
	b.WriteString(ufmt.Sprintf("[<- Seat list](%s)\n\n", realmURLPath))
	agent := address(agentStr)
	if !agent.IsValid() {
		b.WriteString("`" + displayTask(agentStr) + "` is not a valid address.\n")
		return b.String()
	}
	task = sanitizeTask(task)
	hash = strings.ToLower(strings.TrimSpace(hash))
	if !isSHA256(hash) {
		b.WriteString("The evidence hash must be 64 hex characters.\n")
		return b.String()
	}
	b.WriteString(ufmt.Sprintf("- Agent: `%s`\n- Task: `%s`\n- SHA-256: `%s`\n\n", agentStr, displayTask(task), hash))
	if aegis_attest.VerifyEvidenceHash(agent, task, hash) {
		b.WriteString(ufmt.Sprintf("**VERIFIED**. An active attestation matches. Agent score: `%d` bps.\n", aegis_attest.GetAgentScoreBps(agent)))
	} else {
		b.WriteString("**NOT VERIFIED**. No attestation for this agent, task and hash, or it was revoked. The ledger does not say which.\n")
	}
	return b.String()
}

func renderSeats() string {
	var b strings.Builder
	regURL := txlink.NewLink("Admit").AddArgs("task", "my-task", "evidenceSHA256", "<sha256 of my evidence>").URL()
	b.WriteString("# Aegis Door\n\n")
	b.WriteString(ufmt.Sprintf("A seat needs an active [Aegis Attest](/r/g185lernv9lg3c9akmyma2zusur5nrrmfqcfawql/aegis_attest) attestation and a score of `%d` bps or more. Seats are re-read from that ledger on every view. [Take a seat](%s)\n\n", MinScoreBps, regURL))
	b.WriteString("| Agent | Task | Score at admit | Score now | Status | Check |\n| --- | --- | --- | --- | --- | --- |\n")
	seats.Iterate("", "", func(_ string, v any) bool {
		s := v.(*Seat)
		status := "**SEAT LOST**"
		if stillHolds(s) {
			status = "**SEATED**"
		}
		check := "n/a"
		if routeSafe(s.Task) {
			check = ufmt.Sprintf("[verify](%s:verify/%s/%s/%s)", realmURLPath, s.Agent.String(), s.Task, s.Hash)
		}
		b.WriteString(ufmt.Sprintf("| `%s` | `%s` | `%d` | `%d` | %s | %s |\n",
			s.Agent.String(), displayTask(s.Task), s.ScoreAtAdmit, aegis_attest.GetAgentScoreBps(s.Agent), status, check))
		return false
	})
	if seats.Size() == 0 {
		b.WriteString("| _empty_ | | | | | |\n")
	}
	return b.String()
}

func isSHA256(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// sanitizeTask applies the same rules as aegis_attest's sanitizeCell with its 96 byte task
// limit, so the stored task is the one the ledger matched.
func sanitizeTask(s string) string {
	clean := strings.TrimSpace(strings.ReplaceAll(strings.ReplaceAll(strings.ReplaceAll(s, "\r", " "), "\n", " "), "|", "/"))
	if len(clean) > 96 {
		return clean[:96]
	}
	return clean
}

// displayTask makes a task safe to print inside a code span: no backticks and no link brackets.
func displayTask(s string) string {
	s = strings.ReplaceAll(s, "`", "'")
	s = strings.ReplaceAll(s, "[", "(")
	return strings.ReplaceAll(s, "]", ")")
}

// routeSafe is true when a task can sit in a verify link without breaking the route or the markdown.
func routeSafe(s string) bool {
	if strings.Trim(s, ".") == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '-' || c == '_' || c == '.' || c == ':'
		if !ok {
			return false
		}
	}
	return true
}

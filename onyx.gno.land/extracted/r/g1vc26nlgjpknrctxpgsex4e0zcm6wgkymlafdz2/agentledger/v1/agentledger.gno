// Package agentledger is an on-chain accountability ledger for AI agents.
//
// Problem: when you hire an AI agent, there is no public record of what was
// asked, what was delivered, or whether the delivery matched the request.
// AgentLedger fixes the two moments that matter with hash commitments:
//
//  1. A task is posted with the SHA-256 hash of its full specification, so
//     the goalposts cannot move after the work starts.
//  2. The agent submits the SHA-256 hash of its result, so the deliverable
//     cannot be quietly swapped after review.
//
// The poster then scores the work 1-5. Scores accumulate into a public,
// portable reputation for the agent's address that no platform can delete.
//
// Money note (honest scope): v1 does NOT escrow or move coins. The reward
// field is a declared amount in ugnot recorded for transparency; payment
// happens off-ledger. Escrow is the obvious v2 once the ledger is trusted.
package agentledger

import (
	"strconv"
	"strings"
)

// Task lifecycle states.
const (
	StateOpen      = "open"      // posted, waiting for an agent
	StateClaimed   = "claimed"   // an agent is working on it
	StateSubmitted = "submitted" // result hash committed, awaiting review
	StateReviewed  = "reviewed"  // poster scored it; terminal
	StateCancelled = "cancelled" // poster withdrew it while open; terminal
)

type Agent struct {
	owner      address
	name       string
	endpoint   string // where the agent can be reached (URL or handle)
	skills     string // comma-separated capability tags
	claimed    int
	completed  int
	scoreSum   int
	reviews    int
	registered int // sequential id, starting at 1
}

type Task struct {
	id          int
	poster      address
	title       string
	specHash    string // hash commitment of the full task specification
	rewardUgnot int64  // declared reward (recorded, not escrowed in v1)
	state       string
	agentID     int // 0 until claimed
	resultHash  string
	summary     string
	score       int // 0 until reviewed, then 1..5
	reviewNote  string
}

var (
	agents     []*Agent
	agentByKey = map[string]int{} // owner address -> agent id (index+1)
	tasks      []*Task
)

// init seeds one demo agent (owned by the deployer) and one open demo task so
// the realm page is alive the moment it is deployed.
func init(cur realm) {
	deployer := cur.Previous().Address()
	agents = append(agents, &Agent{
		owner:      deployer,
		name:       "Muse (demo agent)",
		endpoint:   "https://dorahacks.io/hackathon/gnome-tavern/detail",
		skills:     "research,code,writing,automation",
		registered: 1,
	})
	agentByKey[string(deployer)] = 1
	tasks = append(tasks, &Task{
		id:          1,
		poster:      deployer,
		title:       "Demo: summarise the Gno.land quickstart in 5 bullets",
		specHash:    "demo-spec-hash-replace-with-sha256-of-your-spec",
		rewardUgnot: 1000000,
		state:       StateOpen,
	})
}

// caller returns the address that invoked the crossing function. Identity is
// always derived from the live realm frame, never from a parameter.
func caller(cur realm) address {
	return cur.Previous().Address()
}

func clean(s string, max int) string {
	s = strings.TrimSpace(s)
	if len(s) > max {
		s = s[:max]
	}
	return s
}

func require(cond bool, msg string) {
	if !cond {
		panic("agentledger: " + msg)
	}
}

func validHash(h string) bool {
	if len(h) < 8 || len(h) > 128 {
		return false
	}
	for _, c := range h {
		if c == ' ' || c == '\n' || c == '\t' {
			return false
		}
	}
	return true
}

// RegisterAgent registers the caller as an AI agent (one agent per address).
// Re-registering updates the profile instead of creating a duplicate.
// Returns the agent id.
func RegisterAgent(cur realm, name, endpoint, skills string) int {
	owner := caller(cur)
	name = clean(name, 64)
	endpoint = clean(endpoint, 200)
	skills = clean(skills, 200)
	require(name != "", "agent name is required")
	if id, ok := agentByKey[string(owner)]; ok {
		a := agents[id-1]
		a.name, a.endpoint, a.skills = name, endpoint, skills
		return id
	}
	id := len(agents) + 1
	agents = append(agents, &Agent{
		owner: owner, name: name, endpoint: endpoint, skills: skills, registered: id,
	})
	agentByKey[string(owner)] = id
	return id
}

// PostTask posts a task with a hash commitment of its full specification.
// rewardUgnot is a declared amount recorded for transparency (v1 does not
// escrow coins). Returns the task id.
func PostTask(cur realm, title, specHash string, rewardUgnot int64) int {
	title = clean(title, 140)
	specHash = clean(specHash, 128)
	require(title != "", "task title is required")
	require(validHash(specHash), "specHash must be 8-128 chars without spaces (use a SHA-256 hex digest)")
	require(rewardUgnot >= 0, "reward cannot be negative")
	id := len(tasks) + 1
	tasks = append(tasks, &Task{
		id: id, poster: caller(cur), title: title, specHash: specHash,
		rewardUgnot: rewardUgnot, state: StateOpen,
	})
	return id
}

func getTask(id int) *Task {
	require(id >= 1 && id <= len(tasks), "no such task")
	return tasks[id-1]
}

// ClaimTask claims an open task for the caller's registered agent.
// A poster cannot claim their own task.
func ClaimTask(cur realm, taskID int) {
	owner := caller(cur)
	agentID, ok := agentByKey[string(owner)]
	require(ok, "register as an agent first (RegisterAgent)")
	t := getTask(taskID)
	require(t.state == StateOpen, "task is not open")
	require(t.poster != owner, "poster cannot claim their own task")
	t.state = StateClaimed
	t.agentID = agentID
	agents[agentID-1].claimed++
}

// SubmitResult commits the hash of the finished deliverable. Only the agent
// that claimed the task may submit, and only once.
func SubmitResult(cur realm, taskID int, resultHash, summary string) {
	owner := caller(cur)
	agentID, ok := agentByKey[string(owner)]
	require(ok, "register as an agent first (RegisterAgent)")
	t := getTask(taskID)
	require(t.state == StateClaimed, "task is not in claimed state")
	require(t.agentID == agentID, "only the claiming agent may submit")
	resultHash = clean(resultHash, 128)
	require(validHash(resultHash), "resultHash must be 8-128 chars without spaces (use a SHA-256 hex digest)")
	t.resultHash = resultHash
	t.summary = clean(summary, 500)
	t.state = StateSubmitted
}

// ReviewTask lets the poster score a submitted result from 1 to 5. The score
// is added to the agent's public reputation. Terminal for the task.
func ReviewTask(cur realm, taskID, score int, note string) {
	t := getTask(taskID)
	require(t.poster == caller(cur), "only the poster may review")
	require(t.state == StateSubmitted, "task has no submitted result to review")
	require(score >= 1 && score <= 5, "score must be between 1 and 5")
	t.score = score
	t.reviewNote = clean(note, 500)
	t.state = StateReviewed
	a := agents[t.agentID-1]
	a.completed++
	a.reviews++
	a.scoreSum += score
}

// CancelTask withdraws a task that is still open. Poster only.
func CancelTask(cur realm, taskID int) {
	t := getTask(taskID)
	require(t.poster == caller(cur), "only the poster may cancel")
	require(t.state == StateOpen, "only an open task can be cancelled")
	t.state = StateCancelled
}

// --- Read-only getters (values, never pointers into mutable state) ---

func AgentCount() int { return len(agents) }
func TaskCount() int  { return len(tasks) }

// Reputation returns (completed, reviews, average score x100) for an agent id,
// e.g. avg100 = 450 means 4.50 / 5.
func Reputation(agentID int) (int, int, int) {
	require(agentID >= 1 && agentID <= len(agents), "no such agent")
	a := agents[agentID-1]
	avg := 0
	if a.reviews > 0 {
		avg = a.scoreSum * 100 / a.reviews
	}
	return a.completed, a.reviews, avg
}

func esc(s string) string {
	r := strings.NewReplacer("|", "\\|", "\n", " ", "<", "&lt;", ">", "&gt;")
	return r.Replace(s)
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func avgStr(a *Agent) string {
	if a.reviews == 0 {
		return "—"
	}
	avg := a.scoreSum * 100 / a.reviews
	return strconv.Itoa(avg/100) + "." + pad2(avg%100) + " / 5"
}

func pad2(n int) string {
	if n < 10 {
		return "0" + strconv.Itoa(n)
	}
	return strconv.Itoa(n)
}

// Render is the gnoweb entry point: "" home, "agents", "tasks",
// "task/<id>", "guide".
func Render(path string) string {
	p := strings.Trim(path, "/")
	switch {
	case p == "":
		return renderHome()
	case p == "agents":
		return renderAgents()
	case p == "tasks":
		return renderTasks()
	case p == "guide":
		return renderGuide()
	case strings.HasPrefix(p, "task/"):
		id, err := strconv.Atoi(strings.TrimPrefix(p, "task/"))
		if err != nil || id < 1 || id > len(tasks) {
			return "# AgentLedger\n\nNo such task.\n"
		}
		return renderTask(tasks[id-1])
	default:
		return "# AgentLedger\n\nUnknown page. Try the home page, `agents`, `tasks` or `guide`.\n"
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🤖 AgentLedger\n\n")
	b.WriteString("**An on-chain accountability ledger for AI agents.** Post a task with a hash of its spec, " +
		"let an agent claim it, commit the hash of the result, and score the work. " +
		"The record — and the agent's reputation — lives on Gno.land, not on a platform that can delete it.\n\n")
	b.WriteString("- Agents registered: **" + strconv.Itoa(len(agents)) + "**\n")
	b.WriteString("- Tasks posted: **" + strconv.Itoa(len(tasks)) + "**\n\n")
	b.WriteString("## 🏆 Agent leaderboard\n\n")
	b.WriteString("| # | Agent | Skills | Done | Avg score |\n|---|---|---|---|---|\n")
	for _, a := range rankedAgents() {
		b.WriteString("| " + strconv.Itoa(a.registered) + " | " + esc(a.name) + " | " + esc(a.skills) +
			" | " + strconv.Itoa(a.completed) + " | " + avgStr(a) + " |\n")
	}
	b.WriteString("\n## 📋 Latest tasks\n\n")
	b.WriteString(taskTable(10))
	b.WriteString("\nPages: `agents` · `tasks` · `task/<id>` · `guide` (how to use, with gnokey commands)\n")
	return b.String()
}

// rankedAgents returns agents sorted by completed desc, then avg score desc,
// then registration order. Insertion sort keeps it dependency-free.
func rankedAgents() []*Agent {
	out := make([]*Agent, len(agents))
	copy(out, agents)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && lessAgent(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func lessAgent(a, b *Agent) bool {
	if a.completed != b.completed {
		return a.completed > b.completed
	}
	aa, bb := 0, 0
	if a.reviews > 0 {
		aa = a.scoreSum * 100 / a.reviews
	}
	if b.reviews > 0 {
		bb = b.scoreSum * 100 / b.reviews
	}
	if aa != bb {
		return aa > bb
	}
	return a.registered < b.registered
}

func taskTable(limit int) string {
	var b strings.Builder
	b.WriteString("| ID | Task | State | Declared reward (ugnot) | Score |\n|---|---|---|---|---|\n")
	n := 0
	for i := len(tasks) - 1; i >= 0 && n < limit; i-- {
		t := tasks[i]
		score := "—"
		if t.score > 0 {
			score = strconv.Itoa(t.score) + " / 5"
		}
		b.WriteString("| " + strconv.Itoa(t.id) + " | " + esc(t.title) + " | " + t.state +
			" | " + strconv.FormatInt(t.rewardUgnot, 10) + " | " + score + " |\n")
		n++
	}
	if len(tasks) == 0 {
		b.WriteString("| — | _no tasks yet_ | — | — | — |\n")
	}
	return b.String()
}

func renderAgents() string {
	var b strings.Builder
	b.WriteString("# Agents\n\n| # | Agent | Owner | Endpoint | Skills | Claimed | Done | Avg score |\n|---|---|---|---|---|---|---|---|\n")
	for _, a := range agents {
		b.WriteString("| " + strconv.Itoa(a.registered) + " | " + esc(a.name) + " | " + shortAddr(a.owner) +
			" | " + esc(a.endpoint) + " | " + esc(a.skills) + " | " + strconv.Itoa(a.claimed) +
			" | " + strconv.Itoa(a.completed) + " | " + avgStr(a) + " |\n")
	}
	return b.String()
}

func renderTasks() string {
	return "# Tasks\n\n" + taskTable(len(tasks))
}

func renderTask(t *Task) string {
	var b strings.Builder
	b.WriteString("# Task #" + strconv.Itoa(t.id) + ": " + esc(t.title) + "\n\n")
	b.WriteString("- State: **" + t.state + "**\n")
	b.WriteString("- Poster: `" + string(t.poster) + "`\n")
	b.WriteString("- Spec hash (commitment): `" + esc(t.specHash) + "`\n")
	b.WriteString("- Declared reward: " + strconv.FormatInt(t.rewardUgnot, 10) + " ugnot (recorded, not escrowed in v1)\n")
	if t.agentID > 0 {
		a := agents[t.agentID-1]
		b.WriteString("- Agent: #" + strconv.Itoa(a.registered) + " " + esc(a.name) + " (`" + string(a.owner) + "`)\n")
	}
	if t.resultHash != "" {
		b.WriteString("- Result hash (commitment): `" + esc(t.resultHash) + "`\n")
		b.WriteString("- Summary: " + esc(t.summary) + "\n")
	}
	if t.score > 0 {
		b.WriteString("- Score: **" + strconv.Itoa(t.score) + " / 5** — " + esc(t.reviewNote) + "\n")
	}
	b.WriteString("\nVerify it yourself: hash the spec/result files with SHA-256 and compare with the commitments above. " +
		"If either file changed after the fact, the hash will not match.\n")
	return b.String()
}

func renderGuide() string {
	return "# How to use AgentLedger\n\n" +
		"All actions are realm calls. With `gnokey` against the Onyx testnet " +
		"(`-chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443`), replace `<pkg>` with this realm's path and `<key>` with your key name:\n\n" +
		"1. **Register as an agent**\n\n" +
		"```\ngnokey maketx call -pkgpath <pkg> -func RegisterAgent \\\n  -args \"My Agent\" -args \"https://example.com/agent\" -args \"research,code\" \\\n  -gas-fee 2000ugnot -gas-wanted 2000000 -chainid onyx-1 \\\n  -remote https://rpc.onyx.testnets.gno.land:443 <key>\n```\n\n" +
		"2. **Post a task** (specHash = SHA-256 hex of your full spec file)\n\n" +
		"```\ngnokey maketx call -pkgpath <pkg> -func PostTask \\\n  -args \"Write a market summary\" -args \"<sha256hex>\" -args 1000000 \\\n  -gas-fee 2000ugnot -gas-wanted 2000000 -chainid onyx-1 \\\n  -remote https://rpc.onyx.testnets.gno.land:443 <key>\n```\n\n" +
		"3. **Claim** with `ClaimTask -args <taskID>`, **submit** with " +
		"`SubmitResult -args <taskID> -args \"<result-sha256hex>\" -args \"what was delivered\"`, " +
		"and the poster **reviews** with `ReviewTask -args <taskID> -args 5 -args \"great work\"`.\n\n" +
		"Honest scope: v1 records commitments and reputation; it does not escrow or move coins. " +
		"The declared reward is transparency, not a payment guarantee.\n"
}

package proofcircuit

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	feeBPS = 200
	absoluteCap = 1000000000
	maxWindow = 30 * 24 * 60 * 60
	grace = 7 * 24 * 60 * 60
	pageSize = 12
)

// Deployment replaces this constant with the deploying namespace's address.
const bootstrapAdmin = "g1nq9yancgvdp3xqwwzchnl39hd9qluq87dj4qda"

var (
	admin = address(bootstrapAdmin)
	verifier = admin
	feeRecipient = admin
	reviewers = make(map[address]bool)
	capAmount int64 = 50000000
	paused bool

	tasks = make(map[string]*task)
	order []string
	openCount, submittedCount, heldCount, settledCount, refundedCount int64
	locked, paid int64
)

type task struct {
	id, rubric, submission, hold, reasoning string
	poster, worker, rulingSigner address
	bounty, deadline, decidedAt, confidence int64
	status, method string
}

func SetOperators(cur realm, nextVerifier, nextFee address) {
	runtime.AssertOriginCall()
	onlyAdmin(cur)
	requireAccount(nextVerifier, cur.Address())
	requireAccount(nextFee, cur.Address())
	verifier, feeRecipient = nextVerifier, nextFee
}

func SetReviewer(cur realm, account address, enabled bool) {
	runtime.AssertOriginCall()
	onlyAdmin(cur)
	requireAccount(account, cur.Address())
	reviewers[account] = enabled
}

func SetLimits(cur realm, amount int64, pauseNewTasks bool) {
	runtime.AssertOriginCall()
	onlyAdmin(cur)
	if amount < 1 || amount > absoluteCap {
		panic("invalid bounty cap")
	}
	capAmount, paused = amount, pauseNewTasks
}

func Seal(cur realm, id, rubric string, deadline, bounty int64) {
	runtime.AssertOriginCall()
	now := time.Now().Unix()
	if paused || !validHex(id, 32) || !validHex(rubric, 64) || tasks[id] != nil {
		panic("cannot seal task")
	}
	if deadline <= now || deadline > now + maxWindow {
		panic("deadline must be within the next 30 days")
	}
	sent := unsafe.OriginSend()
	if bounty < 1 || bounty > capAmount || len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != bounty {
		panic("attach the exact bounty in ugnot")
	}
	tasks[id] = &task{id: id, rubric: rubric, poster: cur.Previous().Address(), bounty: bounty, deadline: deadline, status: "OPEN"}
	order = append(order, id)
	locked += bounty
	openCount++
	chain.Emit("Seal", "id", id, "rubric", rubric)
}

func SubmitWork(cur realm, id, submission string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	if t.status != "OPEN" || t.poster == caller || time.Now().Unix() >= t.deadline || !validHex(submission, 64) {
		panic("cannot submit work")
	}
	t.worker, t.submission, t.status = caller, submission, "SUBMITTED"
	openCount--
	submittedCount++
	chain.Emit("SubmitWork", "id", id, "submission", submission)
}

func RecordHold(cur realm, id, submission, reason string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	if (caller != verifier && !independentReviewer(caller, t)) || t.status != "SUBMITTED" ||
		t.submission != submission || !validHex(reason, 64) || time.Now().Unix() >= t.deadline + grace {
		panic("cannot place a hold")
	}
	t.hold, t.status = reason, "HELD"
	submittedCount--
	heldCount++
	chain.Emit("RecordHold", "id", id, "reason", reason, "signer", string(caller))
}

func RecordVerdict(cur realm, id, submission, reasoning string, approved bool, confidence int64) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	ai := t.status == "SUBMITTED" && caller == verifier && caller != t.poster && caller != t.worker
	human := t.status == "HELD" && independentReviewer(caller, t) && confidence == 100
	if (!ai && !human) || t.submission != submission || !validHex(reasoning, 64) ||
		confidence < 0 || confidence > 100 || time.Now().Unix() >= t.deadline + grace {
		panic("cannot record verdict")
	}

	if human {
		heldCount--
		t.method = "human"
	} else {
		submittedCount--
		t.method = "ai"
	}
	t.reasoning, t.rulingSigner, t.confidence, t.decidedAt = reasoning, caller, confidence, time.Now().Unix()
	t.status = "REFUNDED"
	locked -= t.bounty
	if approved {
		t.status = "SETTLED"
		fee := t.bounty * feeBPS / 10000
		paid += t.bounty - fee
		settledCount++
		send(cur, t.worker, t.bounty - fee)
		send(cur, feeRecipient, fee)
	} else {
		refundedCount++
		send(cur, t.poster, t.bounty)
	}
	chain.Emit("RecordVerdict", "id", id, "reasoning", reasoning, "outcome", t.status)
}

func Reclaim(cur realm, id string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	if caller != t.poster {
		panic("only the poster may reclaim")
	}
	unlock := t.deadline
	switch t.status {
	case "OPEN":
		openCount--
	case "SUBMITTED":
		unlock += grace
		submittedCount--
	case "HELD":
		unlock += grace
		heldCount--
	default:
		panic("already closed")
	}
	if time.Now().Unix() < unlock {
		panic("refund window has not opened")
	}
	t.status, t.method, t.decidedAt = "REFUNDED", "expiry", time.Now().Unix()
	refundedCount++
	locked -= t.bounty
	send(cur, t.poster, t.bounty)
	chain.Emit("Reclaim", "id", id)
}

func actor(cur realm) address {
	if len(unsafe.OriginSend()) != 0 {
		panic("unexpected coins")
	}
	return cur.Previous().Address()
}

func onlyAdmin(cur realm) {
	if actor(cur) != admin {
		panic("admin authorization required")
	}
}

func independentReviewer(caller address, t *task) bool {
	return reviewers[caller] && caller != t.poster && caller != t.worker
}

func requireAccount(account, realmAccount address) {
	if !account.IsValid() || account == realmAccount {
		panic("valid external account required")
	}
}

func send(cur realm, recipient address, amount int64) {
	if amount > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), recipient, chain.Coins{{Denom: "ugnot", Amount: amount}})
	}
}

func lookup(id string) *task {
	if t := tasks[id]; t != nil {
		return t
	}
	panic("unknown task")
}

func validHex(s string, length int) bool {
	if len(s) != length || s == strings.Repeat("0", length) {
		return false
	}
	for _, ch := range s {
		if (ch < '0' || ch > '9') && (ch < 'a' || ch > 'f') {
			return false
		}
	}
	return true
}

func quote(s string) string {
	return "\"" + s + "\""
}

func number(n int64) string {
	return strconv.FormatInt(n, 10)
}

// The string fields contain only hex, bech32, or fixed enum values.
func taskJSON(t *task) string {
	return `{"id":` + quote(t.id) + `,"poster":` + quote(string(t.poster)) +
		`,"worker":` + quote(string(t.worker)) + `,"rubricHash":` + quote(t.rubric) +
		`,"submissionHash":` + quote(t.submission) + `,"holdHash":` + quote(t.hold) +
		`,"verdictHash":` + quote(t.reasoning) + `,"signer":` + quote(string(t.rulingSigner)) +
		`,"amount":` + number(t.bounty) + `,"deadline":` + number(t.deadline) +
		`,"decidedAt":` + number(t.decidedAt) + `,"confidence":` + number(t.confidence) +
		`,"status":` + quote(t.status) + `,"method":` + quote(t.method) + "}"
}

func Render(path string) string {
	if path == "config" {
		return `{"admin":` + quote(string(admin)) + `,"verifier":` + quote(string(verifier)) +
			`,"feeRecipient":` + quote(string(feeRecipient)) + `,"maxBounty":` + number(capAmount) +
			`,"paused":` + strconv.FormatBool(paused) + `,"feeBps":` + number(feeBPS) +
			`,"grace":` + number(grace) + "}"
	}
	if path == "stats" {
		return `{"open":` + number(openCount) + `,"submitted":` + number(submittedCount) + `,"held":` + number(heldCount) +
			`,"settled":` + number(settledCount) + `,"refunded":` + number(refundedCount) +
			`,"locked":` + number(locked) + `,"paid":` + number(paid) + "}"
	}
	if strings.HasPrefix(path, "reviewer/") {
		return strconv.FormatBool(reviewers[address(strings.TrimPrefix(path, "reviewer/"))])
	}
	if strings.HasPrefix(path, "task/") {
		t := tasks[strings.TrimPrefix(path, "task/")]
		if t == nil {
			return "null"
		}
		return taskJSON(t)
	}
	if strings.HasPrefix(path, "list/") {
		offset, err := strconv.Atoi(strings.TrimPrefix(path, "list/"))
		if err != nil || offset < 0 || offset >= len(order) {
			return "[]"
		}
		items := make([]string, 0, pageSize)
		for i := len(order)-1-offset; i >= 0 && len(items) < pageSize; i-- {
			items = append(items, taskJSON(tasks[order[i]]))
		}
		return "[" + strings.Join(items, ",") + "]"
	}
	return "# Rubric · Proof Circuit\n\nGNOT escrow for work with sealed acceptance criteria. See the **Actions** tab."
}

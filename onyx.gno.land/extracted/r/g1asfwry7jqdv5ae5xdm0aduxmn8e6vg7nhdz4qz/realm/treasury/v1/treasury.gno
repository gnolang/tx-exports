package treasury

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/access/v1"
	"gno.land/p/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/escrow/v1"
	"gno.land/p/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/timelock/v1"
	policy "gno.land/p/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/treasury/v1"
	"gno.land/r/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/project/v1"
)

const maxBalance int64 = 1<<63 - 1

type vault struct {
	available int64
	limit     int64
	period    int64
	delay     int64
	required  int
	reviewers []address
	budget    policy.Budget
	requests  map[string]*payment
	ids       []string
}

type payment struct {
	id       string
	creator  address
	to       address
	amount   int64
	digest   string
	deadline int64
	status   string
	votes    policy.ApprovalSet
	window   timelock.Window
}

var vaults = make(map[string]*vault)

func direct(cur realm, deposit bool) address {
	if !cur.Previous().IsUserCall() || (!deposit && len(unsafe.OriginSend()) > 0) {
		panic("expected direct wallet call")
	}
	return cur.Previous().Address()
}

func requireVault(id string) *vault {
	v := vaults[id]
	if v == nil {
		panic("project vault is unavailable")
	}
	return v
}

func Configure(cur realm, id, reviewers string, required int, limit, period, delay int64) {
	actor := direct(cur, false)
	if project.Access(id, actor) != "owner" || vaults[id] != nil {
		panic("only the project owner can establish a vault once")
	}
	if len(reviewers) == 0 || len(reviewers) > 32*41 || limit > escrow.MaxAmount ||
		period < 60 || period > 365*escrow.Day || delay < 0 || delay > 7*escrow.Day {
		panic("invalid vault parameters")
	}
	tokens := strings.Split(reviewers, ",")
	members := make([]address, 0, len(tokens))
	for _, token := range tokens {
		members = append(members, address(strings.TrimSpace(token)))
	}
	_, ok := policy.NewApprovalSet(members, required)
	budget, budgetOK := policy.NewBudget(limit, period, time.Now().Unix())
	if !ok || !budgetOK {
		panic("invalid wallet approvals or spending limit")
	}
	vaults[id] = &vault{
		limit: limit, period: period, delay: delay, required: required, reviewers: members,
		budget: budget, requests: make(map[string]*payment),
	}
	chain.Emit("VaultConfigured", "project", id, "required", strconv.Itoa(required))
}

func Deposit(cur realm, id string) {
	direct(cur, true)
	v := requireVault(id)
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 || sent[0].Amount > maxBalance-v.available {
		panic("deposit positive GNOT")
	}
	v.available += sent[0].Amount
	chain.Emit("VaultDeposited", "project", id, "ugnot", strconv.FormatInt(sent[0].Amount, 10))
}

func RequestPayment(cur realm, id, requestID string, recipient address, amount int64, digest string, deadline int64) {
	actor := direct(cur, false)
	v := requireVault(id)
	now := time.Now().Unix()
	if !project.HasRole(id, actor, access.Maintainer) {
		panic("only project maintainers can request payments")
	}
	if !access.ID(requestID) || v.requests[requestID] != nil || !recipient.IsValid() || recipient == cur.Address() ||
		amount <= 0 || amount > v.limit || amount > v.available || !access.Digest(digest) ||
		deadline <= now+v.delay || deadline > now+30*escrow.Day {
		panic("invalid payment request")
	}
	votes, ok := policy.NewApprovalSet(v.reviewers, v.required)
	if !ok {
		panic("vault approval policy is invalid")
	}
	v.requests[requestID] = &payment{id: requestID, creator: actor, to: recipient, amount: amount,
		digest: digest, deadline: deadline, status: "pending", votes: votes}
	v.ids = append(v.ids, requestID)
	chain.Emit("VaultPaymentRequested", "project", id, "request", requestID)
}

func findPayment(v *vault, key string) *payment {
	req := v.requests[key]
	if req == nil {
		panic("payment request is unavailable")
	}
	return req
}

func ApprovePayment(cur realm, id, requestID string) {
	actor := direct(cur, false)
	v := requireVault(id)
	req := findPayment(v, requestID)
	now := time.Now().Unix()
	if req.status != "pending" || now+v.delay >= req.deadline {
		panic("payment is closed for approval")
	}
	updated, ok := req.votes.Approve(actor)
	if !ok {
		panic("only eligible, distinct wallet approvals are accepted")
	}
	req.votes = updated
	if updated.Ready() {
		window, ok := timelock.Schedule(now, v.delay, req.deadline-now-v.delay)
		if !ok {
			panic("invalid execution window")
		}
		req.window, req.status = window, "approved"
	}
	chain.Emit("VaultPaymentApproved", "project", id, "request", requestID, "reviewer", string(actor))
}

func ExecutePayment(cur realm, id, requestID string) {
	direct(cur, false)
	v := requireVault(id)
	req := findPayment(v, requestID)
	now := time.Now().Unix()
	if req.status != "approved" || !req.window.Ready(now) || req.amount > v.available {
		panic("payment is not executable")
	}
	updated, ok := v.budget.Spend(now, req.amount)
	if !ok {
		panic("payment exceeds remaining period budget")
	}
	v.available -= req.amount
	v.budget, req.status = updated, "paid"
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), req.to, chain.NewCoins(chain.NewCoin("ugnot", req.amount)))
	chain.Emit("VaultPaymentExecuted", "project", id, "request", requestID, "recipient", string(req.to), "ugnot", strconv.FormatInt(req.amount, 10))
}

func CancelPayment(cur realm, id, requestID string) {
	actor := direct(cur, false)
	req := findPayment(requireVault(id), requestID)
	if req.status != "pending" || req.creator != actor {
		panic("only the requester can cancel an unapproved payment")
	}
	req.status = "cancelled"
	chain.Emit("VaultPaymentCancelled", "project", id, "request", requestID)
}

func quotedAddresses(addresses []address) string {
	members := make([]string, 0, len(addresses))
	for _, member := range addresses {
		members = append(members, strconv.Quote(string(member)))
	}
	return "[" + strings.Join(members, ",") + "]"
}

func Read(id string) string {
	v := vaults[id]
	if v == nil {
		return "null"
	}
	return `{"available":` + strconv.Quote(strconv.FormatInt(v.available, 10)) +
		`,"remaining":` + strconv.FormatInt(v.budget.Remaining(time.Now().Unix()), 10) +
		`,"limit":` + strconv.FormatInt(v.limit, 10) + `,"period":` + strconv.FormatInt(v.period, 10) +
		`,"delay":` + strconv.FormatInt(v.delay, 10) + `,"required":` + strconv.Itoa(v.required) +
		`,"reviewers":` + quotedAddresses(v.reviewers) + "}"
}

func Requests(id string, offset int) string {
	v := vaults[id]
	if v == nil || offset < 0 || offset >= len(v.ids) {
		return "[]"
	}
	results := make([]string, 0, 20)
	now := time.Now().Unix()
	for i := len(v.ids) - 1 - offset; i >= 0 && len(results) < 20; i-- {
		req := v.requests[v.ids[i]]
		status := req.status
		if (status == "pending" || status == "approved") && now >= req.deadline {
			status = "expired"
		}
		results = append(results, `{"id":`+strconv.Quote(req.id)+`,"creator":`+strconv.Quote(string(req.creator))+
			`,"recipient":`+strconv.Quote(string(req.to))+`,"amount":`+strconv.FormatInt(req.amount, 10)+
			`,"digest":`+strconv.Quote(req.digest)+`,"deadline":`+strconv.FormatInt(req.deadline, 10)+
			`,"approvals":`+quotedAddresses(req.votes.Voters())+`,"status":`+strconv.Quote(status)+
			`,"opens":`+strconv.FormatInt(req.window.Opens(), 10)+"}")
	}
	return "[" + strings.Join(results, ",") + "]"
}

func Overview(id string, offset int) string {
	return `{"vault":` + Read(id) + `,"payments":` + Requests(id, offset) + "}"
}

func Render(id string) string {
	return "# Realm Treasury\n\nUse the Realm console to review project vaults, approvals, and payments."
}

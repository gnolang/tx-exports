// Package guardrail is Guardrail, a spending-policy registry on Gno.land.
//
// An owner (a person, a DAO, or the operator of an automated agent) registers
// a named policy: a per-payment cap, a budget per block window, a cooldown
// between payments, an allow list and a block list of recipients, an expiry
// height and a pause switch. Anyone can Check a proposed payment against a
// policy and get a stable reason code back; the owner or a delegated operator
// (a bot, a multisig, another realm) calls Spend to record a payment that
// passed, which meters the budget and writes an activity-log line.
//
// Guardrail does not hold or move coins. It is the shared, inspectable source of
// truth that wallets, scripts, agents and other realms consult before they pay.
//
// The rules live in the pure package gno.land/p/g15j97euunvdrgyv9klk4jjv3h0x8n9kzcqsmxr9/guardrail2; this realm holds
// the state, the exported entry points and Render.
package guardrail2

import (
	"chain/runtime"
	"strconv"

	gr "gno.land/p/g15j97euunvdrgyv9klk4jjv3h0x8n9kzcqsmxr9/guardrail2"
	"gno.land/p/nt/avl/v0"
)

const (
	maxPoliciesPerOwner = 20
	logCap              = 25 // activity-log lines kept per policy (oldest are dropped)
)

// event is one activity-log line.
type event struct {
	Height int64
	By     address
	Kind   string // create, spend, denied, edit, lists, operator, pause, resume
	Text   string
}

type entry struct {
	P       *gr.Policy
	U       gr.Usage
	Allowed int
	Denied  int
	Log     []event
}

var (
	policies = avl.NewTree() // padded id -> *entry
	byOwner  = avl.NewTree() // owner address -> []int
	nextID   = 1
)

func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func get(id int) (*entry, bool) {
	v := policies.Get(key(id))
	if v == nil {
		return nil, false
	}
	return v.(*entry), true
}

func mustGet(id int) *entry {
	e, ok := get(id)
	if !ok {
		panic("no such policy")
	}
	return e
}

func mustOwn(e *entry, caller address) {
	if e.P.Owner != caller {
		panic("only the policy owner can do this")
	}
}

func (e *entry) note(h int64, by address, kind, text string) {
	e.Log = append(e.Log, event{Height: h, By: by, Kind: kind, Text: text})
	if len(e.Log) > logCap {
		e.Log = e.Log[len(e.Log)-logCap:]
	}
}

func fail(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// Create registers a policy owned by the caller and returns its id.
//
// denom is a coin denomination such as ugnot (informational: Guardrail meters
// numbers, it does not touch coins). Use 0 for any limit you do not want:
// perTx is the largest single payment; windowBlocks and windowMax together
// give a budget of windowMax per windowBlocks blocks (set both or neither);
// cooldown is the minimum number of blocks between two recorded payments;
// expiresAt is the last block height the policy applies at. allowCSV and
// blockCSV are comma-separated g1 addresses ("" for none); a non-empty allow
// list means only those recipients pass, and block always wins.
func Create(cur realm, name, denom string, perTx, windowBlocks, windowMax, cooldown, expiresAt int64, allowCSV, blockCSV string) int {
	caller := cur.Previous().Address()
	h := runtime.ChainHeight()
	n, err := gr.ValidateName(name)
	fail(err)
	fail(gr.ValidateDenom(denom))
	fail(gr.ValidateLimits(perTx, windowBlocks, windowMax, cooldown, expiresAt, h))
	allow, err := gr.ParseAddrList(allowCSV)
	fail(err)
	block, err := gr.ParseAddrList(blockCSV)
	fail(err)
	fail(gr.CheckDisjoint(allow, block))

	var mine []int
	if v := byOwner.Get(string(caller)); v != nil {
		mine = v.([]int)
	}
	if len(mine) >= maxPoliciesPerOwner {
		panic("an address can own at most 20 policies")
	}

	id := nextID
	nextID++
	e := &entry{P: &gr.Policy{
		ID: id, Owner: caller, Name: n, Denom: denom,
		PerTxMax: perTx, WindowBlocks: windowBlocks, WindowMax: windowMax,
		CooldownBlocks: cooldown, ExpiresAt: expiresAt,
		Allow: allow, Block: block, Version: 1, CreatedAt: h,
	}}
	e.note(h, caller, "create", "policy created")
	policies.Set(key(id), e)
	byOwner.Set(string(caller), append(mine, id))
	return id
}

// SetLimits replaces the numeric rules of policy id (owner only). Usage
// already recorded is kept. Same meaning as in Create.
func SetLimits(cur realm, id int, perTx, windowBlocks, windowMax, cooldown, expiresAt int64) {
	caller := cur.Previous().Address()
	h := runtime.ChainHeight()
	e := mustGet(id)
	mustOwn(e, caller)
	fail(gr.ValidateLimits(perTx, windowBlocks, windowMax, cooldown, expiresAt, h))
	p := e.P
	p.PerTxMax, p.WindowBlocks, p.WindowMax, p.CooldownBlocks, p.ExpiresAt = perTx, windowBlocks, windowMax, cooldown, expiresAt
	p.Version++
	e.note(h, caller, "edit", "limits changed (v"+strconv.Itoa(p.Version)+")")
}

// SetLists replaces the allow and block lists of policy id (owner only).
func SetLists(cur realm, id int, allowCSV, blockCSV string) {
	caller := cur.Previous().Address()
	h := runtime.ChainHeight()
	e := mustGet(id)
	mustOwn(e, caller)
	allow, err := gr.ParseAddrList(allowCSV)
	fail(err)
	block, err := gr.ParseAddrList(blockCSV)
	fail(err)
	fail(gr.CheckDisjoint(allow, block))
	e.P.Allow, e.P.Block = allow, block
	e.P.Version++
	e.note(h, caller, "lists", "allow list "+strconv.Itoa(len(allow))+", block list "+strconv.Itoa(len(block))+" (v"+strconv.Itoa(e.P.Version)+")")
}

// SetOperator lets operator (a g1 address: a bot, a multisig, a realm) record
// spends against policy id. An operator can never edit or pause the policy.
// Pass "" to remove the operator. Owner only.
func SetOperator(cur realm, id int, operator string) {
	caller := cur.Previous().Address()
	h := runtime.ChainHeight()
	e := mustGet(id)
	mustOwn(e, caller)
	if operator == "" {
		e.P.Operator = ""
		e.note(h, caller, "operator", "operator removed")
		return
	}
	list, err := gr.ParseAddrList(operator)
	fail(err)
	if len(list) != 1 {
		panic("give exactly one operator address")
	}
	e.P.Operator = list[0]
	e.note(h, caller, "operator", "operator set")
}

// Pause stops every payment under policy id until Resume (owner only).
func Pause(cur realm, id int) {
	caller := cur.Previous().Address()
	e := mustGet(id)
	mustOwn(e, caller)
	e.P.Paused = true
	e.note(runtime.ChainHeight(), caller, "pause", "paused")
}

// Resume lifts a Pause (owner only).
func Resume(cur realm, id int) {
	caller := cur.Previous().Address()
	e := mustGet(id)
	mustOwn(e, caller)
	e.P.Paused = false
	e.note(runtime.ChainHeight(), caller, "resume", "resumed")
}

// Spend records a payment of amount to recipient under policy id. Only the
// owner or the operator can call it. The payment is checked first: if it
// passes, the budget and cooldown are updated and "OK" is returned; if not,
// nothing is metered, the refusal is logged, and the reason code is returned
// (for example "OVER_WINDOW: 900 is above the 400 left in this window ..."),
// so the caller can show it to a person. Guardrail does not move coins: a
// wallet or agent should send them only when Spend returns "OK".
func Spend(cur realm, id int, recipient string, amount int64) string {
	caller := cur.Previous().Address()
	h := runtime.ChainHeight()
	e := mustGet(id)
	if caller != e.P.Owner && (e.P.Operator == "" || caller != e.P.Operator) {
		panic("only the policy owner or its operator can record spends")
	}
	v := gr.Evaluate(e.P, e.U, recipient, amount, h)
	line := strconv.FormatInt(amount, 10) + " " + e.P.Denom + " to " + short(recipient)
	if !v.Allowed {
		e.Denied++
		e.note(h, caller, "denied", line+" → "+v.Code)
		return v.String()
	}
	e.U = gr.Apply(e.P, e.U, amount, h)
	e.Allowed++
	e.note(h, caller, "spend", line+" → OK")
	return "OK"
}

// Check dry-runs a payment against policy id at the current height and returns
// "OK" or "CODE: detail". It records nothing, and anyone (or any realm) can
// call it. A missing policy gives "UNKNOWN_POLICY".
func Check(id int, recipient string, amount int64) string {
	e, ok := get(id)
	if !ok {
		return "UNKNOWN_POLICY"
	}
	return gr.Evaluate(e.P, e.U, recipient, amount, runtime.ChainHeight()).String()
}

// Status returns "ACTIVE", "PAUSED", "EXPIRED" or "UNKNOWN" for policy id.
func Status(id int) string {
	e, ok := get(id)
	if !ok {
		return "UNKNOWN"
	}
	return status(e, runtime.ChainHeight())
}

// Remaining returns what is left of policy id's window budget right now, or -1
// when the policy has no window (or does not exist).
func Remaining(id int) int64 {
	e, ok := get(id)
	if !ok {
		return -1
	}
	return gr.Remaining(e.P, e.U, runtime.ChainHeight())
}

func status(e *entry, h int64) string {
	switch {
	case e.P.Paused:
		return "PAUSED"
	case e.P.ExpiresAt != 0 && h > e.P.ExpiresAt:
		return "EXPIRED"
	}
	return "ACTIVE"
}

func short(s string) string {
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

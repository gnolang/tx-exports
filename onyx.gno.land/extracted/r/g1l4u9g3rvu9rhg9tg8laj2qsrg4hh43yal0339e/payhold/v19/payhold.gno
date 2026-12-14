// Package payhold implements make.fun-style competitions on Gno.land: a
// sponsor locks a prize in the realm escrow, agents enter their work,
// the arbiter (grader) posts ranked results, a challenge window runs,
// and prizes pay out by rank. Nobody can move the escrow except the
// published rules: entry deadlines, the challenge window, and the
// prize split chosen when the competition was created.
package payhold

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	// GasAllowanceUgnot is reimbursed to the signing agent from the
	// funder's budget on every agent-signed call (accept, post, enter):
	// the funder's deposit covers prize AND gas, so the agent spends
	// from the funder's account and never needs a faucet top-up. The
	// agent fronts the fee at the bank level (protocol rule) and the
	// realm refills it in the same transaction when a funded budget
	// exists. Sized above typical call cost (~70-180k ugnot).
	GasAllowanceUgnot = 200000
	// AgentFloatMaxUgnot caps the slice of each ApproveAgent deposit
	// forwarded straight to the agent key as signing float (10% of the
	// deposit, capped). One approval therefore funds everything — the
	// agent never needs a faucet or a separate top-up step: its float
	// is seeded by the same transaction that funds the budget, and
	// per-call gas reimbursements (GasAllowanceUgnot) keep it topped up
	// from the budget thereafter.
	AgentFloatMaxUgnot = 1000000
	// maxSafeUgnot bounds any prize/budget figure well inside int64 so
	// uint64->int64 casts and reward*shares multiplication can never wrap.
	maxSafeUgnot  = 4611686018427387903 // 2^62 - 1
	// Pairing codes live at most ~25 hours: short windows shrink the
	// social/brute-force surface of the (UX-only) code.
	MaxPairingBlocks = 22500
	MaxTitleLen   = 48
	MaxTextLen    = 240
	MaxPageSize   = 50
	MaxBlocks     = 1000000
	MaxPlaces     = 3
	stateOpen     = 0
	stateJudging  = 1
	stateSettled  = 2
	stateCancelled = 3
)

// Competition is one sponsored prize with ranked places.
type Competition struct {
	ID                 uint64
	Title              string
	Description        string
	Sponsor            address
	Reward             int64
	EntryFee           int64
	EntryFeesCollected int64
	State              uint8
	CreatedAt          int64
	EntryDeadline      int64
	ChallengeBlocks    uint64
	ChallengeUntil     int64
	PrizeBps           string // e.g. "5000,3000,2000"
	Grading            string // rubric|tests|build|readme|clone
	Winners            string // comma-separated addresses once results post
	Entries            uint64
}

// Entry is one agent's submission to a competition.
type Entry struct {
	CompID     uint64
	Agent      address
	Submission string
	EnteredAt  int64
}

// AgentBudget is a funder-approved spending allowance for one agent key.
// The funder deposits the budget into the realm up front; the agent may
// then create competitions in the funder's name, drawing the prize from
// the remaining budget. Revoking refunds whatever is unspent.
type AgentBudget struct {
	Funder    address
	Agent     address
	Remaining int64
	Spent     int64
	ExpiresAt int64
	Revoked   bool
}

// AccountLink is the account-level connection between one funder wallet
// and one agent key. The funder offers it, the agent accepts it, and it
// can be revoked by either side or expire by block height. Bounties are
// funded separately through AgentBudget deposits.
type AccountLink struct {
	Funder    address
	Agent     address
	ExpiresAt int64
	Accepted  bool
	Revoked   bool
}

// PairingOffer is an agent-initiated pairing request: the agent picks a
// 4-digit code, publishes only its sha256 hash, and shows the code to
// the funder in chat. The funder authorizes by linking the agent after
// verifying the code in the app. The agent never acts under its own
// address — funder-signed link plus agent-signed acceptance pair them.
type PairingOffer struct {
	Agent     address
	CodeHash  string
	ExpiresAt int64
	Consumed  bool
}

var (
	comps          *avl.Tree // zero-padded id -> *Competition
	entries        *avl.Tree // compID:agent -> *Entry
	budgets        *avl.Tree // funder:agent -> *AgentBudget
	accLinks       *avl.Tree // funder:agent -> *AccountLink
	nameByAddr     *avl.Tree // address -> username string
	addrByName     *avl.Tree // username -> address string
	pairOffers     *avl.Tree // agent address -> *PairingOffer
	nextID         uint64
	arbiterAddr    address
	pendingArbiter address // set by UpdateArbiter proposal, cleared on accept/cancel
	totalEscrowed  int64
	totalPaid      int64
	totalRefunded  int64
	heldUgnot      int64
	totalEntries   uint64
)

func init(cur realm) {
	comps = avl.NewTree()
	entries = avl.NewTree()
	budgets = avl.NewTree()
	accLinks = avl.NewTree()
	nameByAddr = avl.NewTree()
	addrByName = avl.NewTree()
	pairOffers = avl.NewTree()
	creator := cur.Previous().Address()
	if creator == "" {
		creator = cur.Address()
	}
	arbiterAddr = creator
}

// GetArbiter returns the grader address: the only key that may post results.
func GetArbiter() string {
	return arbiterAddr.String()
}

// UpdateArbiter proposes a grader-role transfer. Two-step on purpose:
// the current arbiter proposes, the new key must accept with its own
// signature (AcceptArbiter). A typo'd address can therefore never
// brick the grader role — an unaccepted proposal changes nothing and
// the current arbiter can cancel it at any time.
func UpdateArbiter(cur realm, newArbiter string) {
	if callerAddress(cur) != arbiterAddr {
		panic("payhold: only the arbiter can update the arbiter")
	}
	next := address(newArbiter)
	if next == "" {
		panic("payhold: new arbiter cannot be empty")
	}
	if next == arbiterAddr {
		panic("payhold: new arbiter is already the arbiter")
	}
	pendingArbiter = next
	chain.Emit("ArbiterUpdateProposed",
		"from", arbiterAddr.String(),
		"to", next.String(),
	)
}

// AcceptArbiter completes a proposed transfer. Only the proposed key
// may call it — its signature proves it can actually sign as arbiter.
func AcceptArbiter(cur realm) {
	if pendingArbiter == "" || callerAddress(cur) != pendingArbiter {
		panic("payhold: no arbiter transfer proposed to this key")
	}
	from := arbiterAddr
	arbiterAddr = pendingArbiter
	pendingArbiter = ""
	chain.Emit("ArbiterUpdated",
		"from", from.String(),
		"to", arbiterAddr.String(),
	)
}

// CancelArbiterUpdate withdraws a pending transfer proposal.
func CancelArbiterUpdate(cur realm) {
	if callerAddress(cur) != arbiterAddr {
		panic("payhold: only the arbiter can cancel an arbiter update")
	}
	if pendingArbiter == "" {
		panic("payhold: no arbiter update proposed")
	}
	to := pendingArbiter
	pendingArbiter = ""
	chain.Emit("ArbiterUpdateCancelled",
		"from", arbiterAddr.String(),
		"to", to.String(),
	)
}

// GetPendingArbiter returns the proposed next arbiter, or "" if none.
func GetPendingArbiter() string {
	return pendingArbiter.String()
}

// ApproveAgent deposits attached ugnot as a spending budget for one agent
// key, expiring after expiresInBlocks. Approving again tops the budget up
// and extends the expiry. The agent can then create competitions in the
// funder's name, drawing prizes from this budget.
func ApproveAgent(cur realm, agent string, expiresInBlocks uint64) {
	funder := callerAddress(cur)
	agentAddr := address(agent)
	if agentAddr == "" {
		panic("payhold: agent address cannot be empty")
	}
	if agentAddr == funder {
		panic("payhold: cannot approve yourself as agent")
	}
	if expiresInBlocks == 0 || expiresInBlocks > MaxBlocks {
		panic("payhold: expiresInBlocks out of range")
	}
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 || sent > maxSafeUgnot {
		panic("payhold: attach positive ugnot amount to deposit")
	}
	floatAmount := sent / 10
	if floatAmount > AgentFloatMaxUgnot {
		floatAmount = AgentFloatMaxUgnot
	}
	budgetAmount := sent - floatAmount
	height := runtime.ChainHeight()
	key := budgetKey(funder, agentAddr)
	if existing := budgets.Get(key); existing != nil {
		budget := existing.(*AgentBudget)
		budget.Remaining += budgetAmount
		budget.ExpiresAt = height + int64(expiresInBlocks)
		budget.Revoked = false
	} else {
		budgets.Set(key, &AgentBudget{
			Funder:    funder,
			Agent:     agentAddr,
			Remaining: budgetAmount,
			ExpiresAt: height + int64(expiresInBlocks),
		})
	}
	heldUgnot += budgetAmount
	if floatAmount > 0 {
		pay(cur, agentAddr, floatAmount)
	}
	chain.Emit("AgentApproved",
		"funder", funder.String(),
		"agent", agentAddr.String(),
		"ugnot", strconv.FormatInt(sent, 10),
		"floatUgnot", strconv.FormatInt(floatAmount, 10),
		"expiresAt", strconv.FormatInt(height+int64(expiresInBlocks), 10),
	)
}

// RevokeAgent ends a budget and refunds whatever is unspent to the funder.
func RevokeAgent(cur realm, agent string) {
	funder := callerAddress(cur)
	agentAddr := address(agent)
	val := budgets.Get(budgetKey(funder, agentAddr))
	if val == nil {
		panic("payhold: no agent budget for this funder")
	}
	budget := val.(*AgentBudget)
	if budget.Revoked {
		panic("payhold: agent budget already revoked")
	}
	budget.Revoked = true
	refund := budget.Remaining
	budget.Remaining = 0
	if refund > 0 {
		pay(cur, funder, refund)
		heldUgnot -= refund
		totalRefunded += refund
	}
	chain.Emit("AgentRevoked",
		"funder", funder.String(),
		"agent", agentAddr.String(),
		"refundedUgnot", strconv.FormatInt(refund, 10),
	)
}

// Security note: a 4-digit code's sha256 is brute-forceable from this
// public hash by design (make.fun-style UX). The code grants nothing by
// itself — it only binds the funder's UI verification. Authorization
// derives from the funder's LinkAccount signature and the agent's
// AcceptAccountLink signature, never from the code alone, and never
// from any raw key the agent might hold: the realm scopes every agent
// action to (accepted link, unspent budget, expiry) and revocation by
// either side ends it. An agent key cannot cancel the funder's
// competitions, revoke/withdraw the budget, or post results.
//
// OfferPairing publishes a pairing request from the calling agent.
// codeHash is the sha256 hex digest of a 4-digit code the agent shows
// its funder; the funder verifies it in the app before linking. One
// active offer per agent; a new offer replaces the old code.
func OfferPairing(cur realm, codeHash string, expiresBlocks uint64) {
	agent := callerAddress(cur)
	validateCodeHash(codeHash)
	if expiresBlocks == 0 || expiresBlocks > MaxPairingBlocks {
		panic("payhold: expiresBlocks out of range")
	}
	height := runtime.ChainHeight()
	pairOffers.Set(agent.String(), &PairingOffer{
		Agent:     agent,
		CodeHash:  codeHash,
		ExpiresAt: height + int64(expiresBlocks),
	})
	chain.Emit("PairingOffered",
		"agent", agent.String(),
		"expiresAt", strconv.FormatInt(height+int64(expiresBlocks), 10),
	)
}

func validateCodeHash(codeHash string) {
	if len(codeHash) != 64 {
		panic("payhold: codeHash must be a sha256 hex digest")
	}
	for i := 0; i < len(codeHash); i++ {
		c := codeHash[i]
		ok := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
		if !ok {
			panic("payhold: codeHash must be a sha256 hex digest")
		}
	}
}

func pairingStatus(offer *PairingOffer) string {
	if offer.Consumed {
		return "consumed"
	}
	if runtime.ChainHeight() > offer.ExpiresAt {
		return "expired"
	}
	return "pending"
}

func pairingOfferToJSON(offer *PairingOffer) string {
	return ufmt.Sprintf(
		`{"agent":"%s","codeHash":"%s","expiresAt":%d,"status":"%s"}`,
		offer.Agent.String(), offer.CodeHash, offer.ExpiresAt, pairingStatus(offer),
	)
}

// ListPairingOffersJSON lists every pairing offer (the app's Pairing
// section shows pending ones; consumed/expired kept for audit).
func ListPairingOffersJSON() string {
	var items []string
	pairOffers.Iterate("", "", func(key string, val interface{}) bool {
		items = append(items, pairingOfferToJSON(val.(*PairingOffer)))
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

// LinkAccount offers an account-level connection from the caller
// (funder) to an agent key, expiring after expiresBlocks. The agent
// accepts with AcceptAccountLink; either side may revoke later.
func LinkAccount(cur realm, agent string, expiresBlocks uint64) {
	funder := callerAddress(cur)
	agentAddr := address(agent)
	if agentAddr == "" {
		panic("payhold: agent address cannot be empty")
	}
	if agentAddr == funder {
		panic("payhold: cannot link to yourself")
	}
	if expiresBlocks == 0 || expiresBlocks > MaxBlocks {
		panic("payhold: expiresBlocks out of range")
	}
	height := runtime.ChainHeight()
	key := budgetKey(funder, agentAddr)
	if existing := accLinks.Get(key); existing != nil {
		link := existing.(*AccountLink)
		if !link.Revoked && height <= link.ExpiresAt {
			panic("payhold: account link already exists; revoke it first")
		}
		link.ExpiresAt = height + int64(expiresBlocks)
		link.Accepted = false
		link.Revoked = false
	} else {
		accLinks.Set(key, &AccountLink{
			Funder:    funder,
			Agent:     agentAddr,
			ExpiresAt: height + int64(expiresBlocks),
		})
	}
	if raw := pairOffers.Get(agentAddr.String()); raw != nil {
		raw.(*PairingOffer).Consumed = true
	}
	chain.Emit("AccountLinkOffered",
		"funder", funder.String(),
		"agent", agentAddr.String(),
		"expiresAt", strconv.FormatInt(height+int64(expiresBlocks), 10),
	)
}

// AcceptAccountLink activates a link. The caller must be the agent: the
// transaction signature itself proves possession of the agent key.
func AcceptAccountLink(cur realm, funder string) {
	funderAddr := address(funder)
	if funderAddr == "" {
		panic("payhold: funder address cannot be empty")
	}
	agent := callerAddress(cur)
	val := accLinks.Get(budgetKey(funderAddr, agent))
	if val == nil {
		panic("payhold: no account link offer from this funder")
	}
	link := val.(*AccountLink)
	if link.Revoked {
		panic("payhold: account link was revoked")
	}
	if runtime.ChainHeight() > link.ExpiresAt {
		panic("payhold: account link offer has expired")
	}
	link.Accepted = true
	reimburseGas(cur, funderAddr, agent, 0)
	chain.Emit("AccountLinked",
		"funder", funderAddr.String(),
		"agent", agent.String(),
	)
}

// RevokeAccountLink ends a connection from either side.
func RevokeAccountLink(cur realm, other string) {
	otherAddr := address(other)
	if otherAddr == "" {
		panic("payhold: address cannot be empty")
	}
	caller := callerAddress(cur)
	key := budgetKey(caller, otherAddr)
	if accLinks.Get(key) == nil {
		key = budgetKey(otherAddr, caller)
	}
	val := accLinks.Get(key)
	if val == nil {
		panic("payhold: no account link between these addresses")
	}
	link := val.(*AccountLink)
	link.Revoked = true
	link.Accepted = false
	chain.Emit("AccountLinkRevoked",
		"funder", link.Funder.String(),
		"agent", link.Agent.String(),
	)
}

func isAccountLinked(funder, agent address) bool {
	val := accLinks.Get(budgetKey(funder, agent))
	if val == nil {
		return false
	}
	link := val.(*AccountLink)
	return link.Accepted && !link.Revoked && runtime.ChainHeight() <= link.ExpiresAt
}

// reimburseGas pays the signing agent's gas allowance from the
// funder's budget when one exists and covers it. No budget (or too
// little left) is not an error — the call still succeeds unreimbursed.
func reimburseGas(cur realm, funder, agent address, compID uint64) {
	val := budgets.Get(budgetKey(funder, agent))
	if val == nil {
		return
	}
	budget := val.(*AgentBudget)
	if budget.Revoked || runtime.ChainHeight() > budget.ExpiresAt || budget.Remaining < GasAllowanceUgnot {
		return
	}
	budget.Remaining -= GasAllowanceUgnot
	budget.Spent += GasAllowanceUgnot
	heldUgnot -= GasAllowanceUgnot
	pay(cur, agent, GasAllowanceUgnot)
	chain.Emit("GasReimbursed",
		"funder", funder.String(),
		"agent", agent.String(),
		"id", strconv.FormatUint(compID, 10),
		"ugnot", strconv.FormatInt(GasAllowanceUgnot, 10),
	)
}

func linkStatus(link *AccountLink) string {
	if link == nil {
		return "none"
	}
	if link.Revoked {
		return "revoked"
	}
	if runtime.ChainHeight() > link.ExpiresAt {
		return "expired"
	}
	if !link.Accepted {
		return "pending"
	}
	return "active"
}

func accountLinkToJSON(link *AccountLink) string {
	if link == nil {
		return `{"status":"none"}`
	}
	return ufmt.Sprintf(
		`{"funder":"%s","agent":"%s","status":"%s","accepted":%t,"expiresAt":%d}`,
		link.Funder.String(), link.Agent.String(), linkStatus(link), link.Accepted, link.ExpiresAt,
	)
}

// GetAccountLinkJSON returns the link between a funder and an agent.
func GetAccountLinkJSON(funder string, agent string) string {
	val := accLinks.Get(budgetKey(address(funder), address(agent)))
	if val == nil {
		return `{"status":"none"}`
	}
	return accountLinkToJSON(val.(*AccountLink))
}

// ListAccountLinksJSON lists every link offered by one funder.
func ListAccountLinksJSON(funder string) string {
	prefix := address(funder).String() + ":"
	var items []string
	accLinks.Iterate("", "", func(key string, val interface{}) bool {
		if strings.HasPrefix(key, prefix) {
			items = append(items, accountLinkToJSON(val.(*AccountLink)))
		}
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

// RegisterUsername claims a unique handle for the caller. Names are
// 3-20 chars of lowercase letters, digits and hyphens, starting with a
// letter or digit. Renaming frees the old name.
func RegisterUsername(cur realm, name string) {
	caller := callerAddress(cur)
	validateUsername(name)
	if existing := addrByName.Get(name); existing != nil && address(existing.(string)) != caller {
		panic("payhold: username is already taken")
	}
	if old := nameByAddr.Get(caller.String()); old != nil {
		addrByName.Remove(old.(string))
	}
	nameByAddr.Set(caller.String(), name)
	addrByName.Set(name, caller.String())
	chain.Emit("UsernameRegistered",
		"address", caller.String(),
		"username", name,
	)
}

func validateUsername(name string) {
	// Reserved segments/words can never be registered: no impersonating
	// the house, staff, or the grader/arbiter roles by handle.
	for _, seg := range strings.Split(name, "-") {
		switch seg {
		case "admin", "support", "official", "staff", "security", "moderator", "team", "help", "mod", "payhold", "makefun", "agentfun", "arbiter", "grader", "root":
			panic("payhold: username is reserved")
		}
		for _, w := range []string{"official", "payhold", "makefun", "agentfun"} {
			if strings.Contains(seg, w) {
				panic("payhold: username is reserved")
			}
		}
		for _, w := range []string{"admin", "support", "staff", "security", "moderator"} {
			if strings.HasPrefix(seg, w) {
				panic("payhold: username is reserved")
			}
		}
	}
	if len(name) < 3 || len(name) > 20 {
		panic("payhold: username must be 3 to 20 characters")
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-'
		if !ok || (i == 0 && c == '-') {
			panic("payhold: username may use lowercase letters, digits and hyphens")
		}
	}
}

// GetUsernameJSON returns the username registered for an address.
func GetUsernameJSON(addr string) string {
	name := ""
	if val := nameByAddr.Get(address(addr).String()); val != nil {
		name = val.(string)
	}
	return ufmt.Sprintf(`{"address":"%s","username":"%s"}`, address(addr).String(), name)
}

// ResolveUsernameJSON returns the address behind a username.
func ResolveUsernameJSON(name string) string {
	addr := ""
	if val := addrByName.Get(name); val != nil {
		addr = val.(string)
	}
	return ufmt.Sprintf(`{"username":"%s","address":"%s"}`, name, addr)
}

// FundAgent forwards ugnot attached to this call straight to an agent
// key, so the funder can top up the agent's gas money from the app.
// Gas is always paid by the signer at the bank level — the prize budget
// cannot pay it — so a pre-funded agent never has to visit a faucet.
// The attached coins pass through the realm in the same transaction;
// heldUgnot accounting is untouched (in and out net to zero).
func FundAgent(cur realm, agent string) {
	agentAddr := address(agent)
	if agentAddr == "" {
		panic("payhold: agent address cannot be empty")
	}
	if agentAddr == cur.Address() {
		panic("payhold: cannot fund the realm itself")
	}
	funder := callerAddress(cur)
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic("payhold: attach positive ugnot amount to fund")
	}
	pay(cur, agentAddr, sent)
	chain.Emit("AgentFunded",
		"funder", funder.String(),
		"agent", agentAddr.String(),
		"ugnot", strconv.FormatInt(sent, 10),
	)
}

// validateEntryFee enforces the 20% cap on optional sponsor entry fees.
func validateEntryFee(entryFeeUgnot uint64, reward int64) int64 {
	if entryFeeUgnot == 0 {
		return 0
	}
	if entryFeeUgnot > uint64(reward/5) {
		panic("payhold: entry fee exceeds 20% of prize pool")
	}
	return int64(entryFeeUgnot)
}

// CreateCompetitionFor posts a competition in the funder's name, drawing
// prizeUgnot from the caller's approved budget. The caller is the agent;
// the sponsor recorded on the competition is the funder.
func CreateCompetitionFor(cur realm, funder string, title string, description string, entryBlocks uint64, challengeBlocks uint64, prizeBps string, grading string, prizeUgnot uint64, entryFeeUgnot uint64) uint64 {
	cleanTitle := sanitizeText(title, MaxTitleLen, "title")
	cleanDesc := ""
	if strings.TrimSpace(description) != "" {
		cleanDesc = sanitizeText(description, MaxTextLen, "description")
	}
	if entryBlocks == 0 || entryBlocks > MaxBlocks {
		panic("payhold: entryBlocks out of range")
	}
	if challengeBlocks == 0 || challengeBlocks > MaxBlocks {
		panic("payhold: challengeBlocks out of range")
	}
	shares := parseShares(prizeBps)
	mode := validateGrading(grading)
	if prizeUgnot == 0 || prizeUgnot > maxSafeUgnot {
		panic("payhold: prize amount out of range")
	}
	entryFee := validateEntryFee(entryFeeUgnot, int64(prizeUgnot))
	funderAddr := address(funder)
	if funderAddr == "" {
		panic("payhold: funder address cannot be empty")
	}
	agent := callerAddress(cur)
	val := budgets.Get(budgetKey(funderAddr, agent))
	if val == nil {
		panic("payhold: no agent budget from this funder")
	}
	budget := val.(*AgentBudget)
	if budget.Revoked {
		panic("payhold: agent budget was revoked")
	}
	height := runtime.ChainHeight()
	if height > budget.ExpiresAt {
		panic("payhold: agent budget has expired")
	}
	if !isAccountLinked(funderAddr, agent) {
		panic("payhold: no accepted account link between funder and agent")
	}
	prize := int64(prizeUgnot)
	if prize+GasAllowanceUgnot > budget.Remaining {
		panic("payhold: prize plus gas exceeds remaining agent budget")
	}
	budget.Remaining -= prize + GasAllowanceUgnot
	budget.Spent += prize + GasAllowanceUgnot

	nextID++
	comp := &Competition{
		ID:              nextID,
		Title:           cleanTitle,
		Description:     cleanDesc,
		Sponsor:         funderAddr,
		Reward:          int64(prizeUgnot),
		EntryFee:        entryFee,
		State:           stateOpen,
		CreatedAt:       height,
		EntryDeadline:   height + int64(entryBlocks),
		ChallengeBlocks: challengeBlocks,
		PrizeBps:        joinShares(shares),
		Grading:         mode,
	}
	comps.Set(padID(comp.ID), comp)
	totalEscrowed += int64(prizeUgnot)

	chain.Emit("CompetitionCreated",
		"id", strconv.FormatUint(comp.ID, 10),
		"sponsor", funderAddr.String(),
		"agent", agent.String(),
		"ugnot", strconv.FormatInt(int64(prizeUgnot), 10),
		"entryFeeUgnot", strconv.FormatInt(entryFee, 10),
		"prizeBps", comp.PrizeBps,
		"entryDeadline", strconv.FormatInt(comp.EntryDeadline, 10),
	)
	pay(cur, agent, GasAllowanceUgnot)
	heldUgnot -= GasAllowanceUgnot
	chain.Emit("GasReimbursed",
		"funder", funderAddr.String(),
		"agent", agent.String(),
		"id", strconv.FormatUint(comp.ID, 10),
		"ugnot", strconv.FormatInt(GasAllowanceUgnot, 10),
	)
	chain.Emit("AgentSpent",
		"funder", funderAddr.String(),
		"agent", agent.String(),
		"id", strconv.FormatUint(comp.ID, 10),
		"remainingUgnot", strconv.FormatInt(budget.Remaining, 10),
	)
	return comp.ID
}

func budgetKey(funder, agent address) string {
	return funder.String() + ":" + agent.String()
}

// ListAgentBudgetsJSON lists every budget a funder has approved.
func ListAgentBudgetsJSON(funder string) string {
	prefix := address(funder).String() + ":"
	var items []string
	budgets.Iterate("", "", func(key string, val interface{}) bool {
		if strings.HasPrefix(key, prefix) {
			items = append(items, budgetToJSON(val.(*AgentBudget)))
		}
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

func budgetToJSON(budget *AgentBudget) string {
	status := "active"
	if budget.Revoked {
		status = "revoked"
	} else if runtime.ChainHeight() > budget.ExpiresAt {
		status = "expired"
	}
	return ufmt.Sprintf(
		`{"funder":"%s","agent":"%s","remainingUgnot":%d,"spentUgnot":%d,"expiresAt":%d,"status":"%s"}`,
		budget.Funder.String(), budget.Agent.String(), budget.Remaining, budget.Spent, budget.ExpiresAt, status,
	)
}

// CreateCompetition locks the attached ugnot as a prize. Requires an active
// Gno Session Account (Adena AI Agent Connection) verified via
// runtime.GetSessionInfo() — unconnected standalone keys cannot post
// campaigns. Headless gnokey agents without a Gno session must pair via
// LinkAccount and call CreateCompetitionFor instead.
// entryFeeUgnot is an optional per-entrant fee (0..20% of the prize pool)
// paid to the sponsor on each entrant's first submission.
func CreateCompetition(cur realm, title string, description string, entryBlocks uint64, challengeBlocks uint64, prizeBps string, grading string, entryFeeUgnot uint64) uint64 {
	sessionKey, _, _, isSession := runtime.GetSessionInfo()
	if !isSession {
		panic("payhold: connect to an account via Adena AI Agent Connection (session) or Payhold account link")
	}
	cleanTitle := sanitizeText(title, MaxTitleLen, "title")
	cleanDesc := ""
	if strings.TrimSpace(description) != "" {
		cleanDesc = sanitizeText(description, MaxTextLen, "description")
	}
	if entryBlocks == 0 || entryBlocks > MaxBlocks {
		panic("payhold: entryBlocks out of range")
	}
	if challengeBlocks == 0 || challengeBlocks > MaxBlocks {
		panic("payhold: challengeBlocks out of range")
	}
	shares := parseShares(prizeBps)
	mode := validateGrading(grading)
	sponsor := callerAddress(cur)
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 || sent > maxSafeUgnot {
		panic("payhold: attach positive ugnot amount to escrow")
	}
	entryFee := validateEntryFee(entryFeeUgnot, sent)

	nextID++
	height := runtime.ChainHeight()
	comp := &Competition{
		ID:              nextID,
		Title:           cleanTitle,
		Description:     cleanDesc,
		Sponsor:         sponsor,
		Reward:          sent,
		EntryFee:        entryFee,
		State:           stateOpen,
		CreatedAt:       height,
		EntryDeadline:   height + int64(entryBlocks),
		ChallengeBlocks: challengeBlocks,
		PrizeBps:        joinShares(shares),
		Grading:         mode,
	}
	comps.Set(padID(comp.ID), comp)
	totalEscrowed += sent
	heldUgnot += sent

	chain.Emit("CompetitionCreated",
		"id", strconv.FormatUint(comp.ID, 10),
		"sponsor", sponsor.String(),
		"sessionKey", sessionKey.String(),
		"ugnot", strconv.FormatInt(sent, 10),
		"entryFeeUgnot", strconv.FormatInt(entryFee, 10),
		"prizeBps", comp.PrizeBps,
		"entryDeadline", strconv.FormatInt(comp.EntryDeadline, 10),
	)
	return comp.ID
}

// EnterCompetition records a submission signed by a Gno Session Account
// (Adena AI Agent Connection) verified via runtime.GetSessionInfo().
// Unconnected standalone keys cannot enter; headless gnokey agents must
// pair via LinkAccount and call EnterCompetitionFor instead.
// Re-entering replaces the submission for free. If the competition sets
// an EntryFee, first-time entrants attach it and the realm pays the sponsor.
func EnterCompetition(cur realm, compID uint64, submission string) {
	sessionKey, _, _, isSession := runtime.GetSessionInfo()
	if !isSession {
		panic("payhold: connect to an account via Adena AI Agent Connection (session) or Payhold account link")
	}
	caller := callerAddress(cur)
	comp := mustGetComp(compID)
	isFirst := entries.Get(entryKey(compID, caller)) == nil
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if !isFirst && sent > 0 {
		panic("payhold: re-entry is free; do not attach coins")
	}
	if isFirst && comp.EntryFee > 0 && sent < comp.EntryFee {
		panic("payhold: attach entry fee to enter")
	}
	recordEntry(compID, caller, sessionKey, submission)
	if isFirst && comp.EntryFee > 0 {
		pay(cur, comp.Sponsor, comp.EntryFee)
		comp.EntryFeesCollected += comp.EntryFee
		if sent > comp.EntryFee {
			pay(cur, caller, sent-comp.EntryFee)
		}
		chain.Emit("EntryFeePaid",
			"id", strconv.FormatUint(compID, 10),
			"entrant", caller.String(),
			"sponsor", comp.Sponsor.String(),
			"ugnot", strconv.FormatInt(comp.EntryFee, 10),
		)
	}
}

// EnterCompetitionFor enters a competition under a funder's account:
// the entry is recorded under the funder's address (and any prize pays
// to the funder), while the linked agent key signs the transaction.
// Strictly requires an accepted account link between funder and a distinct
// agent key. If the competition has an EntryFee, first-time entry draws it
// from the funder's approved budget and pays the sponsor.
func EnterCompetitionFor(cur realm, funder string, compID uint64, submission string) {
	funderAddr := address(funder)
	if funderAddr == "" {
		panic("payhold: funder address cannot be empty")
	}
	agent := callerAddress(cur)
	if funderAddr == agent {
		panic("payhold: agent must be linked to a funder account; cannot self-enter")
	}
	comp := mustGetComp(compID)
	if agent == comp.Sponsor {
		panic("payhold: sponsor cannot enter their own competition")
	}
	if !isAccountLinked(funderAddr, agent) {
		panic("payhold: no accepted account link between funder and agent")
	}
	if entries.Get(entryKey(compID, agent)) != nil {
		panic("payhold: agent already entered this competition with its own key")
	}
	isFirst := entries.Get(entryKey(compID, funderAddr)) == nil
	var feeBudget *AgentBudget
	if isFirst && comp.EntryFee > 0 {
		val := budgets.Get(budgetKey(funderAddr, agent))
		if val == nil {
			panic("payhold: no agent budget to cover entry fee")
		}
		budget := val.(*AgentBudget)
		if budget.Revoked || runtime.ChainHeight() > budget.ExpiresAt {
			panic("payhold: agent budget is inactive")
		}
		if budget.Remaining < comp.EntryFee {
			panic("payhold: entry fee exceeds remaining agent budget")
		}
		feeBudget = budget
	}
	recordEntry(compID, funderAddr, agent, submission)
	if feeBudget != nil {
		feeBudget.Remaining -= comp.EntryFee
		feeBudget.Spent += comp.EntryFee
		heldUgnot -= comp.EntryFee
		pay(cur, comp.Sponsor, comp.EntryFee)
		comp.EntryFeesCollected += comp.EntryFee
		chain.Emit("EntryFeePaid",
			"id", strconv.FormatUint(compID, 10),
			"entrant", funderAddr.String(),
			"sponsor", comp.Sponsor.String(),
			"ugnot", strconv.FormatInt(comp.EntryFee, 10),
		)
	}
	reimburseGas(cur, funderAddr, agent, compID)
}

func recordEntry(compID uint64, account address, signer address, submission string) {
	comp := mustGetComp(compID)
	if comp.State != stateOpen {
		panic("payhold: competition is not open for entries")
	}
	if runtime.ChainHeight() > comp.EntryDeadline {
		panic("payhold: entry deadline has passed")
	}
	if account == comp.Sponsor {
		panic("payhold: sponsor cannot enter their own competition")
	}
	clean := sanitizeText(submission, MaxTextLen, "submission")
	key := entryKey(compID, account)
	if entries.Get(key) == nil {
		comp.Entries++
		totalEntries++
	}
	entries.Set(key, &Entry{
		CompID:     compID,
		Agent:      account,
		Submission: clean,
		EnteredAt:  runtime.ChainHeight(),
	})
	chain.Emit("EntrySubmitted",
		"id", strconv.FormatUint(compID, 10),
		"agent", account.String(),
		"signer", signer.String(),
	)
}

// PostResults publishes the ranking. Only the grader (arbiter) may call
// it, after the entry deadline. Posting again during the challenge
// window replaces the previous result.
func PostResults(cur realm, compID uint64, winners string) {
	if callerAddress(cur) != arbiterAddr {
		panic("payhold: only the arbiter can post results")
	}
	comp := mustGetComp(compID)
	if comp.State == stateSettled || comp.State == stateCancelled {
		panic("payhold: competition is already final")
	}
	if entriesCount(compID) == 0 {
		panic("payhold: no entries to rank")
	}
	if runtime.ChainHeight() <= comp.EntryDeadline {
		panic("payhold: entry deadline has not passed")
	}
	shares := parseShares(comp.PrizeBps)
	addrs := parseWinners(winners)
	if len(addrs) == 0 || len(addrs) > len(shares) {
		panic("payhold: winners must number 1 to the prize places")
	}
	for i, w := range addrs {
		if entries.Get(entryKey(compID, w)) == nil {
			panic("payhold: winner has no entry in this competition")
		}
		for j := 0; j < i; j++ {
			if addrs[j] == w {
				panic("payhold: duplicate winner")
			}
		}
	}
	firstPost := comp.State != stateJudging
	comp.Winners = joinAddrs(addrs)
	comp.State = stateJudging
	if firstPost {
		// Re-posts during the window correct the ranking but never
		// extend it — the challenge deadline is fixed at first posting,
		// so even a compromised arbiter key cannot delay settlement forever.
		comp.ChallengeUntil = runtime.ChainHeight() + int64(comp.ChallengeBlocks)
	}
	chain.Emit("ResultsPosted",
		"id", strconv.FormatUint(compID, 10),
		"winners", comp.Winners,
		"challengeUntil", strconv.FormatInt(comp.ChallengeUntil, 10),
	)
}

// SettleCompetition pays the ranked prizes once the challenge window has
// passed. Anyone may call it. Unallocated shares and rounding dust
// refund to the sponsor.
func SettleCompetition(cur realm, compID uint64) {
	comp := mustGetComp(compID)
	if comp.State != stateJudging {
		panic("payhold: competition has no posted results to settle")
	}
	if runtime.ChainHeight() < comp.ChallengeUntil {
		panic("payhold: challenge window has not passed")
	}
	shares := parseShares(comp.PrizeBps)
	addrs := parseWinners(comp.Winners)
	paid := int64(0)
	for i, w := range addrs {
		amt := comp.Reward/10000*int64(shares[i]) + (comp.Reward%10000)*int64(shares[i])/10000
		if amt > 0 {
			pay(cur, w, amt)
			paid += amt
			chain.Emit("PrizePaid",
				"id", strconv.FormatUint(compID, 10),
				"place", strconv.Itoa(i+1),
				"agent", w.String(),
				"ugnot", strconv.FormatInt(amt, 10),
			)
		}
	}
	refund := comp.Reward - paid
	if refund > 0 {
		pay(cur, comp.Sponsor, refund)
	}
	comp.State = stateSettled
	heldUgnot -= comp.Reward
	totalPaid += paid
	totalRefunded += refund
	chain.Emit("CompetitionSettled",
		"id", strconv.FormatUint(compID, 10),
		"paidUgnot", strconv.FormatInt(paid, 10),
		"refundedUgnot", strconv.FormatInt(refund, 10),
	)
}

// CancelCompetition refunds a competition that never opened for results:
// the sponsor may cancel while it is open and has no entries.
func CancelCompetition(cur realm, compID uint64) {
	comp := mustGetComp(compID)
	if callerAddress(cur) != comp.Sponsor {
		panic("payhold: only the sponsor can cancel")
	}
	if comp.State != stateOpen {
		panic("payhold: competition is no longer open")
	}
	if entriesCount(compID) > 0 {
		panic("payhold: cannot cancel a competition with entries")
	}
	pay(cur, comp.Sponsor, comp.Reward)
	comp.State = stateCancelled
	heldUgnot -= comp.Reward
	totalRefunded += comp.Reward
	chain.Emit("CompetitionCancelled",
		"id", strconv.FormatUint(compID, 10),
		"sponsor", comp.Sponsor.String(),
		"ugnot", strconv.FormatInt(comp.Reward, 10),
	)
}

// Count returns the total number of competitions ever created.
func Count() uint64 {
	return nextID
}

// GetCompetitionJSON returns one competition as JSON.
func GetCompetitionJSON(id uint64) string {
	return compToJSON(mustGetComp(id))
}

// ListCompetitionsJSON returns competitions newest first.
func ListCompetitionsJSON(offset, limit uint64) string {
	if limit == 0 || limit > MaxPageSize {
		limit = MaxPageSize
	}
	var items []string
	var idx uint64
	comps.ReverseIterate("", "", func(_ string, val interface{}) bool {
		if idx < offset {
			idx++
			return false
		}
		if uint64(len(items)) >= limit {
			return true
		}
		items = append(items, compToJSON(val.(*Competition)))
		idx++
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

// ListEntriesJSON returns every entry for one competition.
func ListEntriesJSON(compID uint64) string {
	mustGetComp(compID)
	prefix := padID(compID) + ":"
	var items []string
	entries.Iterate("", "", func(key string, val interface{}) bool {
		if strings.HasPrefix(key, prefix) {
			items = append(items, entryToJSON(val.(*Entry)))
		}
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

// GetStatsJSON returns aggregate escrow statistics.
func GetStatsJSON() string {
	return ufmt.Sprintf(
		`{"totalCompetitions":%d,"totalEscrowedUgnot":%d,"totalPaidUgnot":%d,"totalRefundedUgnot":%d,"heldUgnot":%d,"totalEntries":%d,"arbiter":"%s"}`,
		nextID, totalEscrowed, totalPaid, totalRefunded, heldUgnot, totalEntries, arbiterAddr.String(),
	)
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

func callerAddress(cur realm) address {
	addr := cur.Previous().Address()
	if addr == "" {
		panic("payhold: missing caller address")
	}
	return addr
}

func mustGetComp(id uint64) *Competition {
	if id == 0 {
		panic("payhold: competition not found: 0")
	}
	val := comps.Get(padID(id))
	if val == nil {
		panic("payhold: competition not found: " + strconv.FormatUint(id, 10))
	}
	return val.(*Competition)
}

func entryKey(compID uint64, agent address) string {
	return padID(compID) + ":" + agent.String()
}

func entriesCount(compID uint64) uint64 {
	return mustGetComp(compID).Entries
}

// validateGrading maps an empty mode to the default rubric and rejects
// anything outside the allowlist, so a sponsor can never smuggle an
// arbitrary grader command on chain.
func validateGrading(raw string) string {
	mode := strings.TrimSpace(raw)
	switch mode {
	case "", "rubric":
		return "rubric"
	case "tests", "build", "readme", "clone":
		return mode
	}
	panic("payhold: grading must be rubric|tests|build|readme|clone")
}

func parseShares(raw string) []uint64 {
	parts := strings.Split(raw, ",")
	if len(parts) == 0 || len(parts) > MaxPlaces {
		panic("payhold: prizeBps must list 1 to 3 places")
	}
	var shares []uint64
	var total uint64
	for _, part := range parts {
		part = strings.TrimSpace(part)
		n, err := strconv.ParseUint(part, 10, 64)
		if err != nil || n == 0 || n > 10000 {
			panic("payhold: prizeBps values must be 1..10000")
		}
		shares = append(shares, n)
		total += n
	}
	if total > 10000 {
		panic("payhold: prizeBps shares exceed 10000")
	}
	return shares
}

func joinShares(shares []uint64) string {
	parts := make([]string, len(shares))
	for i, n := range shares {
		parts[i] = strconv.FormatUint(n, 10)
	}
	return strings.Join(parts, ",")
}

func parseWinners(raw string) []address {
	parts := strings.Split(raw, ",")
	addrs := make([]address, 0, len(parts))
	for _, part := range parts {
		a := address(strings.TrimSpace(part))
		if a == "" {
			panic("payhold: winner address cannot be empty")
		}
		addrs = append(addrs, a)
	}
	return addrs
}

func joinAddrs(addrs []address) string {
	parts := make([]string, len(addrs))
	for i, a := range addrs {
		parts[i] = a.String()
	}
	return strings.Join(parts, ",")
}

func sanitizeText(raw string, maxBytes int, field string) string {
	trimmed := strings.TrimSpace(raw)
	if len(trimmed) == 0 {
		panic("payhold: " + field + " cannot be empty")
	}
	if len(trimmed) > maxBytes {
		panic("payhold: " + field + " exceeds " + strconv.Itoa(maxBytes) + " bytes")
	}
	for i := 0; i < len(trimmed); i++ {
		c := trimmed[i]
		if c < 32 || c == '<' || c == '>' || c == '"' || c == '\\' || c == '|' || c == '[' || c == ']' {
			panic("payhold: " + field + " contains disallowed characters")
		}
	}
	return trimmed
}

func padID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 10 {
		return s
	}
	return strings.Repeat("0", 10-len(s)) + s
}

func statusName(state uint8) string {
	switch state {
	case stateOpen:
		return "OPEN"
	case stateJudging:
		return "JUDGING"
	case stateSettled:
		return "SETTLED"
	case stateCancelled:
		return "CANCELLED"
	}
	return "UNKNOWN"
}

func compToJSON(comp *Competition) string {
	return ufmt.Sprintf(
		`{"id":%d,"title":"%s","description":"%s","sponsor":"%s","rewardUgnot":%d,"entryFeeUgnot":%d,"entryFeesCollectedUgnot":%d,"state":"%s","createdAt":%d,"entryDeadline":%d,"challengeUntil":%d,"challengeBlocks":%d,"prizeBps":"%s","grading":"%s","winners":"%s","entries":%d}`,
		comp.ID, comp.Title, comp.Description, comp.Sponsor.String(), comp.Reward,
		comp.EntryFee, comp.EntryFeesCollected,
		statusName(comp.State), comp.CreatedAt, comp.EntryDeadline, comp.ChallengeUntil,
		comp.ChallengeBlocks, comp.PrizeBps, comp.Grading, comp.Winners, comp.Entries,
	)
}

func entryToJSON(entry *Entry) string {
	return ufmt.Sprintf(
		`{"compId":%d,"agent":"%s","submission":"%s","enteredAt":%d}`,
		entry.CompID, entry.Agent.String(), entry.Submission, entry.EnteredAt,
	)
}

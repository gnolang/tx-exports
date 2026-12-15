// Package payhold (v20) is the upgradeable logic realm for Payhold.
// All persistent state and escrowed GNOT live in the permanent store realm
// (gno.land/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/payhold/store).
// Future logic upgrades deploy a new version and call store.SetLogic without
// losing any competitions, entries, usernames, links, budgets, or escrow.
package payhold

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/payhold/store"
)

const (
	GasAllowanceUgnot  = 400000
	AgentFloatMaxUgnot = 1000000
	maxSafeUgnot       = 4611686018427387903 // 2^62 - 1
	MaxPairingBlocks   = 22500
	MaxTitleLen        = 48
	MaxTextLen         = 240
	MaxPageSize        = 50
	MaxBlocks          = 1000000
	MaxPlaces          = 3
)

// GetArbiter returns the grader address: the only key that may post results.
func GetArbiter() string {
	return store.GetArbiter().String()
}

// GetPendingArbiter returns the proposed next arbiter, or empty if none.
func GetPendingArbiter() string {
	return store.GetPendingArbiter().String()
}

// UpdateArbiter proposes a two-step grader-role transfer.
func UpdateArbiter(cur realm, newArbiter string) {
	if callerAddress(cur) != store.GetArbiter() {
		panic("payhold: only the arbiter can update the arbiter")
	}
	next := address(newArbiter)
	if next == "" {
		panic("payhold: new arbiter cannot be empty")
	}
	if next == store.GetArbiter() {
		panic("payhold: new arbiter is already the arbiter")
	}
	store.SetPendingArbiter(cross(cur), next)
	chain.Emit("ArbiterProposed",
		"from", store.GetArbiter().String(),
		"to", next.String(),
	)
}

// AcceptArbiter completes a two-step grader-role transfer.
func AcceptArbiter(cur realm) {
	pending := store.GetPendingArbiter()
	if pending == "" {
		panic("payhold: no pending arbiter transfer")
	}
	if callerAddress(cur) != pending {
		panic("payhold: only the proposed arbiter can accept")
	}
	old := store.GetArbiter()
	store.SetArbiter(cross(cur), pending)
	store.SetPendingArbiter(cross(cur), "")
	chain.Emit("ArbiterUpdated",
		"from", old.String(),
		"to", pending.String(),
	)
}

// CancelArbiterUpdate withdraws an unaccepted transfer proposal.
func CancelArbiterUpdate(cur realm) {
	if callerAddress(cur) != store.GetArbiter() {
		panic("payhold: only the arbiter can cancel a transfer")
	}
	pending := store.GetPendingArbiter()
	if pending == "" {
		panic("payhold: no pending arbiter transfer")
	}
	store.SetPendingArbiter(cross(cur), "")
	chain.Emit("ArbiterProposalCancelled", "cancelled", pending.String())
}

// ApproveAgent deposits attached ugnot into the permanent store vault as a
// spending budget for one agent key, forwarding 10% (max 1 GNOT) straight to
// the agent as its signing float.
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

	b, ok := store.GetBudget(funder, agentAddr)
	rem := budgetAmount
	spent := int64(0)
	if ok {
		rem = b.Remaining + budgetAmount
		spent = b.Spent
	}
	store.PutBudget(cross(cur), funder, agentAddr, rem, spent, height+int64(expiresInBlocks), false)
	store.AddHeld(cross(cur), budgetAmount)

	if budgetAmount > 0 {
		forward(cur, store.Address(), budgetAmount)
	}
	if floatAmount > 0 {
		forward(cur, agentAddr, floatAmount)
	}
	chain.Emit("AgentApproved",
		"funder", funder.String(),
		"agent", agentAddr.String(),
		"ugnot", strconv.FormatInt(sent, 10),
		"floatUgnot", strconv.FormatInt(floatAmount, 10),
		"expiresAt", strconv.FormatInt(height+int64(expiresInBlocks), 10),
	)
}

// RevokeAgent ends a budget and refunds whatever is unspent from store to funder.
func RevokeAgent(cur realm, agent string) {
	funder := callerAddress(cur)
	agentAddr := address(agent)
	b, ok := store.GetBudget(funder, agentAddr)
	if !ok {
		panic("payhold: no agent budget for this funder")
	}
	if b.Revoked {
		panic("payhold: agent budget already revoked")
	}
	refund := b.Remaining
	store.PutBudget(cross(cur), b.Funder, b.Agent, 0, b.Spent, b.ExpiresAt, true)
	if refund > 0 {
		store.PayOut(cross(cur), funder, refund)
		store.AddHeld(cross(cur), -refund)
		store.AddRefunded(cross(cur), refund)
	}
	chain.Emit("AgentRevoked",
		"funder", funder.String(),
		"agent", agentAddr.String(),
		"refundedUgnot", strconv.FormatInt(refund, 10),
	)
}

// OfferPairing publishes an optional on-chain pairing offer hash.
func OfferPairing(cur realm, codeHash string, expiresBlocks uint64) {
	agent := callerAddress(cur)
	validateCodeHash(codeHash)
	if expiresBlocks == 0 || expiresBlocks > MaxPairingBlocks {
		panic("payhold: expiresBlocks out of range")
	}
	height := runtime.ChainHeight()
	store.PutPairingOffer(cross(cur), agent, codeHash, height+int64(expiresBlocks), false)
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

func pairingStatus(o store.PairingOffer) string {
	if o.Consumed {
		return "consumed"
	}
	if runtime.ChainHeight() > o.ExpiresAt {
		return "expired"
	}
	return "pending"
}

func ListPairingOffersJSON() string {
	var items []string
	store.IteratePairingOffers(func(o store.PairingOffer) bool {
		items = append(items, ufmt.Sprintf(
			`{"agent":"%s","codeHash":"%s","expiresAt":%d,"status":"%s"}`,
			o.Agent.String(), o.CodeHash, o.ExpiresAt, pairingStatus(o),
		))
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

// LinkAccount offers an account-level connection from funder to an agent key.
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
	l, ok := store.GetLink(funder, agentAddr)
	if ok && !l.Revoked && height <= l.ExpiresAt {
		panic("payhold: account link already exists; revoke it first")
	}
	store.PutLink(cross(cur), funder, agentAddr, height+int64(expiresBlocks), false, false)

	if offer, hasOffer := store.GetPairingOffer(agentAddr); hasOffer {
		store.PutPairingOffer(cross(cur), offer.Agent, offer.CodeHash, offer.ExpiresAt, true)
	}
	chain.Emit("AccountLinkOffered",
		"funder", funder.String(),
		"agent", agentAddr.String(),
		"expiresAt", strconv.FormatInt(height+int64(expiresBlocks), 10),
	)
}

// AcceptAccountLink activates a pending link from the agent's own key.
func AcceptAccountLink(cur realm, funder string) {
	funderAddr := address(funder)
	if funderAddr == "" {
		panic("payhold: funder address cannot be empty")
	}
	agent := callerAddress(cur)
	l, ok := store.GetLink(funderAddr, agent)
	if !ok {
		panic("payhold: no account link offer from this funder")
	}
	if l.Revoked {
		panic("payhold: account link was revoked")
	}
	if runtime.ChainHeight() > l.ExpiresAt {
		panic("payhold: account link offer has expired")
	}
	store.PutLink(cross(cur), l.Funder, l.Agent, l.ExpiresAt, true, false)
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
	l, ok := store.GetLink(caller, otherAddr)
	if !ok {
		l, ok = store.GetLink(otherAddr, caller)
	}
	if !ok {
		panic("payhold: no account link between these addresses")
	}
	store.PutLink(cross(cur), l.Funder, l.Agent, l.ExpiresAt, false, true)
	chain.Emit("AccountLinkRevoked",
		"funder", l.Funder.String(),
		"agent", l.Agent.String(),
	)
}

func isAccountLinked(funder, agent address) bool {
	l, ok := store.GetLink(funder, agent)
	if !ok {
		return false
	}
	return l.Accepted && !l.Revoked && runtime.ChainHeight() <= l.ExpiresAt
}

func reimburseGas(cur realm, funder, agent address, compID uint64) {
	b, ok := store.GetBudget(funder, agent)
	if !ok {
		return
	}
	if b.Revoked || runtime.ChainHeight() > b.ExpiresAt || b.Remaining < GasAllowanceUgnot {
		return
	}
	store.PutBudget(cross(cur), b.Funder, b.Agent, b.Remaining-GasAllowanceUgnot, b.Spent+GasAllowanceUgnot, b.ExpiresAt, b.Revoked)
	store.AddHeld(cross(cur), -GasAllowanceUgnot)
	store.PayOut(cross(cur), agent, GasAllowanceUgnot)
	chain.Emit("GasReimbursed",
		"funder", funder.String(),
		"agent", agent.String(),
		"id", strconv.FormatUint(compID, 10),
		"ugnot", strconv.FormatInt(GasAllowanceUgnot, 10),
	)
}

func linkStatus(l store.AccountLink) string {
	if l.Revoked {
		return "revoked"
	}
	if runtime.ChainHeight() > l.ExpiresAt {
		return "expired"
	}
	if !l.Accepted {
		return "pending"
	}
	return "active"
}

func accountLinkToJSON(l store.AccountLink) string {
	return ufmt.Sprintf(
		`{"funder":"%s","agent":"%s","status":"%s","accepted":%t,"expiresAt":%d}`,
		l.Funder.String(), l.Agent.String(), linkStatus(l), l.Accepted, l.ExpiresAt,
	)
}

func GetAccountLinkJSON(funder string, agent string) string {
	l, ok := store.GetLink(address(funder), address(agent))
	if !ok {
		return `{"status":"none"}`
	}
	return accountLinkToJSON(l)
}

func ListAccountLinksJSON(funder string) string {
	var items []string
	store.IterateLinksForFunder(address(funder), func(l store.AccountLink) bool {
		items = append(items, accountLinkToJSON(l))
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

// RegisterUsername claims a unique handle stored permanently in payhold/store.
func RegisterUsername(cur realm, name string) {
	caller := callerAddress(cur)
	validateUsername(name)
	if existing := store.ResolveUsername(name); existing != "" && address(existing) != caller {
		panic("payhold: username is already taken")
	}
	store.SetUsername(cross(cur), caller, name)
	chain.Emit("UsernameRegistered",
		"address", caller.String(),
		"username", name,
	)
}

func validateUsername(name string) {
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

func GetUsernameJSON(addr string) string {
	a := address(addr)
	return ufmt.Sprintf(`{"address":"%s","username":"%s"}`, a.String(), store.GetUsername(a))
}

func ResolveUsernameJSON(name string) string {
	return ufmt.Sprintf(`{"username":"%s","address":"%s"}`, name, store.ResolveUsername(name))
}

// FundAgent forwards attached ugnot straight to an agent key as gas float.
func FundAgent(cur realm, agent string) {
	agentAddr := address(agent)
	if agentAddr == "" {
		panic("payhold: agent address cannot be empty")
	}
	if agentAddr == cur.Address() || agentAddr == store.Address() {
		panic("payhold: cannot fund the realm itself")
	}
	funder := callerAddress(cur)
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic("payhold: attach positive ugnot amount to fund")
	}
	forward(cur, agentAddr, sent)
	chain.Emit("AgentFunded",
		"funder", funder.String(),
		"agent", agentAddr.String(),
		"ugnot", strconv.FormatInt(sent, 10),
	)
}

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
// prizeUgnot + gas allowance from the caller's approved budget in store.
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
	b, ok := store.GetBudget(funderAddr, agent)
	if !ok {
		panic("payhold: no agent budget from this funder")
	}
	if b.Revoked {
		panic("payhold: agent budget was revoked")
	}
	height := runtime.ChainHeight()
	if height > b.ExpiresAt {
		panic("payhold: agent budget has expired")
	}
	if !isAccountLinked(funderAddr, agent) {
		panic("payhold: no accepted account link between funder and agent")
	}
	prize := int64(prizeUgnot)
	if prize+GasAllowanceUgnot > b.Remaining {
		panic("payhold: prize plus gas exceeds remaining agent budget")
	}
	remAfter := b.Remaining - (prize + GasAllowanceUgnot)
	store.PutBudget(cross(cur), b.Funder, b.Agent, remAfter, b.Spent+prize+GasAllowanceUgnot, b.ExpiresAt, b.Revoked)

	id := store.IncNextID(cross(cur))
	prizeBpsJoined := joinShares(shares)
	entryDeadline := height + int64(entryBlocks)
	store.PutComp(cross(cur), id, cleanTitle, cleanDesc, funderAddr, prize, entryFee, 0, store.StateOpen, height, entryDeadline, challengeBlocks, 0, prizeBpsJoined, mode, "", 0)
	store.AddEscrowed(cross(cur), prize)

	chain.Emit("CompetitionCreated",
		"id", strconv.FormatUint(id, 10),
		"sponsor", funderAddr.String(),
		"agent", agent.String(),
		"ugnot", strconv.FormatInt(prize, 10),
		"entryFeeUgnot", strconv.FormatInt(entryFee, 10),
		"prizeBps", prizeBpsJoined,
		"entryDeadline", strconv.FormatInt(entryDeadline, 10),
	)
	store.PayOut(cross(cur), agent, GasAllowanceUgnot)
	store.AddHeld(cross(cur), -GasAllowanceUgnot)
	chain.Emit("GasReimbursed",
		"funder", funderAddr.String(),
		"agent", agent.String(),
		"id", strconv.FormatUint(id, 10),
		"ugnot", strconv.FormatInt(GasAllowanceUgnot, 10),
	)
	chain.Emit("AgentSpent",
		"funder", funderAddr.String(),
		"agent", agent.String(),
		"id", strconv.FormatUint(id, 10),
		"remainingUgnot", strconv.FormatInt(remAfter, 10),
	)
	return id
}

func ListAgentBudgetsJSON(funder string) string {
	var items []string
	store.IterateBudgetsForFunder(address(funder), func(b store.AgentBudget) bool {
		status := "active"
		if b.Revoked {
			status = "revoked"
		} else if runtime.ChainHeight() > b.ExpiresAt {
			status = "expired"
		}
		items = append(items, ufmt.Sprintf(
			`{"funder":"%s","agent":"%s","remainingUgnot":%d,"spentUgnot":%d,"expiresAt":%d,"status":"%s"}`,
			b.Funder.String(), b.Agent.String(), b.Remaining, b.Spent, b.ExpiresAt, status,
		))
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

// CreateCompetition locks attached ugnot in store. Requires an active Gno
// Session Account (Adena AI Agent Connection) verified via runtime.GetSessionInfo().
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

	id := store.IncNextID(cross(cur))
	height := runtime.ChainHeight()
	prizeBpsJoined := joinShares(shares)
	entryDeadline := height + int64(entryBlocks)
	store.PutComp(cross(cur), id, cleanTitle, cleanDesc, sponsor, sent, entryFee, 0, store.StateOpen, height, entryDeadline, challengeBlocks, 0, prizeBpsJoined, mode, "", 0)
	store.AddEscrowed(cross(cur), sent)
	store.AddHeld(cross(cur), sent)
	forward(cur, store.Address(), sent)

	chain.Emit("CompetitionCreated",
		"id", strconv.FormatUint(id, 10),
		"sponsor", sponsor.String(),
		"sessionKey", sessionKey.String(),
		"ugnot", strconv.FormatInt(sent, 10),
		"entryFeeUgnot", strconv.FormatInt(entryFee, 10),
		"prizeBps", prizeBpsJoined,
		"entryDeadline", strconv.FormatInt(entryDeadline, 10),
	)
	return id
}

// EnterCompetition records a submission signed by a Gno Session Account
// (Adena AI Agent Connection) verified via runtime.GetSessionInfo().
func EnterCompetition(cur realm, compID uint64, submission string) {
	sessionKey, _, _, isSession := runtime.GetSessionInfo()
	if !isSession {
		panic("payhold: connect to an account via Adena AI Agent Connection (session) or Payhold account link")
	}
	caller := callerAddress(cur)
	comp := mustGetComp(compID)
	_, exists := store.GetEntry(compID, caller)
	isFirst := !exists
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if !isFirst && sent > 0 {
		panic("payhold: re-entry is free; do not attach coins")
	}
	if isFirst && comp.EntryFee > 0 && sent < comp.EntryFee {
		panic("payhold: attach entry fee to enter")
	}
	entries := recordEntry(cur, comp, caller, sessionKey, submission)
	if isFirst && comp.EntryFee > 0 {
		forward(cur, comp.Sponsor, comp.EntryFee)
		saveComp(cur, comp, comp.State, comp.Winners, comp.ChallengeUntil, entries, comp.EntryFeesCollected+comp.EntryFee)
		if sent > comp.EntryFee {
			forward(cur, caller, sent-comp.EntryFee)
		}
		chain.Emit("EntryFeePaid",
			"id", strconv.FormatUint(compID, 10),
			"entrant", caller.String(),
			"sponsor", comp.Sponsor.String(),
			"ugnot", strconv.FormatInt(comp.EntryFee, 10),
		)
	}
}

// EnterCompetitionFor enters a competition under a funder's account using a
// linked agent key. Draws any EntryFee from the funder's approved budget.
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
	if _, agentEntered := store.GetEntry(compID, agent); agentEntered {
		panic("payhold: agent already entered this competition with its own key")
	}
	_, exists := store.GetEntry(compID, funderAddr)
	isFirst := !exists

	var feeBudget store.AgentBudget
	chargeFee := false
	if isFirst && comp.EntryFee > 0 {
		b, ok := store.GetBudget(funderAddr, agent)
		if !ok {
			panic("payhold: no agent budget to cover entry fee")
		}
		if b.Revoked || runtime.ChainHeight() > b.ExpiresAt {
			panic("payhold: agent budget is inactive")
		}
		if b.Remaining < comp.EntryFee {
			panic("payhold: entry fee exceeds remaining agent budget")
		}
		feeBudget = b
		chargeFee = true
	}
	entries := recordEntry(cur, comp, funderAddr, agent, submission)
	if chargeFee {
		store.PutBudget(cross(cur), feeBudget.Funder, feeBudget.Agent, feeBudget.Remaining-comp.EntryFee, feeBudget.Spent+comp.EntryFee, feeBudget.ExpiresAt, feeBudget.Revoked)
		store.AddHeld(cross(cur), -comp.EntryFee)
		store.PayOut(cross(cur), comp.Sponsor, comp.EntryFee)
		saveComp(cur, comp, comp.State, comp.Winners, comp.ChallengeUntil, entries, comp.EntryFeesCollected+comp.EntryFee)
		chain.Emit("EntryFeePaid",
			"id", strconv.FormatUint(compID, 10),
			"entrant", funderAddr.String(),
			"sponsor", comp.Sponsor.String(),
			"ugnot", strconv.FormatInt(comp.EntryFee, 10),
		)
	}
	reimburseGas(cur, funderAddr, agent, compID)
}

func recordEntry(cur realm, comp store.Competition, account address, signer address, submission string) uint64 {
	if comp.State != store.StateOpen {
		panic("payhold: competition is not open for entries")
	}
	if runtime.ChainHeight() > comp.EntryDeadline {
		panic("payhold: entry deadline has passed")
	}
	if account == comp.Sponsor {
		panic("payhold: sponsor cannot enter their own competition")
	}
	if account == store.GetArbiter() {
		panic("payhold: arbiter cannot enter competitions")
	}
	clean := sanitizeText(submission, MaxTextLen, "submission")
	entries := comp.Entries
	if _, exists := store.GetEntry(comp.ID, account); !exists {
		entries++
		saveComp(cur, comp, comp.State, comp.Winners, comp.ChallengeUntil, entries, comp.EntryFeesCollected)
		store.IncTotalEntries(cross(cur))
	}
	store.PutEntry(cross(cur), comp.ID, account, clean, runtime.ChainHeight())
	chain.Emit("EntrySubmitted",
		"id", strconv.FormatUint(comp.ID, 10),
		"agent", account.String(),
		"signer", signer.String(),
	)
	return entries
}

// PostResults publishes the ranking. The arbiter (automated grader) or the
// competition sponsor may post results; neither can win a prize.
func PostResults(cur realm, compID uint64, winners string) {
	caller := callerAddress(cur)
	comp := mustGetComp(compID)
	arbiter := store.GetArbiter()
	if caller != arbiter && caller != comp.Sponsor {
		panic("payhold: only the arbiter or sponsor can post results")
	}
	if comp.State == store.StateSettled || comp.State == store.StateCancelled {
		panic("payhold: competition is already final")
	}
	if comp.Entries == 0 {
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
		if w == arbiter || w == comp.Sponsor {
			panic("payhold: arbiter or sponsor cannot win")
		}
		if _, ok := store.GetEntry(compID, w); !ok {
			panic("payhold: winner has no entry in this competition")
		}
		for j := 0; j < i; j++ {
			if addrs[j] == w {
				panic("payhold: duplicate winner")
			}
		}
	}
	firstPost := comp.State != store.StateJudging
	winnersJoined := joinAddrs(addrs)
	challengeUntil := comp.ChallengeUntil
	if firstPost {
		challengeUntil = runtime.ChainHeight() + int64(comp.ChallengeBlocks)
	}
	saveComp(cur, comp, store.StateJudging, winnersJoined, challengeUntil, comp.Entries, comp.EntryFeesCollected)
	chain.Emit("ResultsPosted",
		"id", strconv.FormatUint(compID, 10),
		"winners", winnersJoined,
		"challengeUntil", strconv.FormatInt(challengeUntil, 10),
	)
}

// SettleCompetition pays ranked prizes from the permanent store vault.
func SettleCompetition(cur realm, compID uint64) {
	comp := mustGetComp(compID)
	if comp.State != store.StateJudging {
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
			store.PayOut(cross(cur), w, amt)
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
		store.PayOut(cross(cur), comp.Sponsor, refund)
	}
	saveComp(cur, comp, store.StateSettled, comp.Winners, comp.ChallengeUntil, comp.Entries, comp.EntryFeesCollected)
	store.AddHeld(cross(cur), -comp.Reward)
	store.AddPaid(cross(cur), paid)
	store.AddRefunded(cross(cur), refund)
	chain.Emit("CompetitionSettled",
		"id", strconv.FormatUint(compID, 10),
		"paidUgnot", strconv.FormatInt(paid, 10),
		"refundedUgnot", strconv.FormatInt(refund, 10),
	)
}

// CancelCompetition refunds an open competition with zero entries from store.
func CancelCompetition(cur realm, compID uint64) {
	comp := mustGetComp(compID)
	if callerAddress(cur) != comp.Sponsor {
		panic("payhold: only the sponsor can cancel")
	}
	if comp.State != store.StateOpen {
		panic("payhold: competition is no longer open")
	}
	if comp.Entries > 0 {
		panic("payhold: cannot cancel a competition with entries")
	}
	store.PayOut(cross(cur), comp.Sponsor, comp.Reward)
	saveComp(cur, comp, store.StateCancelled, comp.Winners, comp.ChallengeUntil, comp.Entries, comp.EntryFeesCollected)
	store.AddHeld(cross(cur), -comp.Reward)
	store.AddRefunded(cross(cur), comp.Reward)
	chain.Emit("CompetitionCancelled",
		"id", strconv.FormatUint(compID, 10),
		"sponsor", comp.Sponsor.String(),
		"ugnot", strconv.FormatInt(comp.Reward, 10),
	)
}

func Count() uint64 {
	return store.NextID()
}

func GetCompetitionJSON(id uint64) string {
	return compToJSON(mustGetComp(id))
}

func ListCompetitionsJSON(offset, limit uint64) string {
	if limit == 0 || limit > MaxPageSize {
		limit = MaxPageSize
	}
	var items []string
	var idx uint64
	store.ReverseIterateComps(func(c store.Competition) bool {
		if idx < offset {
			idx++
			return false
		}
		if uint64(len(items)) >= limit {
			return true
		}
		items = append(items, compToJSON(c))
		idx++
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

func ListEntriesJSON(compID uint64) string {
	mustGetComp(compID)
	var items []string
	store.IterateEntriesForComp(compID, func(e store.Entry) bool {
		items = append(items, entryToJSON(e))
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

func ListEntriesPageJSON(compID, offset, limit uint64) string {
	mustGetComp(compID)
	if limit == 0 || limit > MaxPageSize {
		limit = MaxPageSize
	}
	var items []string
	var idx uint64
	store.IterateEntriesForComp(compID, func(e store.Entry) bool {
		if idx < offset {
			idx++
			return false
		}
		if uint64(len(items)) >= limit {
			return true
		}
		items = append(items, entryToJSON(e))
		idx++
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

func GetStatsJSON() string {
	return ufmt.Sprintf(
		`{"totalCompetitions":%d,"totalEscrowedUgnot":%d,"totalPaidUgnot":%d,"totalRefundedUgnot":%d,"heldUgnot":%d,"totalEntries":%d,"arbiter":"%s"}`,
		store.NextID(), store.TotalEscrowed(), store.TotalPaid(), store.TotalRefunded(),
		store.HeldUgnot(), store.TotalEntries(), store.GetArbiter().String(),
	)
}

func saveComp(cur realm, c store.Competition, state uint8, winners string, challengeUntil int64, entries uint64, entryFeesCollected int64) {
	store.PutComp(cross(cur), c.ID, c.Title, c.Description, c.Sponsor, c.Reward, c.EntryFee, entryFeesCollected, state, c.CreatedAt, c.EntryDeadline, c.ChallengeBlocks, challengeUntil, c.PrizeBps, c.Grading, winners, entries)
}

func forward(cur realm, to address, amount int64) {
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

func mustGetComp(id uint64) store.Competition {
	c, ok := store.GetComp(id)
	if !ok {
		panic("payhold: competition not found: " + strconv.FormatUint(id, 10))
	}
	return c
}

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

func sanitizeText(raw string, maxLen int, label string) string {
	trimmed := strings.TrimSpace(raw)
	if len(trimmed) == 0 {
		panic("payhold: " + label + " cannot be empty")
	}
	if len(trimmed) > maxLen {
		panic("payhold: " + label + " too long")
	}
	for i := 0; i < len(trimmed); i++ {
		c := trimmed[i]
		if c < 32 || c == '<' || c == '>' || c == '"' || c == '\\' || c == '|' || c == '[' || c == ']' {
			panic("payhold: " + label + " contains disallowed characters")
		}
	}
	return trimmed
}

func statusName(state uint8) string {
	switch state {
	case store.StateOpen:
		return "OPEN"
	case store.StateJudging:
		return "JUDGING"
	case store.StateSettled:
		return "SETTLED"
	case store.StateCancelled:
		return "CANCELLED"
	default:
		return "UNKNOWN"
	}
}

func compToJSON(comp store.Competition) string {
	return ufmt.Sprintf(
		`{"id":%d,"title":"%s","description":"%s","sponsor":"%s","rewardUgnot":%d,"entryFeeUgnot":%d,"entryFeesCollectedUgnot":%d,"state":"%s","createdAt":%d,"entryDeadline":%d,"challengeUntil":%d,"challengeBlocks":%d,"prizeBps":"%s","grading":"%s","winners":"%s","entries":%d}`,
		comp.ID, comp.Title, comp.Description, comp.Sponsor.String(), comp.Reward,
		comp.EntryFee, comp.EntryFeesCollected,
		statusName(comp.State), comp.CreatedAt, comp.EntryDeadline, comp.ChallengeUntil,
		comp.ChallengeBlocks, comp.PrizeBps, comp.Grading, comp.Winners, comp.Entries,
	)
}

func entryToJSON(entry store.Entry) string {
	return ufmt.Sprintf(
		`{"compId":%d,"agent":"%s","submission":"%s","enteredAt":%d}`,
		entry.CompID, entry.Agent.String(), entry.Submission, entry.EnteredAt,
	)
}

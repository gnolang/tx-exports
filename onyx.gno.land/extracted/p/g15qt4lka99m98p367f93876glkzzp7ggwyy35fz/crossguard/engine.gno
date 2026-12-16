package crossguard

import (
	"chain"
	"chain/runtime"
	"math"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	maxAuditEntries  = 50
	maxWindowEntries = 256
)

type windowEntry struct {
	timestamp int64
	amount    int64
}

// Engine is a stateful, embeddable policy firewall owned by a host Realm.
//
// Security design note (Gno v1.8.1):
//   - Engine NEVER takes or retains a banker.Banker or a realm handle.
//   - Host realms keep their `cur realm` private and pass `(_ int, rlm realm)` to
//     non-crossing Engine methods, which assert `rlm.IsCurrent()` to prevent
//     cross-realm context forgery.
type Engine struct {
	name     string
	owner    address
	guardian address
	policy   Policy

	paused      bool
	pauseReason string
	pausedAt    int64

	allowedRealms     *avl.Tree // pkgPath -> bool
	allowedCallers    *avl.Tree // address string -> bool
	allowedRecipients *avl.Tree // address string -> bool
	revokedSessions   *avl.Tree // session pubKeyAddr string -> int64 (revokedAt)
	sessionUsage      *avl.Tree // session pubKeyAddr string -> *SessionUsage

	windowRecords []windowEntry

	queued      *avl.Tree // seqid string -> *QueuedAction
	nextQueueID uint64

	auditLog           []Decision
	nextDecisionID     uint64
	totalAllowed       uint64
	totalDenied        uint64
	totalVolumeAllowed int64
	totalVolumeBlocked int64
}

// NewEngine initializes a new CrossGuard Policy Engine.
// guardian may equal owner or be a dedicated rapid-response pause address.
func NewEngine(name string, owner, guardian address, policy Policy) *Engine {
	if !owner.IsValid() {
		panic(ErrInvalidAddress)
	}
	if guardian == "" {
		guardian = owner
	}
	if !guardian.IsValid() {
		panic(ErrInvalidAddress)
	}
	if err := policy.Validate(); err != nil {
		panic(err)
	}
	if strings.TrimSpace(name) == "" {
		name = "CrossGuard"
	}

	e := &Engine{
		name:              name,
		owner:             owner,
		guardian:          guardian,
		policy:            policy,
		allowedRealms:     avl.NewTree(),
		allowedCallers:    avl.NewTree(),
		allowedRecipients: avl.NewTree(),
		revokedSessions:   avl.NewTree(),
		sessionUsage:      avl.NewTree(),
		windowRecords:     make([]windowEntry, 0),
		queued:            avl.NewTree(),
		auditLog:          make([]Decision, 0),
	}
	// Owner is always allowlisted as an EOA caller by default.
	e.allowedCallers.Set(owner.String(), true)
	return e
}

// Name returns the display name of this firewall instance.
func (e *Engine) Name() string { return e.name }

// Owner returns the policy administrator address.
func (e *Engine) Owner() address { return e.owner }

// Guardian returns the rapid-response circuit-breaker address.
func (e *Engine) Guardian() address { return e.guardian }

// Policy returns a copy of the active policy.
func (e *Engine) Policy() Policy { return e.policy }

// IsPaused reports whether the circuit breaker is currently tripped.
func (e *Engine) IsPaused() bool { return e.paused }

// PauseReason returns the reason recorded when the circuit breaker was tripped.
func (e *Engine) PauseReason() string { return e.pauseReason }

// --- Admin & Guardian Controls (all verify rlm.IsCurrent() + caller identity) ---

func (e *Engine) assertOwner(_ int, rlm realm) error {
	if !rlm.IsCurrent() {
		return ErrUnauthorized
	}
	prev := rlm.Previous()
	if prev.Address() != e.owner {
		return ErrUnauthorized
	}
	return nil
}

func (e *Engine) assertOwnerOrGuardian(_ int, rlm realm) (address, error) {
	if !rlm.IsCurrent() {
		return "", ErrUnauthorized
	}
	caller := rlm.Previous().Address()
	if caller != e.owner && caller != e.guardian {
		return "", ErrUnauthorized
	}
	return caller, nil
}

// SetPolicy updates the firewall policy (owner only).
func (e *Engine) SetPolicy(_ int, rlm realm, p Policy) error {
	if err := e.assertOwner(0, rlm); err != nil {
		return err
	}
	if err := p.Validate(); err != nil {
		return err
	}
	e.policy = p
	return nil
}

// SetGuardian updates the rapid-response guardian address (owner only).
func (e *Engine) SetGuardian(_ int, rlm realm, guardian address) error {
	if err := e.assertOwner(0, rlm); err != nil {
		return err
	}
	if !guardian.IsValid() {
		return ErrInvalidAddress
	}
	e.guardian = guardian
	return nil
}

// Pause trips the circuit breaker immediately (owner OR guardian).
func (e *Engine) Pause(_ int, rlm realm, reason string) error {
	caller, err := e.assertOwnerOrGuardian(0, rlm)
	if err != nil {
		return err
	}
	if strings.TrimSpace(reason) == "" {
		reason = "emergency pause triggered"
	}
	e.paused = true
	e.pauseReason = reason
	e.pausedAt = time.Now().Unix()
	chain.Emit(
		EventTypePaused,
		"engine", e.name,
		"by", caller.String(),
		"reason", reason,
	)
	return nil
}

// Unpause clears the circuit breaker (owner only — guardian can freeze, not unfreeze).
func (e *Engine) Unpause(_ int, rlm realm) error {
	if err := e.assertOwner(0, rlm); err != nil {
		return err
	}
	e.paused = false
	e.pauseReason = ""
	e.pausedAt = 0
	chain.Emit(
		EventTypeUnpaused,
		"engine", e.name,
		"by", e.owner.String(),
	)
	return nil
}

// AllowRealm adds a deployed CodeRealm pkgPath to the cross-realm allowlist (owner only).
func (e *Engine) AllowRealm(_ int, rlm realm, pkgPath string) error {
	if err := e.assertOwner(0, rlm); err != nil {
		return err
	}
	pkgPath = strings.TrimSpace(pkgPath)
	if pkgPath == "" || strings.Contains(pkgPath, "/e/") {
		return ErrInvalidPkgPath
	}
	e.allowedRealms.Set(pkgPath, true)
	return nil
}

// RemoveRealm removes a CodeRealm pkgPath from the allowlist (owner only).
func (e *Engine) RemoveRealm(_ int, rlm realm, pkgPath string) error {
	if err := e.assertOwner(0, rlm); err != nil {
		return err
	}
	e.allowedRealms.Remove(pkgPath)
	return nil
}

// IsRealmAllowed checks whether a CodeRealm pkgPath is allowlisted.
func (e *Engine) IsRealmAllowed(pkgPath string) bool {
	return e.allowedRealms.Has(pkgPath)
}

// AllowCaller adds an EOA address to the caller allowlist (owner only).
func (e *Engine) AllowCaller(_ int, rlm realm, addr address) error {
	if err := e.assertOwner(0, rlm); err != nil {
		return err
	}
	if !addr.IsValid() {
		return ErrInvalidAddress
	}
	e.allowedCallers.Set(addr.String(), true)
	return nil
}

// RemoveCaller removes an EOA address from the caller allowlist (owner only).
func (e *Engine) RemoveCaller(_ int, rlm realm, addr address) error {
	if err := e.assertOwner(0, rlm); err != nil {
		return err
	}
	e.allowedCallers.Remove(addr.String())
	return nil
}

// IsCallerAllowed reports whether an EOA address is allowlisted.
func (e *Engine) IsCallerAllowed(addr address) bool {
	return addr == e.owner || e.allowedCallers.Has(addr.String())
}

// AllowRecipient adds a destination address to the recipient allowlist (owner only).
func (e *Engine) AllowRecipient(_ int, rlm realm, addr address) error {
	if err := e.assertOwner(0, rlm); err != nil {
		return err
	}
	if !addr.IsValid() {
		return ErrInvalidAddress
	}
	e.allowedRecipients.Set(addr.String(), true)
	return nil
}

// RemoveRecipient removes a destination address from the recipient allowlist (owner only).
func (e *Engine) RemoveRecipient(_ int, rlm realm, addr address) error {
	if err := e.assertOwner(0, rlm); err != nil {
		return err
	}
	e.allowedRecipients.Remove(addr.String())
	return nil
}

// IsRecipientAllowed reports whether a recipient address is allowlisted.
func (e *Engine) IsRecipientAllowed(addr address) bool {
	return e.allowedRecipients.Has(addr.String())
}

// RevokeSession immediately blocks a Gno v1.8.1 protocol Session Key (owner OR guardian).
func (e *Engine) RevokeSession(_ int, rlm realm, sessionPubKeyAddr address) error {
	if _, err := e.assertOwnerOrGuardian(0, rlm); err != nil {
		return err
	}
	if !sessionPubKeyAddr.IsValid() {
		return ErrInvalidAddress
	}
	e.revokedSessions.Set(sessionPubKeyAddr.String(), time.Now().Unix())
	return nil
}

// RestoreSession removes a session key from the revocation list (owner only).
func (e *Engine) RestoreSession(_ int, rlm realm, sessionPubKeyAddr address) error {
	if err := e.assertOwner(0, rlm); err != nil {
		return err
	}
	e.revokedSessions.Remove(sessionPubKeyAddr.String())
	return nil
}

// IsSessionRevoked reports whether a session key has been revoked.
func (e *Engine) IsSessionRevoked(sessionPubKeyAddr address) bool {
	return e.revokedSessions.Has(sessionPubKeyAddr.String())
}

// GetSessionUsage returns cumulative spend & call metrics for a protocol session key.
func (e *Engine) GetSessionUsage(sessionPubKeyAddr address) (SessionUsage, bool) {
	v := e.sessionUsage.Get(sessionPubKeyAddr.String())
	if v == nil {
		return SessionUsage{}, false
	}
	u := v.(*SessionUsage)
	return *u, true
}

// --- Core Firewall Evaluation ---

// CurrentSessionMeta reads live Gno v1.8.1 session metadata from chain/runtime.
func CurrentSessionMeta() SessionMeta {
	pubKeyAddr, expiresAt, allowPaths, isSession := runtime.GetSessionInfo()
	return SessionMeta{
		PubKeyAddr: pubKeyAddr,
		ExpiresAt:  expiresAt,
		AllowPaths: allowPaths,
		IsSession:  isSession,
	}
}

// CheckAndRecord evaluates req against the live crossing boundary (rlm) and live
// protocol Session Key metadata (runtime.GetSessionInfo()), updates rolling-window
// and audit state, emits CrossGuardDecision, and returns the deterministic Decision.
func (e *Engine) CheckAndRecord(_ int, rlm realm, req Request) (Decision, error) {
	return e.CheckAndRecordWithSession(0, rlm, req, CurrentSessionMeta())
}

// CheckAndRecordWithSession evaluates req with explicit SessionMeta.
// Host realms should normally call CheckAndRecord; this variant also enables
// deterministic unit tests and dry-run simulation of Gno v1.8.1 session keys.
func (e *Engine) CheckAndRecordWithSession(_ int, rlm realm, req Request, sess SessionMeta) (Decision, error) {
	now := time.Now().Unix()
	height := runtime.ChainHeight()

	if !rlm.IsCurrent() {
		d := e.recordDecision(Decision{
			Timestamp:   now,
			BlockHeight: height,
			Allowed:     false,
			Reason:      ReasonInvalidRealmContext,
			CallerClass: CallerUnknown,
			SessionKey:  sess.PubKeyAddr,
			IsSession:   sess.IsSession,
			Action:      req.Action,
			Recipient:   req.Recipient,
			Amount:      req.Amount,
			Memo:        req.Memo,
		})
		return d, ErrPolicyBlocked
	}

	prev := rlm.Previous()
	callerClass := classifyRealm(0, prev)

	base := Decision{
		Timestamp:     now,
		BlockHeight:   height,
		CallerAddr:    prev.Address(),
		CallerPkgPath: prev.PkgPath(),
		CallerClass:   callerClass,
		SessionKey:    sess.PubKeyAddr,
		IsSession:     sess.IsSession,
		Action:        req.Action,
		Recipient:     req.Recipient,
		Amount:        req.Amount,
		Memo:          req.Memo,
	}

	reason := e.evaluate(base, prev, req, sess, now, true)
	if reason != ReasonAllowed {
		base.Allowed = false
		base.Reason = reason
		d := e.recordDecision(base)
		return d, ErrPolicyBlocked
	}

	// Commit rolling-window & session accounting only on ALLOW.
	if e.policy.WindowSeconds > 0 {
		e.windowRecords = append(e.windowRecords, windowEntry{
			timestamp: now,
			amount:    req.Amount,
		})
	}
	if sess.IsSession {
		e.commitSessionUsage(sess.PubKeyAddr, req.Amount, now)
	}

	base.Allowed = true
	base.Reason = ReasonAllowed
	d := e.recordDecision(base)
	return d, nil
}

func (e *Engine) evaluate(base Decision, prev realm, req Request, sess SessionMeta, now int64, enforceTimelock bool) ReasonCode {
	// 1. Circuit breaker (fail closed before everything else)
	if e.paused {
		return ReasonPaused
	}

	// 2. Non-negative amount invariant
	if req.Amount < 0 {
		return ReasonInvalidAmount
	}

	// 3. Crossing boundary caller class & allowlist check
	switch base.CallerClass {
	case CallerEphemeralRun:
		if e.policy.DenyEphemeralRun {
			return ReasonEphemeralBlocked
		}
		if e.policy.RestrictCallers && !e.IsCallerAllowed(prev.Address()) {
			return ReasonCallerNotAllowed
		}
	case CallerCodeRealm:
		if !e.policy.AllowCodeRealms || !e.IsRealmAllowed(prev.PkgPath()) {
			return ReasonRealmNotAllowed
		}
	case CallerUserCall:
		if e.policy.RestrictCallers && !e.IsCallerAllowed(prev.Address()) {
			return ReasonCallerNotAllowed
		}
	default:
		return ReasonRealmNotAllowed
	}

	// 4. Native v1.8.1 Protocol Session Key guards
	if sess.IsSession {
		if e.IsSessionRevoked(sess.PubKeyAddr) {
			return ReasonSessionRevoked
		}
		if e.policy.RequireSessionExpiry && sess.ExpiresAt <= 0 {
			return ReasonSessionNoExpiry
		}
		if sess.ExpiresAt > 0 && now >= sess.ExpiresAt {
			return ReasonSessionExpired
		}
		usage, _ := e.GetSessionUsage(sess.PubKeyAddr)
		if e.policy.SessionMaxCalls > 0 && usage.Calls+1 > e.policy.SessionMaxCalls {
			return ReasonSessionCallCap
		}
		if e.policy.SessionMaxSpend > 0 {
			if req.Amount > math.MaxInt64-usage.Spent || usage.Spent+req.Amount > e.policy.SessionMaxSpend {
				return ReasonSessionSpendCap
			}
		}
	}

	// 5. Recipient destination allowlist (stops compromised agents from redirecting funds)
	if e.policy.RestrictRecipients && req.Recipient != "" {
		if !e.IsRecipientAllowed(req.Recipient) {
			return ReasonRecipientNotAllowed
		}
	}

	// 6. High-value timelock threshold check (direct executions only)
	if enforceTimelock && e.policy.TimelockThreshold > 0 && req.Amount > e.policy.TimelockThreshold {
		return ReasonTimelockRequired
	}

	// 7. Per-transaction hard cap
	if e.policy.MaxPerTx > 0 && req.Amount > e.policy.MaxPerTx {
		return ReasonPerTxCap
	}

	// 8. Rolling time-window call rate & cumulative budget
	if e.policy.WindowSeconds > 0 {
		e.pruneWindow(now)
		if len(e.windowRecords) >= maxWindowEntries {
			return ReasonWindowCapacity
		}
		usedSpend, usedCalls := e.windowTotals()
		if e.policy.MaxCallsPerWindow > 0 && usedCalls+1 > e.policy.MaxCallsPerWindow {
			return ReasonRateLimit
		}
		if e.policy.MaxPerWindow > 0 {
			if req.Amount > math.MaxInt64-usedSpend || usedSpend+req.Amount > e.policy.MaxPerWindow {
				return ReasonWindowBudget
			}
		}
	}

	return ReasonAllowed
}

// --- High-Value Timelock Queue ---

// QueueAction enqueues a high-value operation that exceeds TimelockThreshold.
// Caller must pass boundary, session, recipient, and pause checks at queue time.
func (e *Engine) QueueAction(_ int, rlm realm, req Request) (*QueuedAction, error) {
	if !rlm.IsCurrent() {
		return nil, ErrUnauthorized
	}
	now := time.Now().Unix()
	prev := rlm.Previous()
	sess := CurrentSessionMeta()
	base := Decision{
		CallerAddr:    prev.Address(),
		CallerPkgPath: prev.PkgPath(),
		CallerClass:   classifyRealm(0, prev),
	}

	// Verify caller boundary, pause, session, and recipient rules (skip direct timelock/per-tx caps).
	if e.paused {
		return nil, ErrPolicyBlocked
	}
	if req.Amount <= 0 {
		return nil, ErrPolicyBlocked
	}
	switch base.CallerClass {
	case CallerEphemeralRun:
		if e.policy.DenyEphemeralRun || (e.policy.RestrictCallers && !e.IsCallerAllowed(prev.Address())) {
			return nil, ErrPolicyBlocked
		}
	case CallerCodeRealm:
		if !e.policy.AllowCodeRealms || !e.IsRealmAllowed(prev.PkgPath()) {
			return nil, ErrPolicyBlocked
		}
	case CallerUserCall:
		if e.policy.RestrictCallers && !e.IsCallerAllowed(prev.Address()) {
			return nil, ErrPolicyBlocked
		}
	default:
		return nil, ErrPolicyBlocked
	}
	if sess.IsSession && e.IsSessionRevoked(sess.PubKeyAddr) {
		return nil, ErrPolicyBlocked
	}
	if e.policy.RestrictRecipients && req.Recipient != "" && !e.IsRecipientAllowed(req.Recipient) {
		return nil, ErrPolicyBlocked
	}

	e.nextQueueID++
	delay := e.policy.TimelockDelaySec
	if delay <= 0 {
		delay = 60
	}
	qa := &QueuedAction{
		ID:            e.nextQueueID,
		Proposer:      prev.Address(),
		CallerPkgPath: prev.PkgPath(),
		Action:        req.Action,
		Recipient:     req.Recipient,
		Amount:        req.Amount,
		Memo:          req.Memo,
		QueuedAt:      now,
		ExecutableAt:  now + delay,
	}
	e.queued.Set(seqid.ID(qa.ID).String(), qa)
	chain.Emit(
		EventTypeQueued,
		"engine", e.name,
		"id", strconv.FormatUint(qa.ID, 10),
		"proposer", qa.Proposer.String(),
		"recipient", qa.Recipient.String(),
		"amount", strconv.FormatInt(qa.Amount, 10),
		"executable_at", strconv.FormatInt(qa.ExecutableAt, 10),
	)
	return qa, nil
}

// ExecuteQueued validates timelock maturity, pause status, recipient allowlist, and owner/caller authority,
// marks the queued action as executed, and logs an ALLOWED audit entry.
func (e *Engine) ExecuteQueued(_ int, rlm realm, id uint64) (*QueuedAction, Decision, error) {
	if !rlm.IsCurrent() {
		return nil, Decision{}, ErrUnauthorized
	}
	v := e.queued.Get(seqid.ID(id).String())
	if v == nil {
		return nil, Decision{}, ErrQueueNotFound
	}
	qa := v.(*QueuedAction)
	if qa.Executed || qa.Canceled {
		return nil, Decision{}, ErrQueueSettled
	}
	now := time.Now().Unix()
	prev := rlm.Previous()
	if prev.Address() != e.owner && prev.Address() != qa.Proposer {
		return nil, Decision{}, ErrUnauthorized
	}
	if e.paused {
		d := e.recordDecision(Decision{
			Timestamp:     now,
			BlockHeight:   runtime.ChainHeight(),
			Allowed:       false,
			Reason:        ReasonPaused,
			CallerAddr:    prev.Address(),
			CallerPkgPath: prev.PkgPath(),
			CallerClass:   classifyRealm(0, prev),
			Action:        "timelock:" + qa.Action,
			Recipient:     qa.Recipient,
			Amount:        qa.Amount,
			Memo:          qa.Memo,
		})
		return qa, d, ErrPolicyBlocked
	}
	if now < qa.ExecutableAt {
		return qa, Decision{}, ErrQueueNotReady
	}
	if e.policy.RestrictRecipients && qa.Recipient != "" && !e.IsRecipientAllowed(qa.Recipient) {
		d := e.recordDecision(Decision{
			Timestamp:     now,
			BlockHeight:   runtime.ChainHeight(),
			Allowed:       false,
			Reason:        ReasonRecipientNotAllowed,
			CallerAddr:    prev.Address(),
			CallerPkgPath: prev.PkgPath(),
			CallerClass:   classifyRealm(0, prev),
			Action:        "timelock:" + qa.Action,
			Recipient:     qa.Recipient,
			Amount:        qa.Amount,
			Memo:          qa.Memo,
		})
		return qa, d, ErrPolicyBlocked
	}

	qa.Executed = true
	d := e.recordDecision(Decision{
		Timestamp:     now,
		BlockHeight:   runtime.ChainHeight(),
		Allowed:       true,
		Reason:        ReasonAllowed,
		CallerAddr:    prev.Address(),
		CallerPkgPath: prev.PkgPath(),
		CallerClass:   classifyRealm(0, prev),
		Action:        "timelock:" + qa.Action,
		Recipient:     qa.Recipient,
		Amount:        qa.Amount,
		Memo:          qa.Memo,
	})
	chain.Emit(
		EventTypeExecuted,
		"engine", e.name,
		"id", strconv.FormatUint(qa.ID, 10),
		"executor", prev.Address().String(),
		"amount", strconv.FormatInt(qa.Amount, 10),
	)
	return qa, d, nil
}

// CancelQueued cancels a pending timelocked action (owner OR guardian).
func (e *Engine) CancelQueued(_ int, rlm realm, id uint64) error {
	caller, err := e.assertOwnerOrGuardian(0, rlm)
	if err != nil {
		return err
	}
	v := e.queued.Get(seqid.ID(id).String())
	if v == nil {
		return ErrQueueNotFound
	}
	qa := v.(*QueuedAction)
	if qa.Executed || qa.Canceled {
		return ErrQueueSettled
	}
	qa.Canceled = true
	chain.Emit(
		EventTypeCanceled,
		"engine", e.name,
		"id", strconv.FormatUint(qa.ID, 10),
		"by", caller.String(),
	)
	return nil
}

// GetQueued returns a copy of a queued action by ID.
func (e *Engine) GetQueued(id uint64) (QueuedAction, bool) {
	v := e.queued.Get(seqid.ID(id).String())
	if v == nil {
		return QueuedAction{}, false
	}
	return *(v.(*QueuedAction)), true
}

// PendingQueuedActions returns all queued actions that have not yet been executed or canceled.
func (e *Engine) PendingQueuedActions() []QueuedAction {
	out := make([]QueuedAction, 0)
	e.queued.ReverseIterate("", "", func(_ string, v any) bool {
		qa := v.(*QueuedAction)
		if !qa.Executed && !qa.Canceled {
			out = append(out, *qa)
		}
		return false
	})
	return out
}

// --- Read-Only Inspection & Stats ---

// Stats returns live firewall metrics and rolling-window utilization at the current block time.
func (e *Engine) Stats() Stats {
	now := time.Now().Unix()
	usedSpend, usedCalls := e.windowTotalsAt(now)
	pending := 0
	e.queued.Iterate("", "", func(_ string, v any) bool {
		qa := v.(*QueuedAction)
		if !qa.Executed && !qa.Canceled {
			pending++
		}
		return false
	})
	return Stats{
		Paused:             e.paused,
		PauseReason:        e.pauseReason,
		PausedAt:           e.pausedAt,
		WindowSpendUsed:    usedSpend,
		WindowSpendCap:     e.policy.MaxPerWindow,
		WindowCallsUsed:    usedCalls,
		WindowCallsCap:     e.policy.MaxCallsPerWindow,
		TotalAllowed:       e.totalAllowed,
		TotalDenied:        e.totalDenied,
		TotalVolumeAllowed: e.totalVolumeAllowed,
		TotalVolumeBlocked: e.totalVolumeBlocked,
		PendingQueued:      pending,
		AllowedRealmCount:  e.allowedRealms.Size(),
		AllowedCallerCount: e.allowedCallers.Size(),
		AllowedRecipCount:  e.allowedRecipients.Size(),
		RevokedSessCount:   e.revokedSessions.Size(),
	}
}

// RecentDecisions returns up to limit most recent audit log entries (newest first).
func (e *Engine) RecentDecisions(limit int) []Decision {
	n := len(e.auditLog)
	if n == 0 {
		return nil
	}
	if limit <= 0 || limit > n {
		limit = n
	}
	out := make([]Decision, 0, limit)
	for i := n - 1; i >= n-limit; i-- {
		out = append(out, e.auditLog[i])
	}
	return out
}

// AllowedRealms returns the sorted list of allowlisted CodeRealm paths.
func (e *Engine) AllowedRealms() []string {
	out := make([]string, 0, e.allowedRealms.Size())
	e.allowedRealms.Iterate("", "", func(k string, _ any) bool {
		out = append(out, k)
		return false
	})
	return out
}

// AllowedCallers returns the sorted list of allowlisted EOA addresses.
func (e *Engine) AllowedCallers() []string {
	out := make([]string, 0, e.allowedCallers.Size())
	e.allowedCallers.Iterate("", "", func(k string, _ any) bool {
		out = append(out, k)
		return false
	})
	return out
}

// AllowedRecipients returns the sorted list of allowlisted recipient addresses.
func (e *Engine) AllowedRecipients() []string {
	out := make([]string, 0, e.allowedRecipients.Size())
	e.allowedRecipients.Iterate("", "", func(k string, _ any) bool {
		out = append(out, k)
		return false
	})
	return out
}

// RevokedSessions returns the sorted list of revoked protocol session key addresses.
func (e *Engine) RevokedSessions() []string {
	out := make([]string, 0, e.revokedSessions.Size())
	e.revokedSessions.Iterate("", "", func(k string, _ any) bool {
		out = append(out, k)
		return false
	})
	return out
}

// --- Internal Helpers ---

func classifyRealm(_ int, prev realm) CallerClass {
	if prev.IsEphemeral() {
		return CallerEphemeralRun
	}
	if prev.IsCode() {
		return CallerCodeRealm
	}
	if prev.IsUserCall() {
		return CallerUserCall
	}
	return CallerUnknown
}

func (e *Engine) pruneWindow(now int64) {
	if e.policy.WindowSeconds <= 0 || len(e.windowRecords) == 0 {
		return
	}
	cutoff := now - e.policy.WindowSeconds
	keep := 0
	for _, rec := range e.windowRecords {
		if rec.timestamp > cutoff {
			e.windowRecords[keep] = rec
			keep++
		}
	}
	e.windowRecords = e.windowRecords[:keep]
}

func (e *Engine) windowTotals() (int64, int64) {
	var sum int64
	for _, rec := range e.windowRecords {
		sum += rec.amount
	}
	return sum, int64(len(e.windowRecords))
}

func (e *Engine) windowTotalsAt(now int64) (int64, int64) {
	if e.policy.WindowSeconds <= 0 {
		return 0, 0
	}
	cutoff := now - e.policy.WindowSeconds
	var sum int64
	var calls int64
	for _, rec := range e.windowRecords {
		if rec.timestamp > cutoff {
			sum += rec.amount
			calls++
		}
	}
	return sum, calls
}

func (e *Engine) commitSessionUsage(sessAddr address, amount, now int64) {
	key := sessAddr.String()
	v := e.sessionUsage.Get(key)
	var u *SessionUsage
	if v == nil {
		u = &SessionUsage{PubKeyAddr: sessAddr}
		e.sessionUsage.Set(key, u)
	} else {
		u = v.(*SessionUsage)
	}
	u.Spent += amount
	u.Calls++
	u.LastUsedAt = now
}

func (e *Engine) recordDecision(d Decision) Decision {
	e.nextDecisionID++
	d.ID = e.nextDecisionID

	if d.Allowed {
		e.totalAllowed++
		if d.Amount > 0 {
			e.totalVolumeAllowed += d.Amount
		}
	} else {
		e.totalDenied++
		if d.Amount > 0 {
			e.totalVolumeBlocked += d.Amount
		}
	}

	if len(e.auditLog) >= maxAuditEntries {
		copy(e.auditLog, e.auditLog[1:])
		e.auditLog[maxAuditEntries-1] = d
	} else {
		e.auditLog = append(e.auditLog, d)
	}

	verdict := "DENY"
	if d.Allowed {
		verdict = "ALLOW"
	}
	chain.Emit(
		EventTypeDecision,
		"engine", e.name,
		"id", strconv.FormatUint(d.ID, 10),
		"verdict", verdict,
		"reason", string(d.Reason),
		"caller", d.CallerAddr.String(),
		"caller_class", string(d.CallerClass),
		"caller_pkg", d.CallerPkgPath,
		"is_session", strconv.FormatBool(d.IsSession),
		"action", d.Action,
		"amount", strconv.FormatInt(d.Amount, 10),
	)
	return d
}

// FormatUGNOT formats a ugnot integer amount cleanly (e.g. "250,000 ugnot (0.250000 GNOT)").
func FormatUGNOT(amount int64) string {
	sign := ""
	if amount < 0 {
		sign = "-"
		amount = -amount
	}
	whole := amount / 1_000_000
	frac := amount % 1_000_000
	return ufmt.Sprintf("%s%d.%06d GNOT (%s%d ugnot)", sign, whole, frac, sign, amount)
}

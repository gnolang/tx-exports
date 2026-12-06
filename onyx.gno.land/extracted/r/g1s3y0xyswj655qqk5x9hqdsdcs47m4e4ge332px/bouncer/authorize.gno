package bouncer

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"
)

// AuthorizeAndReserve evaluates a proposed action and records the decision.
// On ALLOW it reserves window usage immediately. The protected application
// must execute and call MarkExecuted in the same transaction.
func AuthorizeAndReserve(cur realm, requestID string, owner address, actionType string, recipient address, amountUgnot int64, context string) string {
	targetPath := callerTarget(cur, owner)
	validateRequestIdentity(requestID, owner, actionType, context)

	key := requestKey(owner, targetPath, requestID)
	if existing, ok := requests[key]; ok {
		chain.Emit("AuthorizationReplayBlocked", "request_id", requestID, "owner", owner.String(), "target_path", targetPath, "existing_status", existing.status)
		return decisionJSON(DecisionBlock, "duplicate request ID for owner and target", []string{"duplicate request ID for owner and target"}, nil, nil, requestID, owner, targetPath, actionType, recipient, amountUgnot, StatusBlocked)
	}

	nowUnix := time.Now().Unix()
	height := runtime.ChainHeight()
	result := evaluate(owner, targetPath, actionType, recipient, amountUgnot, nowUnix, false)

	req := &request{
		key:               key,
		requestID:         requestID,
		owner:             owner,
		targetPath:        targetPath,
		actionType:        actionType,
		recipient:         recipient,
		amountUgnot:       amountUgnot,
		context:           strings.TrimSpace(context),
		decision:          result.decision,
		reason:            result.reason,
		reasons:           result.reasons,
		passedPolicyIDs:   result.passedPolicyIDs,
		failedPolicyIDs:   result.failedPolicyIDs,
		requiredApprovals: result.requiredApprovals,
		approvers:         result.approvers,
		createdHeight:     height,
		createdUnix:       nowUnix,
		updatedHeight:     height,
	}

	switch result.decision {
	case DecisionAllow:
		reserveUsage(result.applicable, amountUgnot, nowUnix)
		req.reservedHeight = height
		req.expiresUnix = nowUnix + 3600
		setRequestStatus(req, StatusAllowed)
	case DecisionRequireApproval:
		req.expiresUnix = nowUnix + approvalTTLSeconds
		setRequestStatus(req, StatusPendingApproval)
	default:
		req.expiresUnix = nowUnix
		setRequestStatus(req, StatusBlocked)
	}

	requests[key] = req
	requestOrder = append(requestOrder, key)
	acct := ensureAccount(owner)
	acct.requestKeys = append(acct.requestKeys, key)
	acct.updatedHeight = height
	statRequests++

	chain.Emit("AuthorizationDecision", "request_id", requestID, "owner", owner.String(), "target_path", targetPath, "action_type", actionType, "recipient", recipient.String(), "amount_ugnot", strconv.Itoa(int(amountUgnot)), "decision", req.decision, "status", req.status, "reason", req.reason)
	return requestJSON(req)
}

// ApproveRequest records one approval from a configured approver.
func ApproveRequest(cur realm, owner address, targetPath, requestID string) string {
	approver := requireDirectUser(cur)
	req := requireRequest(owner, targetPath, requestID)
	if expireIfNeeded(req) {
		return requestJSON(req)
	}
	if req.status != StatusPendingApproval {
		panic("request is not pending approval")
	}
	requireApprover(req, approver)
	if containsAddress(req.approvals, approver) {
		panic("duplicate approval")
	}
	if containsAddress(req.rejections, approver) {
		panic("approver already rejected this request")
	}
	req.approvals = append(req.approvals, approver)
	req.updatedHeight = runtime.ChainHeight()
	if int64(len(req.approvals)) >= req.requiredApprovals {
		setRequestStatus(req, StatusApproved)
		req.reason = "required approvals received"
		req.reasons = append(req.reasons, "required approvals received")
	}
	chain.Emit("AuthorizationApproved", "request_id", req.requestID, "owner", owner.String(), "target_path", targetPath, "approver", approver.String(), "approvals", strconv.Itoa(len(req.approvals)), "required_approvals", strconv.Itoa(int(req.requiredApprovals)), "status", req.status)
	return requestJSON(req)
}

// RejectRequest rejects a pending request. One authorized rejection is final.
func RejectRequest(cur realm, owner address, targetPath, requestID string) string {
	approver := requireDirectUser(cur)
	req := requireRequest(owner, targetPath, requestID)
	if expireIfNeeded(req) {
		return requestJSON(req)
	}
	if req.status != StatusPendingApproval {
		panic("request is not pending approval")
	}
	requireApprover(req, approver)
	if containsAddress(req.approvals, approver) {
		panic("approver already approved this request")
	}
	if containsAddress(req.rejections, approver) {
		panic("duplicate rejection")
	}
	req.rejections = append(req.rejections, approver)
	req.reason = "rejected by authorized approver"
	req.reasons = append(req.reasons, "rejected by authorized approver")
	req.updatedHeight = runtime.ChainHeight()
	setRequestStatus(req, StatusRejected)
	chain.Emit("AuthorizationRejected", "request_id", req.requestID, "owner", owner.String(), "target_path", targetPath, "approver", approver.String())
	return requestJSON(req)
}

// ConsumeApproved rechecks and consumes a fully approved request. The
// protected application must execute in the same transaction after ALLOW.
func ConsumeApproved(cur realm, requestID string, owner address, actionType string, recipient address, amountUgnot int64) string {
	targetPath := callerTarget(cur, owner)
	validateRequestIdentity(requestID, owner, actionType, "")
	req := requireRequest(owner, targetPath, requestID)
	if expireIfNeeded(req) {
		return requestJSON(req)
	}
	if req.status != StatusApproved {
		panic("request is not approved")
	}
	if req.actionType != actionType || req.recipient != recipient || req.amountUgnot != amountUgnot {
		panic("approved request fields do not match execution")
	}

	nowUnix := time.Now().Unix()
	result := evaluate(owner, targetPath, actionType, recipient, amountUgnot, nowUnix, true)
	req.passedPolicyIDs = result.passedPolicyIDs
	req.failedPolicyIDs = result.failedPolicyIDs
	req.reasons = append(req.reasons, result.reasons...)
	req.updatedHeight = runtime.ChainHeight()
	if result.decision != DecisionAllow {
		req.reason = result.reason
		chain.Emit("ApprovedConsumptionBlocked", "request_id", req.requestID, "owner", owner.String(), "target_path", targetPath, "reason", result.reason)
		return decisionJSON(DecisionBlock, result.reason, result.reasons, result.passedPolicyIDs, result.failedPolicyIDs, requestID, owner, targetPath, actionType, recipient, amountUgnot, req.status)
	}

	reserveUsage(result.applicable, amountUgnot, nowUnix)
	req.decision = DecisionAllow
	req.reason = "approved request consumed for execution"
	req.reservedHeight = runtime.ChainHeight()
	req.executedHeight = req.reservedHeight
	setRequestStatus(req, StatusExecuted)
	chain.Emit("AuthorizationExecuted", "request_id", req.requestID, "owner", owner.String(), "target_path", targetPath, "amount_ugnot", strconv.Itoa(int(amountUgnot)))
	return requestJSON(req)
}

// MarkExecuted confirms same-transaction execution after an ALLOW decision.
func MarkExecuted(cur realm, requestID string, owner address) string {
	targetPath := callerTarget(cur, owner)
	req := requireRequest(owner, targetPath, requestID)
	if req.status != StatusAllowed {
		panic("request is not in allowed state")
	}
	height := runtime.ChainHeight()
	if req.reservedHeight != height {
		panic("allowed reservation is stale; authorize again in the execution transaction")
	}
	if acct, ok := accounts[owner]; ok && acct.emergencyPaused {
		panic("emergency pause is active")
	}
	if !hasTrustedApplicablePolicy(owner, targetPath, req.actionType) {
		panic("no active trusted policy remains for this request")
	}
	req.executedHeight = height
	req.updatedHeight = height
	req.reason = "execution confirmed by protected application"
	setRequestStatus(req, StatusExecuted)
	chain.Emit("AuthorizationExecuted", "request_id", req.requestID, "owner", owner.String(), "target_path", targetPath, "amount_ugnot", strconv.Itoa(int(req.amountUgnot)))
	return requestJSON(req)
}

// CancelAuthorization cancels a pending, approved, or reserved request.
// Reserved window usage is not refunded, which prevents cancel and retry
// from bypassing spending or action limits.
func CancelAuthorization(cur realm, requestID string, owner address) string {
	targetPath := callerTarget(cur, owner)
	req := requireRequest(owner, targetPath, requestID)
	if expireIfNeeded(req) {
		return requestJSON(req)
	}
	if req.status != StatusPendingApproval && req.status != StatusApproved && req.status != StatusAllowed {
		panic("request cannot be cancelled in its current state")
	}
	req.reason = "cancelled before execution"
	req.reasons = append(req.reasons, "cancelled before execution")
	req.updatedHeight = runtime.ChainHeight()
	setRequestStatus(req, StatusCancelled)
	chain.Emit("AuthorizationCancelled", "request_id", req.requestID, "owner", owner.String(), "target_path", targetPath)
	return requestJSON(req)
}

// ExpireRequest records expiry for a pending or approved request whose
// approval window has passed. Anyone may call it. It changes nothing before
// the expiry time, so protected applications can sync locked funds safely.
func ExpireRequest(cur realm, owner address, targetPath, requestID string) string {
	prev := cur.Previous()
	if !prev.IsUserCall() && prev.PkgPath() != targetPath {
		panic("only a direct user or the target realm can expire a request")
	}
	req := requireRequest(owner, targetPath, requestID)
	expireIfNeeded(req)
	return requestJSON(req)
}

// EvaluateJSON is a read-only simulation. It records nothing and reserves no
// usage. The target path is explicit because no caller realm is crossing.
func EvaluateJSON(owner address, targetPath, actionType string, recipient address, amountUgnot int64) string {
	if !owner.IsValid() {
		return decisionJSON(DecisionBlock, "invalid owner address", []string{"invalid owner address"}, nil, nil, "", owner, targetPath, actionType, recipient, amountUgnot, StatusBlocked)
	}
	if targetPath != directTarget && !isValidRealmPath(targetPath) {
		return decisionJSON(DecisionBlock, "invalid target realm path", []string{"invalid target realm path"}, nil, nil, "", owner, targetPath, actionType, recipient, amountUgnot, StatusBlocked)
	}
	if !isValidToken(actionType, maxActionTypeLength) {
		return decisionJSON(DecisionBlock, "invalid action type", []string{"invalid action type"}, nil, nil, "", owner, targetPath, actionType, recipient, amountUgnot, StatusBlocked)
	}
	result := evaluate(owner, targetPath, actionType, recipient, amountUgnot, time.Now().Unix(), false)
	status := StatusBlocked
	if result.decision == DecisionAllow {
		status = StatusAllowed
	} else if result.decision == DecisionRequireApproval {
		status = StatusPendingApproval
	}
	return decisionJSON(result.decision, result.reason, result.reasons, result.passedPolicyIDs, result.failedPolicyIDs, "", owner, targetPath, actionType, recipient, amountUgnot, status)
}

func callerTarget(cur realm, owner address) string {
	prev := cur.Previous()
	if prev.IsUserCall() {
		if prev.Address() != owner {
			panic("direct authorization owner must match caller")
		}
		return directTarget
	}
	targetPath := prev.PkgPath()
	if targetPath == "" {
		panic("unable to derive caller target")
	}
	return targetPath
}

func validateRequestIdentity(requestID string, owner address, actionType, context string) {
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	if !isValidToken(requestID, maxRequestIDLength) {
		panic("invalid request ID")
	}
	if !isValidToken(actionType, maxActionTypeLength) {
		panic("invalid action type")
	}
	if len(context) > maxContextLength {
		panic("request context is too long")
	}
}

func requestKey(owner address, targetPath, requestID string) string {
	return owner.String() + "|" + targetPath + "|" + requestID
}

func requireRequest(owner address, targetPath, requestID string) *request {
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	if targetPath != directTarget && !isValidRealmPath(targetPath) {
		panic("invalid target realm path")
	}
	if !isValidToken(requestID, maxRequestIDLength) {
		panic("invalid request ID")
	}
	req, ok := requests[requestKey(owner, targetPath, requestID)]
	if !ok {
		panic("request not found")
	}
	return req
}

func requireApprover(req *request, approver address) {
	if approver == req.owner {
		panic("owner cannot approve or reject their own request")
	}
	if !containsAddress(req.approvers, approver) {
		panic("caller is not an authorized approver")
	}
}

func expireIfNeeded(req *request) bool {
	if req.status != StatusPendingApproval && req.status != StatusApproved {
		return false
	}
	if time.Now().Unix() <= req.expiresUnix {
		return false
	}
	req.reason = "request expired before execution"
	req.reasons = append(req.reasons, "request expired before execution")
	req.updatedHeight = runtime.ChainHeight()
	setRequestStatus(req, StatusExpired)
	chain.Emit("AuthorizationExpired", "request_id", req.requestID, "owner", req.owner.String(), "target_path", req.targetPath)
	return true
}

func evaluate(owner address, targetPath, actionType string, recipient address, amountUgnot, nowUnix int64, consumeApproved bool) evaluation {
	result := evaluation{decision: DecisionBlock}
	if amountUgnot < 0 {
		result.reason = "amount cannot be negative"
		result.reasons = []string{result.reason}
		return result
	}
	if amountUgnot > 0 && !recipient.IsValid() {
		result.reason = "recipient address is invalid"
		result.reasons = []string{result.reason}
		return result
	}
	if recipient != "" && !recipient.IsValid() {
		result.reason = "recipient address is invalid"
		result.reasons = []string{result.reason}
		return result
	}

	acct, ok := accounts[owner]
	if !ok {
		result.reason = "no BOUNCER policies exist for owner"
		result.reasons = []string{result.reason}
		return result
	}
	if acct.emergencyPaused {
		result.reason = "emergency pause is active"
		result.reasons = []string{result.reason}
		return result
	}

	for _, policyID := range acct.policyIDs {
		p, exists := policies[policyID]
		if !exists || p.deleted || !p.active {
			continue
		}
		if p.targetPath != "" && p.targetPath != targetPath {
			continue
		}
		if p.actionType != "" && p.actionType != actionType {
			continue
		}
		if targetPath != directTarget && !containsString(p.trustedTargets, targetPath) {
			continue
		}
		result.applicable = append(result.applicable, p)
	}

	if len(result.applicable) == 0 {
		if targetPath == directTarget {
			result.reason = "no active applicable policy exists"
		} else {
			result.reason = "target realm is not trusted by an active applicable policy"
		}
		result.reasons = []string{result.reason}
		return result
	}

	hardFailures := []string{}
	for _, p := range result.applicable {
		failures := evaluatePolicy(p, recipient, amountUgnot, nowUnix)
		if len(failures) == 0 {
			result.passedPolicyIDs = append(result.passedPolicyIDs, p.id)
		} else {
			result.failedPolicyIDs = append(result.failedPolicyIDs, p.id)
			for _, failure := range failures {
				hardFailures = append(hardFailures, p.id+": "+failure)
			}
		}

		if !consumeApproved && p.approvalThresholdUgnot > 0 && amountUgnot > p.approvalThresholdUgnot {
			if p.requiredApprovals > result.requiredApprovals {
				result.requiredApprovals = p.requiredApprovals
			}
			for _, approver := range p.approvers {
				if approver != owner && !containsAddress(result.approvers, approver) {
					result.approvers = append(result.approvers, approver)
				}
			}
			result.reasons = append(result.reasons, p.id+": amount exceeds approval threshold")
		}
	}

	if len(hardFailures) > 0 {
		result.decision = DecisionBlock
		result.reason = hardFailures[0]
		result.reasons = append(hardFailures, result.reasons...)
		result.requiredApprovals = 0
		result.approvers = nil
		return result
	}

	if result.requiredApprovals > 0 {
		if int64(len(result.approvers)) < result.requiredApprovals {
			result.decision = DecisionBlock
			result.reason = "approval policy does not have enough distinct approvers"
			result.reasons = append(result.reasons, result.reason)
			result.requiredApprovals = 0
			result.approvers = nil
			return result
		}
		result.decision = DecisionRequireApproval
		result.reason = "additional approval is required"
		return result
	}

	result.decision = DecisionAllow
	result.reason = "all applicable policies passed"
	result.reasons = append(result.reasons, result.reason)
	return result
}

func evaluatePolicy(p *policy, recipient address, amountUgnot, nowUnix int64) []string {
	failures := []string{}
	if p.emergencyPaused {
		failures = append(failures, "policy emergency pause is active")
	}
	if p.maxAmountUgnot > 0 && amountUgnot > p.maxAmountUgnot {
		failures = append(failures, "amount exceeds maximum transfer amount")
	}
	if recipient != "" && containsAddress(p.blockedRecipients, recipient) {
		failures = append(failures, "recipient is blocklisted")
	}
	if len(p.approvedRecipients) > 0 && !containsAddress(p.approvedRecipients, recipient) {
		failures = append(failures, "recipient is not on the approved recipient list")
	}

	spent, actions := effectiveUsage(p, nowUnix)
	if p.windowLimitUgnot > 0 {
		if amountUgnot > p.windowLimitUgnot || spent > p.windowLimitUgnot-amountUgnot {
			failures = append(failures, "amount exceeds window spending limit")
		}
	}
	if p.maxActions > 0 && actions >= p.maxActions {
		failures = append(failures, "maximum actions in window reached")
	}
	return failures
}

func effectiveUsage(p *policy, nowUnix int64) (int64, int64) {
	if p.windowSeconds == 0 || p.windowStartUnix == 0 {
		return p.spentInWindowUgnot, p.actionsInWindow
	}
	if nowUnix >= p.windowStartUnix+p.windowSeconds {
		return 0, 0
	}
	return p.spentInWindowUgnot, p.actionsInWindow
}

func reserveUsage(applicable []*policy, amountUgnot, nowUnix int64) {
	for _, p := range applicable {
		if p.windowSeconds > 0 && (p.windowStartUnix == 0 || nowUnix >= p.windowStartUnix+p.windowSeconds) {
			p.windowStartUnix = nowUnix
			p.spentInWindowUgnot = 0
			p.actionsInWindow = 0
		}
		p.spentInWindowUgnot += amountUgnot
		p.actionsInWindow++
		p.updatedHeight = runtime.ChainHeight()
	}
}

func hasTrustedApplicablePolicy(owner address, targetPath, actionType string) bool {
	acct, ok := accounts[owner]
	if !ok || acct.emergencyPaused {
		return false
	}
	for _, policyID := range acct.policyIDs {
		p, exists := policies[policyID]
		if !exists || p.deleted || !p.active || p.emergencyPaused {
			continue
		}
		if p.targetPath != "" && p.targetPath != targetPath {
			continue
		}
		if p.actionType != "" && p.actionType != actionType {
			continue
		}
		if targetPath != directTarget && !containsString(p.trustedTargets, targetPath) {
			continue
		}
		return true
	}
	return false
}

func setRequestStatus(req *request, status string) {
	switch req.status {
	case StatusAllowed:
		statAllowed--
	case StatusBlocked:
		statBlocked--
	case StatusPendingApproval:
		statPending--
	case StatusApproved:
		statApproved--
	case StatusRejected:
		statRejected--
	case StatusExecuted:
		statExecuted--
	case StatusExpired:
		statExpired--
	case StatusCancelled:
		statCancelled--
	}
	req.status = status
	switch status {
	case StatusAllowed:
		statAllowed++
	case StatusBlocked:
		statBlocked++
	case StatusPendingApproval:
		statPending++
	case StatusApproved:
		statApproved++
	case StatusRejected:
		statRejected++
	case StatusExecuted:
		statExecuted++
	case StatusExpired:
		statExpired++
	case StatusCancelled:
		statCancelled++
	}
}

// Package bouncer is a reusable on-chain transaction policy engine.
//
// BOUNCER does not intercept transactions. A protected application must call
// AuthorizeAndReserve, obey the returned decision, and execute only on ALLOW
// or after ConsumeApproved succeeds for a fully approved request.
package bouncer

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"
)

const (
	DecisionAllow           = "ALLOW"
	DecisionBlock           = "BLOCK"
	DecisionRequireApproval = "REQUIRE_APPROVAL"

	StatusAllowed         = "ALLOWED"
	StatusBlocked         = "BLOCKED"
	StatusPendingApproval = "PENDING_APPROVAL"
	StatusApproved        = "APPROVED"
	StatusRejected        = "REJECTED"
	StatusExecuted        = "EXECUTED"
	StatusExpired         = "EXPIRED"
	StatusCancelled       = "CANCELLED"

	directTarget           = "direct"
	approvalTTLSeconds     = int64(7 * 24 * 60 * 60)
	maxPoliciesPerOwner    = 64
	maxListItems           = 32
	maxApprovers           = 16
	maxNameLength          = 64
	maxDescriptionLength   = 280
	maxContextLength       = 280
	maxRequestIDLength     = 96
	maxActionTypeLength    = 64
	maxTargetPathLength    = 220
	minWindowSeconds       = int64(60)
	maxWindowSeconds       = int64(366 * 24 * 60 * 60)
	maxActionsPerWindowCap = int64(1000000)
)

type account struct {
	owner           address
	emergencyPaused bool
	policyIDs       []string
	requestKeys     []string
	createdHeight   int64
	updatedHeight   int64
}

type policy struct {
	id                     string
	owner                  address
	name                   string
	description            string
	targetPath             string
	actionType             string
	active                 bool
	deleted                bool
	emergencyPaused        bool
	maxAmountUgnot         int64
	windowLimitUgnot       int64
	windowSeconds          int64
	maxActions             int64
	approvedRecipients     []address
	blockedRecipients      []address
	trustedTargets         []string
	approvalThresholdUgnot int64
	requiredApprovals      int64
	approvers              []address
	windowStartUnix        int64
	spentInWindowUgnot     int64
	actionsInWindow        int64
	version                int64
	createdHeight          int64
	updatedHeight          int64
	history                []string
}

type request struct {
	key               string
	requestID         string
	owner             address
	targetPath        string
	actionType        string
	recipient         address
	amountUgnot       int64
	context           string
	decision          string
	status            string
	reason            string
	reasons           []string
	passedPolicyIDs   []string
	failedPolicyIDs   []string
	requiredApprovals int64
	approvers         []address
	approvals         []address
	rejections        []address
	createdHeight     int64
	createdUnix       int64
	expiresUnix       int64
	reservedHeight    int64
	executedHeight    int64
	updatedHeight     int64
}

type evaluation struct {
	decision          string
	reason            string
	reasons           []string
	passedPolicyIDs   []string
	failedPolicyIDs   []string
	applicable        []*policy
	requiredApprovals int64
	approvers         []address
}

var (
	accounts     map[address]*account
	policies     map[string]*policy
	requests     map[string]*request
	policyOrder  []string
	requestOrder []string
	nextPolicyID int64

	statAccounts       int64
	statPolicies       int64
	statActivePolicies int64
	statRequests       int64
	statAllowed        int64
	statBlocked        int64
	statPending        int64
	statApproved       int64
	statRejected       int64
	statExecuted       int64
	statExpired        int64
	statCancelled      int64
)

func init() {
	accounts = make(map[address]*account)
	policies = make(map[string]*policy)
	requests = make(map[string]*request)
	nextPolicyID = 1
}

// CreatePolicy creates a policy for the direct caller. Lists are comma
// separated. Amounts are ugnot. A zero limit disables that limit.
func CreatePolicy(cur realm, name, description, targetPath, actionType string, maxAmountUgnot, windowLimitUgnot, windowSeconds, maxActions int64, approvedRecipientsCSV, blockedRecipientsCSV, trustedTargetsCSV string, approvalThresholdUgnot, requiredApprovals int64, approversCSV string) string {
	owner := requireDirectUser(cur)
	acct := ensureAccount(owner)
	if countLivePolicies(acct) >= maxPoliciesPerOwner {
		panic("policy limit reached for owner")
	}

	p := buildPolicy(owner, name, description, targetPath, actionType, maxAmountUgnot, windowLimitUgnot, windowSeconds, maxActions, approvedRecipientsCSV, blockedRecipientsCSV, trustedTargetsCSV, approvalThresholdUgnot, requiredApprovals, approversCSV)
	p.id = "pol-" + strconv.Itoa(int(nextPolicyID))
	nextPolicyID++
	p.active = true
	p.version = 1
	p.createdHeight = runtime.ChainHeight()
	p.updatedHeight = p.createdHeight
	p.history = []string{"created at height " + strconv.Itoa(int(p.createdHeight))}

	policies[p.id] = p
	policyOrder = append(policyOrder, p.id)
	acct.policyIDs = append(acct.policyIDs, p.id)
	acct.updatedHeight = p.updatedHeight
	statPolicies++
	statActivePolicies++

	chain.Emit("PolicyCreated", "policy_id", p.id, "owner", owner.String(), "target_path", p.targetPath, "action_type", p.actionType)
	return policyJSON(p)
}

// UpdatePolicy replaces the editable fields of a policy owned by the caller.
// Usage counters are preserved so an edit cannot erase window history.
func UpdatePolicy(cur realm, policyID, name, description, targetPath, actionType string, maxAmountUgnot, windowLimitUgnot, windowSeconds, maxActions int64, approvedRecipientsCSV, blockedRecipientsCSV, trustedTargetsCSV string, approvalThresholdUgnot, requiredApprovals int64, approversCSV string) string {
	owner := requireDirectUser(cur)
	p := requireOwnedPolicy(owner, policyID)
	updated := buildPolicy(owner, name, description, targetPath, actionType, maxAmountUgnot, windowLimitUgnot, windowSeconds, maxActions, approvedRecipientsCSV, blockedRecipientsCSV, trustedTargetsCSV, approvalThresholdUgnot, requiredApprovals, approversCSV)

	p.name = updated.name
	p.description = updated.description
	p.targetPath = updated.targetPath
	p.actionType = updated.actionType
	p.maxAmountUgnot = updated.maxAmountUgnot
	p.windowLimitUgnot = updated.windowLimitUgnot
	if p.windowSeconds != updated.windowSeconds {
		p.windowStartUnix = time.Now().Unix()
	}
	p.windowSeconds = updated.windowSeconds
	p.maxActions = updated.maxActions
	p.approvedRecipients = updated.approvedRecipients
	p.blockedRecipients = updated.blockedRecipients
	p.trustedTargets = updated.trustedTargets
	p.approvalThresholdUgnot = updated.approvalThresholdUgnot
	p.requiredApprovals = updated.requiredApprovals
	p.approvers = updated.approvers
	p.version++
	p.updatedHeight = runtime.ChainHeight()
	appendPolicyHistory(p, "updated at height "+strconv.Itoa(int(p.updatedHeight)))

	chain.Emit("PolicyUpdated", "policy_id", p.id, "owner", owner.String(), "version", strconv.Itoa(int(p.version)))
	return policyJSON(p)
}

// SetPolicyActive activates or deactivates a policy owned by the caller.
func SetPolicyActive(cur realm, policyID string, active bool) string {
	owner := requireDirectUser(cur)
	p := requireOwnedPolicy(owner, policyID)
	if p.active != active {
		p.active = active
		if active {
			statActivePolicies++
		} else {
			statActivePolicies--
		}
	}
	p.version++
	p.updatedHeight = runtime.ChainHeight()
	state := "deactivated"
	if active {
		state = "activated"
	}
	appendPolicyHistory(p, state+" at height "+strconv.Itoa(int(p.updatedHeight)))
	chain.Emit("PolicyActiveChanged", "policy_id", p.id, "owner", owner.String(), "active", strconv.FormatBool(active))
	return policyJSON(p)
}

// SetPolicyEmergencyPause pauses or resumes one policy owned by the caller.
func SetPolicyEmergencyPause(cur realm, policyID string, paused bool) string {
	owner := requireDirectUser(cur)
	p := requireOwnedPolicy(owner, policyID)
	p.emergencyPaused = paused
	p.version++
	p.updatedHeight = runtime.ChainHeight()
	state := "resumed"
	if paused {
		state = "emergency paused"
	}
	appendPolicyHistory(p, state+" at height "+strconv.Itoa(int(p.updatedHeight)))
	chain.Emit("PolicyEmergencyPauseChanged", "policy_id", p.id, "owner", owner.String(), "paused", strconv.FormatBool(paused))
	return policyJSON(p)
}

// DeletePolicy tombstones a policy owned by the caller. The record remains
// available for audit history, but it can never authorize another action.
func DeletePolicy(cur realm, policyID string) string {
	owner := requireDirectUser(cur)
	p := requireOwnedPolicy(owner, policyID)
	if p.active {
		statActivePolicies--
	}
	p.active = false
	p.deleted = true
	p.version++
	p.updatedHeight = runtime.ChainHeight()
	appendPolicyHistory(p, "deleted at height "+strconv.Itoa(int(p.updatedHeight)))
	chain.Emit("PolicyDeleted", "policy_id", p.id, "owner", owner.String())
	return policyJSON(p)
}

// SetEmergencyPause pauses or resumes every authorization for the caller.
func SetEmergencyPause(cur realm, paused bool) string {
	owner := requireDirectUser(cur)
	acct := ensureAccount(owner)
	acct.emergencyPaused = paused
	acct.updatedHeight = runtime.ChainHeight()
	chain.Emit("EmergencyPauseChanged", "owner", owner.String(), "paused", strconv.FormatBool(paused))
	return accountJSON(acct)
}

func buildPolicy(owner address, name, description, targetPath, actionType string, maxAmountUgnot, windowLimitUgnot, windowSeconds, maxActions int64, approvedRecipientsCSV, blockedRecipientsCSV, trustedTargetsCSV string, approvalThresholdUgnot, requiredApprovals int64, approversCSV string) *policy {
	name = strings.TrimSpace(name)
	description = strings.TrimSpace(description)
	targetPath = strings.TrimSpace(targetPath)
	actionType = strings.TrimSpace(actionType)

	if len(name) == 0 || len(name) > maxNameLength {
		panic("policy name must be 1 to 64 bytes")
	}
	if len(description) > maxDescriptionLength {
		panic("policy description is too long")
	}
	if targetPath != "" && !isValidRealmPath(targetPath) {
		panic("invalid target realm path")
	}
	if actionType != "" && !isValidToken(actionType, maxActionTypeLength) {
		panic("invalid action type")
	}
	if maxAmountUgnot < 0 || windowLimitUgnot < 0 || approvalThresholdUgnot < 0 {
		panic("amount limits cannot be negative")
	}
	if maxActions < 0 || maxActions > maxActionsPerWindowCap {
		panic("invalid maximum actions")
	}
	if windowSeconds != 0 && (windowSeconds < minWindowSeconds || windowSeconds > maxWindowSeconds) {
		panic("invalid window seconds")
	}
	if (windowLimitUgnot > 0 || maxActions > 0) && windowSeconds == 0 {
		panic("window seconds are required for window limits")
	}

	approved := parseAddressList(approvedRecipientsCSV, maxListItems)
	blocked := parseAddressList(blockedRecipientsCSV, maxListItems)
	trusted := parseTargetList(trustedTargetsCSV)
	approvers := parseAddressList(approversCSV, maxApprovers)

	if approvalThresholdUgnot > 0 {
		if requiredApprovals < 1 || requiredApprovals > maxApprovers {
			panic("required approvals must be between 1 and 16")
		}
		if int64(len(approvers)) < requiredApprovals {
			panic("not enough approvers for required approvals")
		}
		if containsAddress(approvers, owner) {
			panic("owner cannot be an approver for their own policy")
		}
	} else {
		if requiredApprovals != 0 {
			panic("approval threshold is required when required approvals are set")
		}
		approvers = nil
	}

	return &policy{
		owner:                  owner,
		name:                   name,
		description:            description,
		targetPath:             targetPath,
		actionType:             actionType,
		maxAmountUgnot:         maxAmountUgnot,
		windowLimitUgnot:       windowLimitUgnot,
		windowSeconds:          windowSeconds,
		maxActions:             maxActions,
		approvedRecipients:     approved,
		blockedRecipients:      blocked,
		trustedTargets:         trusted,
		approvalThresholdUgnot: approvalThresholdUgnot,
		requiredApprovals:      requiredApprovals,
		approvers:              approvers,
	}
}

func requireDirectUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("direct user call required")
	}
	owner := prev.Address()
	if !owner.IsValid() {
		panic("invalid caller address")
	}
	return owner
}

func ensureAccount(owner address) *account {
	if acct, ok := accounts[owner]; ok {
		return acct
	}
	height := runtime.ChainHeight()
	acct := &account{
		owner:         owner,
		createdHeight: height,
		updatedHeight: height,
	}
	accounts[owner] = acct
	statAccounts++
	return acct
}

func requireOwnedPolicy(owner address, policyID string) *policy {
	p, ok := policies[policyID]
	if !ok || p.deleted {
		panic("policy not found")
	}
	if p.owner != owner {
		panic("policy is not owned by caller")
	}
	return p
}

func countLivePolicies(acct *account) int {
	count := 0
	for _, id := range acct.policyIDs {
		if p, ok := policies[id]; ok && !p.deleted {
			count++
		}
	}
	return count
}

func appendPolicyHistory(p *policy, entry string) {
	p.history = append(p.history, entry)
	if len(p.history) > 20 {
		p.history = p.history[len(p.history)-20:]
	}
}

func parseAddressList(csv string, limit int) []address {
	parts := splitCSV(csv)
	if len(parts) > limit {
		panic("address list is too long")
	}
	out := make([]address, 0, len(parts))
	for _, part := range parts {
		addr := address(part)
		if !addr.IsValid() {
			panic("invalid address in list: " + part)
		}
		if !containsAddress(out, addr) {
			out = append(out, addr)
		}
	}
	return out
}

func parseTargetList(csv string) []string {
	parts := splitCSV(csv)
	if len(parts) > maxListItems {
		panic("trusted target list is too long")
	}
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		if !isValidRealmPath(part) {
			panic("invalid trusted target path: " + part)
		}
		if !containsString(out, part) {
			out = append(out, part)
		}
	}
	return out
}

func splitCSV(csv string) []string {
	csv = strings.TrimSpace(csv)
	if csv == "" {
		return nil
	}
	raw := strings.Split(csv, ",")
	out := make([]string, 0, len(raw))
	for _, part := range raw {
		part = strings.TrimSpace(part)
		if part == "" {
			panic("empty item in comma separated list")
		}
		out = append(out, part)
	}
	return out
}

func isValidRealmPath(path string) bool {
	if len(path) < len("gno.land/r/a") || len(path) > maxTargetPathLength {
		return false
	}
	if !strings.HasPrefix(path, "gno.land/r/") {
		return false
	}
	if strings.Contains(path, "#") || strings.Contains(path, " ") || strings.Contains(path, "//") {
		return false
	}
	for i := 0; i < len(path); i++ {
		c := path[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '/' || c == '.' || c == '_' || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

func isValidToken(value string, maxLength int) bool {
	if len(value) == 0 || len(value) > maxLength {
		return false
	}
	for i := 0; i < len(value); i++ {
		c := value[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-' || c == ':'
		if !ok {
			return false
		}
	}
	return true
}

func containsAddress(list []address, target address) bool {
	for _, item := range list {
		if item == target {
			return true
		}
	}
	return false
}

func containsString(list []string, target string) bool {
	for _, item := range list {
		if item == target {
			return true
		}
	}
	return false
}

package bouncer

import (
	"strconv"
	"strings"
	"time"
)

// PoliciesJSON returns non-deleted policies for an owner as JSON.
func PoliciesJSON(owner address) string {
	if !owner.IsValid() {
		return "[]"
	}
	acct, ok := accounts[owner]
	if !ok {
		return "[]"
	}
	parts := []string{}
	for _, policyID := range acct.policyIDs {
		if p, exists := policies[policyID]; exists && !p.deleted {
			parts = append(parts, policyJSON(p))
		}
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// PolicyJSON returns one policy as JSON, including a deleted tombstone.
func PolicyJSON(policyID string) string {
	p, ok := policies[policyID]
	if !ok {
		return "null"
	}
	return policyJSON(p)
}

// AccountJSON returns account protection state as JSON.
func AccountJSON(owner address) string {
	if !owner.IsValid() {
		return "null"
	}
	acct, ok := accounts[owner]
	if !ok {
		return "{\"owner\":" + jsonString(owner.String()) + ",\"exists\":false,\"emergencyPaused\":false,\"policyCount\":0,\"requestCount\":0}"
	}
	return accountJSON(acct)
}

// RequestsJSON returns newest audit records for an owner as JSON.
func RequestsJSON(owner address, limit int64) string {
	if !owner.IsValid() {
		return "[]"
	}
	acct, ok := accounts[owner]
	if !ok {
		return "[]"
	}
	limit = clampLimit(limit)
	parts := []string{}
	for i := len(acct.requestKeys) - 1; i >= 0 && int64(len(parts)) < limit; i-- {
		if req, exists := requests[acct.requestKeys[i]]; exists {
			parts = append(parts, requestJSON(req))
		}
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// RequestJSON returns one audit record as JSON.
func RequestJSON(owner address, targetPath, requestID string) string {
	if !owner.IsValid() {
		return "null"
	}
	req, ok := requests[requestKey(owner, targetPath, requestID)]
	if !ok {
		return "null"
	}
	return requestJSON(req)
}

// StatsJSON returns aggregate BOUNCER counters as JSON.
func StatsJSON() string {
	return "{" +
		"\"accounts\":" + jsonInt(statAccounts) + "," +
		"\"policies\":" + jsonInt(statPolicies) + "," +
		"\"activePolicies\":" + jsonInt(statActivePolicies) + "," +
		"\"requests\":" + jsonInt(statRequests) + "," +
		"\"allowed\":" + jsonInt(statAllowed) + "," +
		"\"blocked\":" + jsonInt(statBlocked) + "," +
		"\"pendingApproval\":" + jsonInt(statPending) + "," +
		"\"approved\":" + jsonInt(statApproved) + "," +
		"\"rejected\":" + jsonInt(statRejected) + "," +
		"\"executed\":" + jsonInt(statExecuted) + "," +
		"\"expired\":" + jsonInt(statExpired) + "," +
		"\"cancelled\":" + jsonInt(statCancelled) +
		"}"
}

// IsEmergencyPaused reports whether an account emergency pause is active.
func IsEmergencyPaused(owner address) bool {
	acct, ok := accounts[owner]
	return ok && acct.emergencyPaused
}

func accountJSON(acct *account) string {
	return "{" +
		"\"owner\":" + jsonString(acct.owner.String()) + "," +
		"\"exists\":true," +
		"\"emergencyPaused\":" + jsonBool(acct.emergencyPaused) + "," +
		"\"policyCount\":" + jsonInt(int64(countLivePolicies(acct))) + "," +
		"\"requestCount\":" + jsonInt(int64(len(acct.requestKeys))) + "," +
		"\"createdHeight\":" + jsonInt(acct.createdHeight) + "," +
		"\"updatedHeight\":" + jsonInt(acct.updatedHeight) +
		"}"
}

func policyJSON(p *policy) string {
	spent, actions := effectiveUsage(p, time.Now().Unix())
	return "{" +
		"\"id\":" + jsonString(p.id) + "," +
		"\"owner\":" + jsonString(p.owner.String()) + "," +
		"\"name\":" + jsonString(p.name) + "," +
		"\"description\":" + jsonString(p.description) + "," +
		"\"targetPath\":" + jsonString(p.targetPath) + "," +
		"\"actionType\":" + jsonString(p.actionType) + "," +
		"\"active\":" + jsonBool(p.active) + "," +
		"\"deleted\":" + jsonBool(p.deleted) + "," +
		"\"emergencyPaused\":" + jsonBool(p.emergencyPaused) + "," +
		"\"maxAmountUgnot\":" + jsonInt(p.maxAmountUgnot) + "," +
		"\"windowLimitUgnot\":" + jsonInt(p.windowLimitUgnot) + "," +
		"\"windowSeconds\":" + jsonInt(p.windowSeconds) + "," +
		"\"maxActions\":" + jsonInt(p.maxActions) + "," +
		"\"approvedRecipients\":" + jsonAddressArray(p.approvedRecipients) + "," +
		"\"blockedRecipients\":" + jsonAddressArray(p.blockedRecipients) + "," +
		"\"trustedTargets\":" + jsonStringArray(p.trustedTargets) + "," +
		"\"approvalThresholdUgnot\":" + jsonInt(p.approvalThresholdUgnot) + "," +
		"\"requiredApprovals\":" + jsonInt(p.requiredApprovals) + "," +
		"\"approvers\":" + jsonAddressArray(p.approvers) + "," +
		"\"windowStartUnix\":" + jsonInt(p.windowStartUnix) + "," +
		"\"spentInWindowUgnot\":" + jsonInt(spent) + "," +
		"\"actionsInWindow\":" + jsonInt(actions) + "," +
		"\"version\":" + jsonInt(p.version) + "," +
		"\"createdHeight\":" + jsonInt(p.createdHeight) + "," +
		"\"updatedHeight\":" + jsonInt(p.updatedHeight) + "," +
		"\"history\":" + jsonStringArray(p.history) +
		"}"
}

func requestJSON(req *request) string {
	return "{" +
		"\"requestId\":" + jsonString(req.requestID) + "," +
		"\"owner\":" + jsonString(req.owner.String()) + "," +
		"\"targetPath\":" + jsonString(req.targetPath) + "," +
		"\"actionType\":" + jsonString(req.actionType) + "," +
		"\"recipient\":" + jsonString(req.recipient.String()) + "," +
		"\"amountUgnot\":" + jsonInt(req.amountUgnot) + "," +
		"\"context\":" + jsonString(req.context) + "," +
		"\"decision\":" + jsonString(req.decision) + "," +
		"\"status\":" + jsonString(req.status) + "," +
		"\"reason\":" + jsonString(req.reason) + "," +
		"\"reasons\":" + jsonStringArray(req.reasons) + "," +
		"\"passedPolicyIds\":" + jsonStringArray(req.passedPolicyIDs) + "," +
		"\"failedPolicyIds\":" + jsonStringArray(req.failedPolicyIDs) + "," +
		"\"requiredApprovals\":" + jsonInt(req.requiredApprovals) + "," +
		"\"approvers\":" + jsonAddressArray(req.approvers) + "," +
		"\"approvals\":" + jsonAddressArray(req.approvals) + "," +
		"\"rejections\":" + jsonAddressArray(req.rejections) + "," +
		"\"createdHeight\":" + jsonInt(req.createdHeight) + "," +
		"\"createdUnix\":" + jsonInt(req.createdUnix) + "," +
		"\"expiresUnix\":" + jsonInt(req.expiresUnix) + "," +
		"\"reservedHeight\":" + jsonInt(req.reservedHeight) + "," +
		"\"executedHeight\":" + jsonInt(req.executedHeight) + "," +
		"\"updatedHeight\":" + jsonInt(req.updatedHeight) +
		"}"
}

func decisionJSON(decision, reason string, reasons, passedPolicyIDs, failedPolicyIDs []string, requestID string, owner address, targetPath, actionType string, recipient address, amountUgnot int64, status string) string {
	return "{" +
		"\"requestId\":" + jsonString(requestID) + "," +
		"\"owner\":" + jsonString(owner.String()) + "," +
		"\"targetPath\":" + jsonString(targetPath) + "," +
		"\"actionType\":" + jsonString(actionType) + "," +
		"\"recipient\":" + jsonString(recipient.String()) + "," +
		"\"amountUgnot\":" + jsonInt(amountUgnot) + "," +
		"\"decision\":" + jsonString(decision) + "," +
		"\"status\":" + jsonString(status) + "," +
		"\"reason\":" + jsonString(reason) + "," +
		"\"reasons\":" + jsonStringArray(reasons) + "," +
		"\"passedPolicyIds\":" + jsonStringArray(passedPolicyIDs) + "," +
		"\"failedPolicyIds\":" + jsonStringArray(failedPolicyIDs) +
		"}"
}

func clampLimit(limit int64) int64 {
	if limit <= 0 {
		return 25
	}
	if limit > 100 {
		return 100
	}
	return limit
}

func jsonInt(value int64) string {
	return strconv.Itoa(int(value))
}

func jsonBool(value bool) string {
	return strconv.FormatBool(value)
}

func jsonStringArray(values []string) string {
	parts := make([]string, 0, len(values))
	for _, value := range values {
		parts = append(parts, jsonString(value))
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func jsonAddressArray(values []address) string {
	parts := make([]string, 0, len(values))
	for _, value := range values {
		parts = append(parts, jsonString(value.String()))
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func jsonString(value string) string {
	var b strings.Builder
	b.WriteString("\"")
	for i := 0; i < len(value); i++ {
		c := value[i]
		switch c {
		case '"':
			b.WriteString("\\\"")
		case '\\':
			b.WriteString("\\\\")
		case '\n':
			b.WriteString("\\n")
		case '\r':
			b.WriteString("\\r")
		case '\t':
			b.WriteString("\\t")
		default:
			if c < 0x20 {
				b.WriteString("\\u00")
				b.WriteString(hexDigit(c >> 4))
				b.WriteString(hexDigit(c & 0x0f))
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteString("\"")
	return b.String()
}

func hexDigit(value byte) string {
	if value < 10 {
		return string(rune('0' + value))
	}
	return string(rune('a' + value - 10))
}

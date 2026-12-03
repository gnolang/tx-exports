package bastion

import (
	"strconv"
	"strings"
	"time"
)

func jsonEscape(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	s = strings.ReplaceAll(s, "\"", "\\\"")
	s = strings.ReplaceAll(s, "\n", "\\n")
	s = strings.ReplaceAll(s, "\r", "\\r")
	s = strings.ReplaceAll(s, "\t", "\\t")
	return s
}

func q(s string) string {
	return "\"" + jsonEscape(s) + "\""
}

// GetStateJSON returns a complete deterministic JSON snapshot of the Bastion Hub
// state for Web Admin Consoles and developer CLI tools via `vm/qeval`.
func GetStateJSON() string {
	if guard == nil {
		return `{"bootstrapped":false}`
	}
	now := time.Now().Unix()
	gp := guard.GlobalPauseState()
	minDelay, grace, threshold := guard.TimelockConfig()

	var sb strings.Builder
	sb.WriteString("{")
	sb.WriteString(`"bootstrapped":true,`)
	sb.WriteString(`"name":` + q(guard.Name()) + `,`)
	sb.WriteString(`"now":` + strconv.FormatInt(now, 10) + `,`)

	// Global pause
	sb.WriteString(`"globalPause":{`)
	sb.WriteString(`"paused":` + strconv.FormatBool(gp.Paused) + `,`)
	sb.WriteString(`"reason":` + q(gp.Reason) + `,`)
	sb.WriteString(`"by":` + q(gp.By.String()) + `,`)
	sb.WriteString(`"pausedAt":` + strconv.FormatInt(gp.PausedAt, 10))
	sb.WriteString(`},`)

	// Paused scopes
	sb.WriteString(`"pausedScopes":[`)
	pScopes := guard.ListPausedScopes()
	for i, ps := range pScopes {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"scope":` + q(ps.Scope) + `,"reason":` + q(ps.Reason) + `,"by":` + q(ps.By.String()) + `,"pausedAt":` + strconv.FormatInt(ps.PausedAt, 10) + `}`)
	}
	sb.WriteString(`],`)

	// Timelock config
	sb.WriteString(`"timelock":{`)
	sb.WriteString(`"minDelaySec":` + strconv.FormatInt(minDelay, 10) + `,`)
	sb.WriteString(`"gracePeriodSec":` + strconv.FormatInt(grace, 10) + `,`)
	sb.WriteString(`"threshold":` + strconv.Itoa(threshold))
	sb.WriteString(`},`)

	// Roles
	sb.WriteString(`"roles":[`)
	roles := guard.ListRoles()
	for i, role := range roles {
		if i > 0 {
			sb.WriteString(",")
		}
		members := guard.ListRoleMembers(role)
		sb.WriteString(`{"name":` + q(role) + `,"adminRole":` + q(guard.GetRoleAdmin(role)) + `,"policy":` + q(guard.GetRolePolicy(role).String()) + `,"members":[`)
		for j, m := range members {
			if j > 0 {
				sb.WriteString(",")
			}
			sb.WriteString(`{"account":` + q(m.Account.String()) + `,"grantedBy":` + q(m.GrantedBy.String()) + `,"grantedAt":` + strconv.FormatInt(m.GrantedAt, 10) + `,"expiresAt":` + strconv.FormatInt(m.ExpiresAt, 10) + `}`)
		}
		sb.WriteString(`]}`)
	}
	sb.WriteString(`],`)

	// Rate limits
	sb.WriteString(`"rateLimits":[`)
	rls := guard.ListRateLimits()
	for i, rl := range rls {
		if i > 0 {
			sb.WriteString(",")
		}
		rem := rl.Remaining(now)
		sb.WriteString(`{"scope":` + q(rl.Scope) + `,"maxAmount":` + strconv.FormatInt(rl.MaxAmount, 10) + `,"remaining":` + strconv.FormatInt(rem, 10) + `,"windowSec":` + strconv.FormatInt(rl.WindowSec, 10) + `,"autoPause":` + strconv.FormatBool(rl.AutoPause) + `}`)
	}
	sb.WriteString(`],`)

	// Operations
	sb.WriteString(`"operations":[`)
	ops := guard.ListOperations(50)
	for i, op := range ops {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"id":` + strconv.FormatUint(op.ID, 10) + `,`)
		sb.WriteString(`"target":` + q(op.Target) + `,`)
		sb.WriteString(`"action":` + q(op.Action) + `,`)
		sb.WriteString(`"payload":` + q(op.Payload) + `,`)
		sb.WriteString(`"proposer":` + q(op.Proposer.String()) + `,`)
		sb.WriteString(`"createdAt":` + strconv.FormatInt(op.CreatedAt, 10) + `,`)
		sb.WriteString(`"readyAt":` + strconv.FormatInt(op.ReadyAt, 10) + `,`)
		sb.WriteString(`"expiresAt":` + strconv.FormatInt(op.ExpiresAt, 10) + `,`)
		sb.WriteString(`"approvals":` + strconv.Itoa(op.ApprovalCount()) + `,`)
		sb.WriteString(`"threshold":` + strconv.Itoa(op.Threshold) + `,`)
		sb.WriteString(`"status":` + q(op.Status.String()) + `,`)
		sb.WriteString(`"isReady":` + strconv.FormatBool(op.IsReady(now)) + `,`)
		sb.WriteString(`"cancelReason":` + q(op.CancelReason) + `}`)
	}
	sb.WriteString(`],`)

	// Registered realms
	sb.WriteString(`"registry":[`)
	idx := 0
	registry.Iterate("", "", func(_ string, v any) bool {
		if idx > 0 {
			sb.WriteString(",")
		}
		pr := v.(*ProtectedRealm)
		sb.WriteString(`{"pkgPath":` + q(pr.PkgPath) + `,"label":` + q(pr.Label) + `,"description":` + q(pr.Description) + `,"registeredBy":` + q(pr.RegisteredBy.String()) + `,"registeredAt":` + strconv.FormatInt(pr.RegisteredAt, 10) + `}`)
		idx++
		return false
	})
	sb.WriteString(`]`)

	sb.WriteString("}")
	return sb.String()
}

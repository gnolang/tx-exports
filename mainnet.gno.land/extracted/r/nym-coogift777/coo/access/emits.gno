package access

import "chain"

// Event types.
const (
	EventAdminProposed    = "AdminProposed"
	EventAdminTransferred = "AdminTransferred"
	EventRoleAdded        = "RoleAdded"
	EventRoleLabelSet     = "RoleLabelSet"
	EventRoleGranted      = "RoleGranted"
	EventRoleRevoked      = "RoleRevoked"
)

func emitAdminProposed(admin, candidate, caller address) {
	chain.Emit(EventAdminProposed, "admin", admin.String(), "candidate", candidate.String(), "by", caller.String())
}

func emitAdminTransferred(previous, admin address) {
	chain.Emit(EventAdminTransferred, "from", previous.String(), "to", admin.String())
}

func emitRoleLabeled(eventType string, roleID uint64, label string, caller address) {
	chain.Emit(eventType, "role", formatRoleID(roleID), "label", label, "by", caller.String())
}

func emitRoleChanged(eventType string, roleID uint64, account, caller address) {
	chain.Emit(eventType, "role", formatRoleID(roleID), "account", account.String(), "by", caller.String())
}

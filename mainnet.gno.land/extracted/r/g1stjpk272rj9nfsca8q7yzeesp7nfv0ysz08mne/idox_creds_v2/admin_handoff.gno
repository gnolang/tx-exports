package idox_creds_v2

import (
	"chain"

	"gno.land/p/nt/ufmt/v0"
)

var pendingAdmin address

func Admin() address {
	return adminAddr
}

func PendingAdmin() address {
	return pendingAdmin
}

// ProposeAdmin starts a 2-step root admin handoff (e.g. solo EOA -> dao_station or GovDAO).
func ProposeAdmin(cur realm, candidate address) {
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: admin only")
	}
	if !candidate.IsValid() {
		panic("invalid admin address")
	}
	pendingAdmin = candidate
	chain.Emit("admin_proposed", "candidate", candidate.String())
}

// CancelAdminTransfer aborts a pending admin handoff before acceptance.
func CancelAdminTransfer(cur realm) {
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: admin only")
	}
	pendingAdmin = ""
	chain.Emit("admin_transfer_cancelled", "admin", adminAddr.String())
}

// AcceptAdmin completes the 2-step handoff; must be called by the pending admin (or realm via cross).
func AcceptAdmin(cur realm) {
	caller := cur.Previous().Address()
	if pendingAdmin == "" || caller != pendingAdmin {
		panic("unauthorized: caller is not pending admin")
	}
	prev := adminAddr
	adminAddr = pendingAdmin
	pendingAdmin = ""
	chain.Emit(
		"admin_transferred",
		"previous_admin", prev.String(),
		"new_admin", adminAddr.String(),
	)
}

func RenderAdminJSON() string {
	return ufmt.Sprintf(
		`{"admin":%q,"pending_admin":%q,"governance_realm":%q,"require_gov_sign_off":%v}`,
		adminAddr.String(),
		pendingAdmin.String(),
		governanceRealm.String(),
		requireGovSignOff,
	)
}

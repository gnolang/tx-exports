package bastion

import (
	"strconv"
	"strings"
	"time"

	bastionpkg "gno.land/p/g16xt45hz2m7dwzx2w6dz90q7asn9c7lf00eq82l/bastion"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

var router *mux.Router

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("roles", renderRoles)
	router.HandleFunc("timelock", renderTimelock)
	router.HandleFunc("registry", renderRegistry)
}

func Render(path string) string {
	return router.Render(path)
}

func renderNav(active string) string {
	return ufmt.Sprintf(
		"**Bastion Security Hub** | [Overview](?) · [Roles & Policies](?roles) · [Timelock Queue](?timelock) · [Protected Realms](?registry)\n\n---\n\n",
	)
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	var sb strings.Builder
	sb.WriteString(renderNav("home"))

	if guard == nil {
		sb.WriteString("## Bastion Hub Not Bootstrapped\n\n")
		sb.WriteString(ufmt.Sprintf("[Bootstrap Hub](%s)\n", txlink.Call("Bootstrap", "name", "Bastion Security Hub")))
		res.Write(sb.String())
		return
	}

	sb.WriteString(guard.RenderSummary())

	// Quick Actions via gnoweb txlink
	sb.WriteString("### Quick Actions\n\n")
	if guard.IsPaused() {
		sb.WriteString(ufmt.Sprintf("- [Unpause Global Circuit Breaker](%s)\n", txlink.Call("Unpause")))
	} else {
		sb.WriteString(ufmt.Sprintf("- [Emergency Global Pause](%s)\n", txlink.Call("Pause", "reason", "emergency")))
	}
	sb.WriteString(ufmt.Sprintf("- [Propose Timelock Operation](%s)\n", txlink.Call("Propose", "target", "vault", "action", "update_cap", "payload", "2000000ugnot", "delaySec", "60")))
	sb.WriteString(ufmt.Sprintf("- [Register Protected Realm](%s)\n\n", txlink.Call("RegisterRealm", "pkgPath", "gno.land/r/g16xt45hz2m7dwzx2w6dz90q7asn9c7lf00eq82l/bastion_vault", "label", "Bastion Vault", "description", "Reference protected treasury vault")))

	// Compact Roles Overview
	sb.WriteString("### Active Roles & Caller Policies\n\n")
	sb.WriteString("| Role | Admin Role | Caller Policy | Active Members |\n")
	sb.WriteString("| :--- | :--- | :---: | :---: |\n")
	for _, r := range guard.ListRoles() {
		sb.WriteString(ufmt.Sprintf("| `%s` | `%s` | `%s` | %d |\n",
			r, guard.GetRoleAdmin(r), guard.GetRolePolicy(r).String(), len(guard.ListRoleMembers(r))))
	}
	sb.WriteString("\n")

	// Recent Timelock Operations
	ops := guard.ListOperations(5)
	if len(ops) > 0 {
		now := time.Now().Unix()
		sb.WriteString("### Recent Timelock Operations\n\n")
		sb.WriteString("| ID | Target / Action | Approvals | Status | Action |\n")
		sb.WriteString("| :---: | :--- | :---: | :---: | :--- |\n")
		for _, op := range ops {
			idStr := strconv.FormatUint(op.ID, 10)
			actionCell := "-"
			if op.Status == bastionpkg.OpPending {
				if op.IsReady(now) {
					actionCell = ufmt.Sprintf("[Execute](%s)", txlink.Call("Execute", "opID", idStr))
				} else {
					actionCell = ufmt.Sprintf("[Approve](%s) · [Cancel](%s)",
						txlink.Call("Approve", "opID", idStr),
						txlink.Call("Cancel", "opID", idStr, "reason", "guardian_cancel"))
				}
			}
			sb.WriteString(ufmt.Sprintf("| #%d | `%s.%s` | %d / %d | `%s` | %s |\n",
				op.ID, op.Target, op.Action, op.ApprovalCount(), op.Threshold, op.Status.String(), actionCell))
		}
		sb.WriteString("\n")
	}

	res.Write(sb.String())
}

func renderRoles(res *mux.ResponseWriter, _ *mux.Request) {
	var sb strings.Builder
	sb.WriteString(renderNav("roles"))
	if guard == nil {
		res.Write(sb.String() + "_Not bootstrapped._")
		return
	}
	sb.WriteString("## Roles, Hierarchy & Crossing Policies\n\n")
	for _, r := range guard.ListRoles() {
		sb.WriteString(ufmt.Sprintf("### `%s` (Admin: `%s` | Policy: `%s`)\n\n",
			r, guard.GetRoleAdmin(r), guard.GetRolePolicy(r).String()))
		members := guard.ListRoleMembers(r)
		if len(members) == 0 {
			sb.WriteString("_No active members._\n\n")
			continue
		}
		sb.WriteString("| Account | Granted By | Expires At |\n")
		sb.WriteString("| :--- | :--- | :---: |\n")
		for _, m := range members {
			exp := "Never"
			if m.ExpiresAt > 0 {
				exp = strconv.FormatInt(m.ExpiresAt, 10)
			}
			sb.WriteString(ufmt.Sprintf("| `%s` | `%s` | %s |\n", m.Account.String(), m.GrantedBy.String(), exp))
		}
		sb.WriteString("\n")
	}
	res.Write(sb.String())
}

func renderTimelock(res *mux.ResponseWriter, _ *mux.Request) {
	var sb strings.Builder
	sb.WriteString(renderNav("timelock"))
	if guard == nil {
		res.Write(sb.String() + "_Not bootstrapped._")
		return
	}
	minDelay, grace, threshold := guard.TimelockConfig()
	sb.WriteString("## Timelock & M-of-N Multisig Queue\n\n")
	sb.WriteString(ufmt.Sprintf("- **Min Delay:** `%ds` | **Grace Period:** `%ds` | **Threshold:** `%d`\n\n", minDelay, grace, threshold))

	ops := guard.ListOperations(50)
	if len(ops) == 0 {
		sb.WriteString("_No operations queued yet._\n")
		res.Write(sb.String())
		return
	}
	now := time.Now().Unix()
	sb.WriteString("| ID | Target | Action | Payload | Approvals | Ready In | Status |\n")
	sb.WriteString("| :---: | :--- | :--- | :--- | :---: | :---: | :---: |\n")
	for _, op := range ops {
		rem := op.ReadyAt - now
		readyStr := "READY"
		if rem > 0 {
			readyStr = strconv.FormatInt(rem, 10) + "s"
		}
		sb.WriteString(ufmt.Sprintf("| #%d | `%s` | `%s` | `%s` | %d/%d | %s | `%s` |\n",
			op.ID, op.Target, op.Action, op.Payload, op.ApprovalCount(), op.Threshold, readyStr, op.Status.String()))
	}
	res.Write(sb.String())
}

func renderRegistry(res *mux.ResponseWriter, _ *mux.Request) {
	var sb strings.Builder
	sb.WriteString(renderNav("registry"))
	sb.WriteString("## Protected Realms Registry\n\n")
	if registry.Size() == 0 {
		sb.WriteString("_No realms registered yet._\n")
		res.Write(sb.String())
		return
	}
	sb.WriteString("| Label | Package Path | Description | Registered By |\n")
	sb.WriteString("| :--- | :--- | :--- | :--- |\n")
	registry.Iterate("", "", func(_ string, v any) bool {
		pr := v.(*ProtectedRealm)
		sb.WriteString(ufmt.Sprintf("| **%s** | `%s` | %s | `%s` |\n",
			pr.Label, pr.PkgPath, pr.Description, pr.RegisteredBy.String()))
		return false
	})
	res.Write(sb.String())
}

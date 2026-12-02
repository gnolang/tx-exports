// Package custom_policy shows a lane where one approver can award a micro-grant.
package custom_policy

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1aj9pzthj36aav0kff2zcmx9llapa7ng7xzcfct/shared_budget/budget/v3"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1aj9pzthj36aav0kff2zcmx9llapa7ng7xzcfct/shared_budget/treasury/v4"
)

var (
	realmPath = unsafe.CurrentRealm().PkgPath()
	approvers = avl.NewTree()
)

func Configure(cur realm, programID int64, lane string, approver address) {
	caller := callerAddress(cur)
	if caller != treasury.GetProgram(programID).Sponsor {
		panic("only the sponsor can configure micro-grants")
	}
	budget.RequireAddress(approver)
	// Registration checks the draft, lane, and pinned realm identity.
	treasury.RegisterPolicy(cross(cur), programID, lane)
	approvers.Set(budget.PolicyLaneKey(programID, lane), approver)
}

func ApproveGrant(cur realm, programID int64, lane string, recipient address, amount int64, memo string) int64 {
	caller := callerAddress(cur)
	if caller != GetApprover(programID, lane) {
		panic("only the configured micro-grant approver can award grants")
	}
	if caller == recipient {
		panic("approver cannot award their own grant")
	}
	deadline := budget.Add(runtime.ChainHeight(), 1)
	itemID, _ := treasury.Reserve(cross(cur), programID, lane, recipient, amount, deadline, memo)
	treasury.Approve(cross(cur), programID, lane, itemID)
	return itemID
}

func GetApprover(programID int64, lane string) address {
	approver, _ := approvers.Get(budget.PolicyLaneKey(programID, lane)).(address)
	return approver
}

func Render(path string) string {
	const header = "# Micro-grants\n\n"
	program, names, _ := treasury.PolicyRenderRoute(path, realmPath)
	switch len(names) {
	case 0:
		return header + "Open a configured lane with `:programID/lane`."
	case 1:
		lane := names[0]
		page := header + "**Lane** " + budget.MarkdownText(lane) +
			" · **Approver** " + string(GetApprover(program.ID, lane)) + "\n"
		if program.Status == treasury.Active {
			tx := txlink.Realm(realmPath)
			page += "\n[Award a grant](" + tx.Call("ApproveGrant", "programID", strconv.FormatInt(program.ID, 10), "lane", lane) + ")\n"
		}
		return page
	default:
		return header + budget.PolicyLaneLinks(realmPath, program.ID, names)
	}
}

func callerAddress(cur realm) address {
	if !cur.IsCurrent() || cur.PkgPath() != realmPath {
		panic("invalid micro-grant policy context")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("unexpected attached coins")
	}
	return cur.Previous().Address()
}

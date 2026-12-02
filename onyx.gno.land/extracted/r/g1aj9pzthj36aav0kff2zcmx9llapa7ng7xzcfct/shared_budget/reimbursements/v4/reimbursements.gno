// Package reimbursements separates expense submissions from finance decisions.
package reimbursements

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1aj9pzthj36aav0kff2zcmx9llapa7ng7xzcfct/shared_budget/budget/v3"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1aj9pzthj36aav0kff2zcmx9llapa7ng7xzcfct/shared_budget/treasury/v4"
)

type Roles struct {
	Lane           string
	Clerk          address
	FinanceOfficer address
}

type expense struct {
	digest   string
	decision string
}

type laneConfig struct {
	roles    Roles
	expenses *avl.Tree
}

type ExpenseView struct {
	Pruned      bool
	Evidence    string
	Decision    string
	Reservation treasury.ReservationView
}

var (
	realmPath = unsafe.CurrentRealm().PkgPath()
	lanes     = avl.NewTree()
)

func Configure(cur realm, programID int64, lane string, clerk, financeOfficer address) {
	caller := callerAddress(cur)
	config := treasury.GetProgram(programID)
	if config.Sponsor != caller {
		panic("only the program sponsor can configure reimbursements")
	}
	requireRoles(clerk, financeOfficer)
	treasury.RegisterPolicy(cross(cur), programID, lane)
	lanes.Set(budget.PolicyLaneKey(programID, lane), &laneConfig{
		roles:    Roles{Lane: lane, Clerk: clerk, FinanceOfficer: financeOfficer},
		expenses: avl.NewTree(),
	})
	chain.Emit("ReimbursementsConfigured", "program", number(programID), "lane", lane,
		"clerk", string(clerk), "finance", string(financeOfficer))
}

func SubmitExpense(cur realm, programID int64, lane string, recipient address, amount, holdBlocks int64, proofDigest, memo string) (int64, int64) {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	if caller != p.roles.Clerk {
		panic("only the expense clerk can submit")
	}
	if recipient == p.roles.FinanceOfficer {
		panic("finance officer cannot be the recipient")
	}
	budget.RequireDigest(proofDigest)
	budget.RequirePositive(holdBlocks)
	deadline := budget.Add(runtime.ChainHeight(), holdBlocks)
	itemID, available := treasury.Reserve(cross(cur), programID, lane, recipient, amount, deadline, memo)
	evidence := budget.EvidenceCommitment(programID, lane, itemID, proofDigest)
	p.expenses.Set(number(itemID), &expense{digest: evidence})
	chain.Emit("ExpenseSubmitted", "program", number(programID), "lane", lane, "item", number(itemID),
		"actor", string(caller), "evidence", evidence)
	return itemID, available
}

func Decide(cur realm, programID int64, lane string, itemID int64, evidence string, approve bool) string {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	if caller != p.roles.FinanceOfficer {
		panic("only the finance officer can decide")
	}
	item := p.mustExpense(itemID)
	if item.digest != evidence {
		panic("expense evidence does not match")
	}
	if item.decision != "" {
		panic("expense already decided")
	}
	if caller == treasury.GetReservation(programID, p.roles.Lane, itemID).Recipient {
		panic("finance officer cannot be the recipient")
	}
	if approve {
		treasury.Approve(cross(cur), programID, lane, itemID)
		item.decision = treasury.Approved
	} else {
		treasury.Reject(cross(cur), programID, lane, itemID)
		item.decision = treasury.Rejected
	}
	chain.Emit("ExpenseDecided", "program", number(programID), "lane", p.roles.Lane, "item", number(itemID),
		"officer", string(caller), "decision", item.decision, "evidence", evidence)
	return item.decision
}

func CancelExpense(cur realm, programID int64, lane string, itemID int64) {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	if caller != p.roles.Clerk {
		panic("only the expense clerk can cancel")
	}
	if p.mustExpense(itemID).decision != "" {
		panic("expense already decided")
	}
	treasury.Cancel(cross(cur), programID, lane, itemID)
}

func RotateRoles(cur realm, programID int64, lane string, clerk, financeOfficer address) {
	caller := callerAddress(cur)
	if treasury.GetProgram(programID).Sponsor != caller {
		panic("only the program sponsor can rotate reimbursement roles")
	}
	requireRoles(clerk, financeOfficer)
	p := mustLane(programID, lane)
	p.roles.Clerk, p.roles.FinanceOfficer = clerk, financeOfficer
	chain.Emit("RolesRotated", "program", number(programID), "lane", p.roles.Lane,
		"clerk", string(clerk), "finance", string(financeOfficer))
}

func GetRoles(programID int64, lane string) Roles {
	return mustLane(programID, lane).roles
}

func PruneClosed(cur realm, programID int64, lane string) int64 {
	caller := callerAddress(cur)
	program := treasury.GetProgram(programID)
	if caller != program.Sponsor {
		panic("only the program sponsor can prune reimbursements")
	}
	p := mustLane(programID, lane)
	if program.Status != treasury.Closed || program.Balance.Claimable != 0 ||
		program.ActiveReservations != 0 || p.expenses == nil {
		panic("pruning requires an unpruned closed lane with no unpaid claims or pending reservations")
	}
	count := int64(p.expenses.Size())
	p.expenses = nil
	chain.Emit("ReimbursementsPruned", "program", number(programID), "lane", lane, "items", number(count))
	return count
}

func GetExpense(programID int64, lane string, itemID int64) ExpenseView {
	p := mustLane(programID, lane)
	if p.expenses == nil || treasury.GetProgram(programID).Pruned {
		return ExpenseView{Pruned: true}
	}
	item := p.mustExpense(itemID)
	return ExpenseView{Evidence: item.digest, Decision: item.decision,
		Reservation: treasury.GetReservation(programID, lane, itemID)}
}

func Render(path string) string {
	program, names, itemID := treasury.PolicyRenderRoute(path, realmPath)
	if len(names) == 0 {
		return "# Reimbursements\n\nOpen a configured lane with `:programID/lane` or a expense with `:programID/lane/itemID`."
	}
	if len(names) > 1 {
		return "# Reimbursements lanes\n\n" + budget.PolicyLaneLinks(realmPath, program.ID, names)
	}
	id, lane := program.ID, names[0]
	p := mustLane(id, lane)
	tx := txlink.Realm(realmPath)
	args := []string{"programID", number(id), "lane", lane}
	if itemID == 0 {
		page := "# Reimbursements · Program " + number(id) + "\n\n**Lane** " + budget.MarkdownText(p.roles.Lane) +
			"\n\n| Role | Address |\n| --- | --- |\n| Expense clerk | " + string(p.roles.Clerk) +
			" |\n| Finance officer | " + string(p.roles.FinanceOfficer) + " |\n\n" +
			"[Rotate roles](" + tx.Call("RotateRoles", args...) + ")"
		if program.Status == treasury.Active {
			page += " · [Submit an expense](" + tx.Call("SubmitExpense", args...) + ")"
		}
		if program.Status == treasury.Closed && program.Balance.Claimable == 0 && p.expenses != nil {
			page += " · [Prune expenses](" + tx.Call("PruneClosed", args...) + ")"
		}
		return page + "\n"
	}
	if program.Pruned || p.expenses == nil {
		return "# Reimbursements\n\nExpense records were pruned."
	}
	if p.expense(itemID) == nil {
		return "# Reimbursements\n\nExpense not found."
	}
	expense := GetExpense(id, lane, itemID)
	reservation := expense.Reservation
	page := "# Expense " + number(itemID) + "\n\n**Status** " + reservation.Status +
		" · **Amount** " + budget.MarkdownText(program.FormatAmount(reservation.Amount)) +
		"\n\n**Memo** " + budget.MarkdownText(reservation.Memo) + "\n\n**Evidence** `" + expense.Evidence + "`\n"
	if reservation.Status != treasury.Reserved || reservation.ExpiredAtHeight {
		return page
	}
	args = append(args, "itemID", number(itemID))
	page += "\n[Cancel expense](" + tx.Call("CancelExpense", args...) + ")\n"
	if reservation.Recipient == p.roles.FinanceOfficer {
		return page + "\nThe current finance officer is the recipient and cannot decide this expense.\n"
	}
	args = append(args, "evidence", expense.Evidence)
	return page + "\n[Approve expense](" + tx.Call("Decide", append(args, "approve", "true")...) +
		") · [Reject expense](" + tx.Call("Decide", append(args, "approve", "false")...) + ")\n"
}

func requireRoles(clerk, financeOfficer address) {
	budget.RequireAddress(clerk)
	budget.RequireAddress(financeOfficer)
	if clerk == financeOfficer {
		panic("expense clerk and finance officer must be distinct")
	}
}

func mustLane(programID int64, lane string) *laneConfig {
	p, _ := lanes.Get(budget.PolicyLaneKey(programID, lane)).(*laneConfig)
	if p == nil {
		panic("reimbursements lane is not configured")
	}
	return p
}

func (p *laneConfig) expense(itemID int64) *expense {
	if p.expenses == nil {
		return nil
	}
	item, _ := p.expenses.Get(number(itemID)).(*expense)
	return item
}

func (p *laneConfig) mustExpense(itemID int64) *expense {
	item := p.expense(itemID)
	if item == nil {
		panic("expense not found")
	}
	return item
}

func callerAddress(cur realm) address {
	if !cur.IsCurrent() || cur.PkgPath() != realmPath {
		panic("invalid reimbursements context")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("unexpected attached coins")
	}
	return cur.Previous().Address()
}

func number(n int64) string {
	return strconv.FormatInt(n, 10)
}

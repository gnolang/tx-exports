// Package reimbursements separates expense submissions from finance decisions.
package reimbursements

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1aj9pzthj36aav0kff2zcmx9llapa7ng7xzcfct/shared_budget/budget/v2"
	"gno.land/p/moul/txlink/v0"
	"gno.land/r/g1aj9pzthj36aav0kff2zcmx9llapa7ng7xzcfct/shared_budget/treasury/v3"
)

const packagePath = "gno.land/r/g1aj9pzthj36aav0kff2zcmx9llapa7ng7xzcfct/shared_budget/reimbursements/v3"

type Roles struct {
	Lane           string
	Clerk          address
	FinanceOfficer address
}

type expense struct {
	digest   string
	decision string
}

type program struct {
	roles    Roles
	expenses map[int64]*expense
}

type ExpenseView struct {
	Evidence    string
	Decision    string
	Reservation treasury.ReservationView
}

var programs = make(map[int64]*program)

func Configure(cur realm, programID int64, lane string, clerk, financeOfficer address) {
	caller := userCaller(cur)
	config := treasury.GetProgram(programID)
	if config.Sponsor != caller {
		panic("only the program sponsor can configure reimbursements")
	}
	if config.Status != treasury.Draft || programs[programID] != nil {
		panic("reimbursements configuration requires an unconfigured draft")
	}
	requireRoles(clerk, financeOfficer)
	runtime.AssertOriginCall()
	treasury.RegisterPolicy(cross(cur), programID, lane)
	programs[programID] = &program{
		roles:    Roles{Lane: lane, Clerk: clerk, FinanceOfficer: financeOfficer},
		expenses: make(map[int64]*expense),
	}
	chain.Emit("ReimbursementsConfigured", "program", number(programID), "lane", lane,
		"clerk", string(clerk), "finance", string(financeOfficer))
}

func SubmitExpense(cur realm, programID int64, recipient address, amount, holdBlocks int64, proofDigest, memo string) (int64, int64) {
	caller := userCaller(cur)
	p := mustProgram(programID)
	if caller != p.roles.Clerk {
		panic("only the expense clerk can submit")
	}
	if recipient == p.roles.FinanceOfficer {
		panic("finance officer cannot be the recipient")
	}
	budget.RequireDigest(proofDigest)
	budget.RequirePositive(holdBlocks)
	deadline := budget.Add(runtime.ChainHeight(), holdBlocks)
	runtime.AssertOriginCall()
	itemID, available := treasury.Reserve(cross(cur), programID, recipient, amount, deadline, memo)
	lane := p.roles.Lane
	evidence := budget.EvidenceCommitment(programID, lane, itemID, proofDigest)
	p.expenses[itemID] = &expense{digest: evidence}
	chain.Emit("ExpenseSubmitted", "program", number(programID), "lane", lane, "item", number(itemID),
		"actor", string(caller), "evidence", evidence)
	return itemID, available
}

func Decide(cur realm, programID, itemID int64, evidence string, approve bool) string {
	caller := userCaller(cur)
	p := mustProgram(programID)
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
	runtime.AssertOriginCall()
	if approve {
		treasury.Approve(cross(cur), programID, itemID)
		item.decision = treasury.Approved
	} else {
		treasury.Reject(cross(cur), programID, itemID)
		item.decision = treasury.Rejected
	}
	chain.Emit("ExpenseDecided", "program", number(programID), "lane", p.roles.Lane, "item", number(itemID),
		"officer", string(caller), "decision", item.decision, "evidence", evidence)
	return item.decision
}

func CancelExpense(cur realm, programID, itemID int64) {
	caller := userCaller(cur)
	p := mustProgram(programID)
	if caller != p.roles.Clerk {
		panic("only the expense clerk can cancel")
	}
	if p.mustExpense(itemID).decision != "" {
		panic("expense already decided")
	}
	runtime.AssertOriginCall()
	treasury.Cancel(cross(cur), programID, itemID)
}

func RotateRoles(cur realm, programID int64, clerk, financeOfficer address) {
	caller := userCaller(cur)
	if treasury.GetProgram(programID).Sponsor != caller {
		panic("only the program sponsor can rotate reimbursement roles")
	}
	requireRoles(clerk, financeOfficer)
	p := mustProgram(programID)
	runtime.AssertOriginCall()
	p.roles.Clerk, p.roles.FinanceOfficer = clerk, financeOfficer
	chain.Emit("RolesRotated", "program", number(programID), "lane", p.roles.Lane,
		"clerk", string(clerk), "finance", string(financeOfficer))
}

func GetRoles(programID int64) Roles {
	return mustProgram(programID).roles
}

func GetExpense(programID, itemID int64) ExpenseView {
	p := mustProgram(programID)
	item := p.mustExpense(itemID)
	return ExpenseView{Evidence: item.digest, Decision: item.decision,
		Reservation: treasury.GetReservation(programID, p.roles.Lane, itemID)}
}

func Render(path string) string {
	id, itemID := budget.ParsePolicyViewPath(path)
	p := programs[id]
	if p == nil {
		return "# Reimbursements\n\nOpen a configured program with `:programID` or an expense with `:programID/itemID`."
	}
	program := treasury.GetProgram(id)
	tx := txlink.Realm(packagePath)
	args := []string{"programID", number(id)}
	if itemID == 0 {
		page := "# Reimbursements · Program " + number(id) + "\n\n**Lane** " + budget.MarkdownText(p.roles.Lane) +
			"\n\n| Role | Address |\n| --- | --- |\n| Expense clerk | " + string(p.roles.Clerk) +
			" |\n| Finance officer | " + string(p.roles.FinanceOfficer) + " |\n\n" +
			"[Rotate roles](" + tx.Call("RotateRoles", args...) + ")"
		if program.Status == treasury.Active {
			page += " · [Submit an expense](" + tx.Call("SubmitExpense", args...) + ")"
		}
		return page + "\n"
	}
	if program.Pruned {
		return "# Reimbursements\n\nThe treasury pruned this program's reservation records."
	}
	if p.expenses[itemID] == nil {
		return "# Reimbursements\n\nExpense not found."
	}
	expense := GetExpense(id, itemID)
	reservation := expense.Reservation
	page := "# Expense " + number(itemID) + "\n\n**Status** " + reservation.Status +
		" · **Amount** " + budget.FormatUGNOT(reservation.Amount) +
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

func mustProgram(id int64) *program {
	p := programs[id]
	if p == nil {
		panic("reimbursements is not configured for this program")
	}
	return p
}

func (p *program) mustExpense(itemID int64) *expense {
	item := p.expenses[itemID]
	if item == nil {
		panic("expense not found")
	}
	return item
}

func userCaller(cur realm) address {
	if !cur.IsCurrent() || cur.PkgPath() != packagePath || !cur.Previous().IsUserCall() {
		panic("direct reimbursements call required")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("unexpected attached coins")
	}
	return cur.Previous().Address()
}

func number(n int64) string {
	return strconv.FormatInt(n, 10)
}

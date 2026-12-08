// Package stipends is a policy realm for recurring payments such as contributor
// stipends and monthly infrastructure bills. Configured approvers propose and
// approve schedules by M-of-N quorum (nobody votes on a schedule paying
// themselves). Once approved, anyone may call PayDue whenever the next due
// block has arrived; each call reserves and approves at most one installment
// through treasury/v6, so the treasury's item cap, period cap, earmark order,
// reserve floor, freeze, and retirement rules all apply as usual.
//
// Missed periods catch up one-by-one: each PayDue advances NextDueHeight by
// EveryBlocks (never paying a burst in a single call).
package stipends

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v6"
)

const (
	treasuryPath = "gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v6"
	maxApprovers = 7
	recentLimit  = 20

	StatusPending   = "pending"
	StatusActive    = "active"
	StatusCompleted = "completed"
	StatusStopped   = "stopped"
	StatusRejected  = "rejected"
)

// Config holds a stipends team's approvers and quorum.
type Config struct {
	Lane      string
	Approvers []address
	Quorum    int
}

type schedule struct {
	id             int64
	proposer       address
	recipient      address
	amount         int64
	everyBlocks    int64
	totalPayments  int64
	paidCount      int64
	approvedHeight int64
	nextDueHeight  int64
	status         string
	memo           string
	votes          []string // per approver seat: "", "approved", or "rejected"
	voters         []address
	stoppedBy      address
	stopReason     string
	lastItemID     int64
	paidItems      []int64
}

type laneConfig struct {
	config         Config
	lastScheduleID int64
	schedules      *avl.Tree // zero-padded schedule ID -> *schedule
}

// ScheduleView is a read-only snapshot of a recurring payment schedule.
type ScheduleView struct {
	Pruned         bool
	ID             int64
	Proposer       address
	Recipient      address
	Amount         int64
	EveryBlocks    int64
	TotalPayments  int64
	PaidCount      int64
	ApprovedHeight int64
	NextDueHeight  int64
	DueNow         bool
	Status         string
	Memo           string
	Votes          []string
	Voters         []address
	StoppedBy      address
	StopReason     string
	LastItemID     int64
	PaidItems      []int64
}

var (
	realmPath = unsafe.CurrentRealm().PkgPath()
	lanes     = avl.NewTree()
)

func PolicyPath() string {
	return realmPath
}

// Configure binds a draft or active fund's stipends lane to this realm.
// approversCSV lists 1 to 7 distinct approvers and quorum is 1 to len(approvers).
func Configure(cur realm, programID int64, lane string, approversCSV string, quorum int) {
	caller := callerAddress(cur)
	if caller != treasury.GetProgram(programID).Sponsor {
		panic("only the program sponsor can configure stipends")
	}
	parts := strings.SplitN(approversCSV, ",", maxApprovers+1)
	if strings.TrimSpace(approversCSV) == "" || len(parts) > maxApprovers || quorum < 1 || quorum > len(parts) {
		panic("stipends requires 1 to 7 approvers and a quorum of 1 to the approver count")
	}
	approvers := make([]address, len(parts))
	for i, part := range parts {
		approvers[i] = address(strings.TrimSpace(part))
	}
	requireApprovers(approvers)
	treasury.RegisterPolicy(cross(cur), programID, lane)
	lanes.Set(budget.PolicyLaneKey(programID, lane), &laneConfig{
		config:    Config{Lane: lane, Approvers: approvers, Quorum: quorum},
		schedules: avl.NewTree(),
	})
	chain.Emit("StipendsConfigured", "program", number(programID), "lane", lane,
		"approvers", strconv.Itoa(len(approvers)), "quorum", strconv.Itoa(quorum))
}

// ProposeSchedule creates a pending recurring payment schedule. Any configured
// approver may propose, and approvers then decide by M-of-N quorum.
func ProposeSchedule(cur realm, programID int64, lane string, recipient address, amountPerPayment, everyBlocks, payments int64, memo string) int64 {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	p.approverIndex(caller)
	if p.schedules == nil {
		panic("schedule records were pruned")
	}
	if treasury.GetProgram(programID).Status != treasury.Active {
		panic("program is not active")
	}
	budget.RequireAddress(recipient)
	if recipient == chain.PackageAddress(treasuryPath) {
		panic("the treasury cannot be a schedule recipient")
	}
	budget.RequirePositive(amountPerPayment)
	if everyBlocks <= 0 {
		panic("interval blocks must be positive")
	}
	if payments <= 0 {
		panic("payment count must be positive")
	}
	budget.RequireMemo(memo)

	seats := len(p.config.Approvers)
	s := &schedule{
		proposer:      caller,
		recipient:     recipient,
		amount:        amountPerPayment,
		everyBlocks:   everyBlocks,
		totalPayments: payments,
		status:        StatusPending,
		memo:          memo,
		votes:         make([]string, seats),
		voters:        make([]address, seats),
	}
	if s.deadlocked(p.config) {
		panic("recipient leaves too few eligible approvers for quorum")
	}

	id := budget.Add(p.lastScheduleID, 1)
	s.id = id
	p.lastScheduleID = id
	p.schedules.Set(itemKey(id), s)
	chain.Emit("ScheduleProposed", "program", number(programID), "lane", lane, "schedule", number(id),
		"proposer", string(caller), "recipient", string(recipient), "amount", number(amountPerPayment),
		"every_blocks", number(everyBlocks), "payments", number(payments), "memo", memo)
	return id
}

// ApproveSchedule records an approver's vote to activate a pending schedule.
func ApproveSchedule(cur realm, programID int64, lane string, scheduleID int64) string {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	return p.vote(caller, programID, lane, scheduleID, true)
}

// RejectSchedule records an approver's vote to reject a pending schedule.
func RejectSchedule(cur realm, programID int64, lane string, scheduleID int64) string {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	return p.vote(caller, programID, lane, scheduleID, false)
}

func (p *laneConfig) vote(caller address, programID int64, lane string, scheduleID int64, approve bool) string {
	index := p.approverIndex(caller)
	s := p.mustSchedule(scheduleID)
	if s.status != StatusPending {
		panic("schedule is not pending")
	}
	if caller == s.recipient {
		panic("recipient cannot vote on their own schedule")
	}
	if s.voted(caller) {
		panic("approver already voted")
	}
	if s.votes[index] != "" {
		panic("approver seat already voted on this schedule")
	}
	decision := treasury.Rejected
	if approve {
		decision = treasury.Approved
	}
	s.votes[index], s.voters[index] = decision, caller
	chain.Emit("ScheduleVote", "program", number(programID), "lane", lane, "schedule", number(scheduleID),
		"approver", string(caller), "decision", decision)

	approvals, rejections, remaining := s.tally(p.config.Approvers)
	switch {
	case approvals >= p.config.Quorum:
		height := runtime.ChainHeight()
		s.status = StatusActive
		s.approvedHeight = height
		s.nextDueHeight = budget.Add(height, s.everyBlocks)
		chain.Emit("ScheduleApproved", "program", number(programID), "lane", lane, "schedule", number(scheduleID),
			"recipient", string(s.recipient), "amount", number(s.amount), "every_blocks", number(s.everyBlocks),
			"payments", number(s.totalPayments), "next_due_height", number(s.nextDueHeight), "actor", string(caller))
		return StatusActive
	case rejections >= p.config.Quorum:
		s.status = StatusRejected
		chain.Emit("ScheduleRejected", "program", number(programID), "lane", lane, "schedule", number(scheduleID),
			"reason", "quorum", "actor", string(caller))
		return StatusRejected
	case approvals+remaining < p.config.Quorum && rejections+remaining < p.config.Quorum:
		s.status = StatusRejected
		chain.Emit("ScheduleRejected", "program", number(programID), "lane", lane, "schedule", number(scheduleID),
			"reason", "deadlock", "actor", string(caller))
		return StatusRejected
	}
	return StatusPending
}

// PayDue is permissionless: once NextDueHeight has been reached on an active
// schedule, anyone may trigger at most one installment. It reserves and approves
// the installment in treasury/v6 so the recipient can call treasury.Withdraw.
// Missed intervals catch up one-by-one (NextDueHeight += EveryBlocks).
func PayDue(cur realm, programID int64, lane string, scheduleID int64) int64 {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	s := p.mustSchedule(scheduleID)
	switch s.status {
	case StatusActive:
	case StatusPending:
		panic("schedule is not approved yet")
	case StatusCompleted:
		panic("schedule has no remaining payments")
	case StatusStopped:
		panic("schedule was stopped")
	case StatusRejected:
		panic("schedule was rejected")
	default:
		panic("schedule is not active")
	}
	if s.paidCount >= s.totalPayments {
		panic("schedule has no remaining payments")
	}
	height := runtime.ChainHeight()
	if height < s.nextDueHeight {
		panic("payment is not due yet")
	}

	deadline := budget.Add(height, 1)
	itemID, _ := treasury.Reserve(cross(cur), programID, lane, s.recipient, s.amount, deadline, s.memo)
	treasury.Approve(cross(cur), programID, lane, itemID)

	s.paidCount = budget.Add(s.paidCount, 1)
	s.lastItemID = itemID
	s.paidItems = append(s.paidItems, itemID)
	if s.paidCount >= s.totalPayments {
		s.status = StatusCompleted
		s.nextDueHeight = 0
	} else {
		s.nextDueHeight = budget.Add(s.nextDueHeight, s.everyBlocks)
	}
	chain.Emit("SchedulePaid", "program", number(programID), "lane", lane, "schedule", number(scheduleID),
		"item", number(itemID), "payment", number(s.paidCount), "total_payments", number(s.totalPayments),
		"recipient", string(s.recipient), "amount", number(s.amount),
		"next_due_height", number(s.nextDueHeight), "actor", string(caller))
	return itemID
}

// StopSchedule halts a pending or active schedule so no further payments run.
// Any configured approver or the program sponsor may call it.
func StopSchedule(cur realm, programID int64, lane string, scheduleID int64, reason string) {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	isSponsor := caller == treasury.GetProgram(programID).Sponsor
	if !isSponsor && !p.isApprover(caller) {
		panic("only a configured approver or the program sponsor can stop a schedule")
	}
	s := p.mustSchedule(scheduleID)
	if s.status != StatusPending && s.status != StatusActive {
		panic("schedule is already closed")
	}
	budget.RequireMemo(reason)
	s.status = StatusStopped
	s.stoppedBy = caller
	s.stopReason = reason
	s.nextDueHeight = 0
	chain.Emit("ScheduleStopped", "program", number(programID), "lane", lane, "schedule", number(scheduleID),
		"actor", string(caller), "reason", reason)
}

// PruneClosed deletes a closed lane's schedule records to reclaim storage.
func PruneClosed(cur realm, programID int64, lane string) int64 {
	caller := callerAddress(cur)
	program := treasury.GetProgram(programID)
	if caller != program.Sponsor {
		panic("only the program sponsor can prune stipends")
	}
	p := mustLane(programID, lane)
	if program.Status != treasury.Closed || program.UnpaidClaims != 0 ||
		program.ActiveReservations != 0 || p.schedules == nil {
		panic("pruning requires an unpruned closed lane with no unpaid claims or pending reservations")
	}
	count := int64(p.schedules.Size())
	p.schedules = nil
	chain.Emit("StipendsPruned", "program", number(programID), "lane", lane, "schedules", number(count))
	return count
}

func GetConfig(programID int64, lane string) Config {
	p := mustLane(programID, lane)
	cfg := p.config
	cfg.Approvers = append([]address(nil), cfg.Approvers...)
	return cfg
}

func GetSchedule(programID int64, lane string, scheduleID int64) ScheduleView {
	p := mustLane(programID, lane)
	if p.schedules == nil || treasury.GetProgram(programID).Pruned {
		return ScheduleView{Pruned: true}
	}
	s := p.mustSchedule(scheduleID)
	return s.view(runtime.ChainHeight())
}

// DueSchedules lists active schedule IDs in the lane whose next payment is due now.
func DueSchedules(programID int64, lane string) []int64 {
	p := mustLane(programID, lane)
	if p.schedules == nil || treasury.GetProgram(programID).Pruned {
		return nil
	}
	height := runtime.ChainHeight()
	var due []int64
	p.schedules.Iterate("", "", func(_ string, value any) bool {
		s := value.(*schedule)
		if s.isDue(height) {
			due = append(due, s.id)
		}
		return false
	})
	return due
}

func Render(path string) string {
	program, names, scheduleID := treasury.PolicyRenderRoute(path, realmPath)
	if len(names) == 0 {
		return renderHome()
	}
	if len(names) > 1 {
		return "# Stipends · Fund " + number(program.ID) + "\n\n" + budget.PolicyLaneLinks(realmPath, program.ID, names)
	}
	p := mustLane(program.ID, names[0])
	if scheduleID == 0 {
		return p.renderLane(program)
	}
	return p.renderSchedule(program, scheduleID)
}

func renderHome() string {
	var page strings.Builder
	page.WriteString("# Stipends\n\nRecurring payment schedules for contributor stipends and regular bills. " +
		"Approvers propose and approve schedules by quorum (nobody votes on their own stipend). " +
		"Once approved, anyone may call `PayDue` whenever an installment comes due; missed periods catch up one payment per call. " +
		"The treasury still enforces caps, earmarks, the reserve floor, and freezes.\n\n")
	if lanes.Size() == 0 {
		page.WriteString("No fund has a stipends team yet.\n")
		return page.String()
	}
	height := runtime.ChainHeight()
	var dueLines strings.Builder
	page.WriteString("## Stipends teams\n\n")
	lanes.Iterate("", "", func(key string, value any) bool {
		p := value.(*laneConfig)
		parts := strings.SplitN(key, "/", 2)
		idStr, lane := parts[0], p.config.Lane
		page.WriteString("- [Fund " + idStr + " · " + budget.MarkdownText(lane) + "](" + localURL(":"+key) + ")\n")
		p.appendDueLines(&dueLines, key, idStr, height)
		return false
	})
	if dueLines.Len() > 0 {
		page.WriteString("\n## Due payments\n\n" + dueLines.String())
	}
	return page.String()
}

func (p *laneConfig) appendDueLines(out *strings.Builder, key, idStr string, height int64) {
	if p.schedules == nil || p.schedules.Size() == 0 {
		return
	}
	lane := p.config.Lane
	tx := txlink.Realm(realmPath)
	p.schedules.Iterate("", "", func(_ string, sv any) bool {
		s := sv.(*schedule)
		if s.isDue(height) {
			out.WriteString("- [Fund " + idStr + " · " + budget.MarkdownText(lane) + " · Schedule #" + number(s.id) +
				"](" + localURL(":"+key+"/"+number(s.id)) + ") · payment " +
				number(s.paidCount+1) + " of " + number(s.totalPayments) +
				" (due block " + budget.FormatInt(s.nextDueHeight) + ") · [Run PayDue](" +
				tx.Call("PayDue", "programID", idStr, "lane", lane, "scheduleID", number(s.id)) + ")\n")
		}
		return false
	})
}

func (p *laneConfig) renderLane(program treasury.ProgramView) string {
	id, lane, cfg := program.ID, p.config.Lane, p.config
	tx := txlink.Realm(realmPath)
	args := []string{"programID", number(id), "lane", lane}
	height := runtime.ChainHeight()
	var page strings.Builder
	page.WriteString("# Stipends · " + budget.MarkdownText(program.Title) + "\n\n[Fund " + number(id) + " in the treasury](" +
		treasuryURL(":"+number(id)) + ")\n\n**Team** " + budget.MarkdownText(lane) +
		" · **Quorum** " + strconv.Itoa(cfg.Quorum) + " of " + strconv.Itoa(len(cfg.Approvers)) +
		" approvers · **Current block** " + budget.FormatInt(height) + "\n\n" +
		"Approvers propose recurring payment schedules and approve them by quorum (nobody votes on their own stipend). " +
		"Once approved, anyone may call `PayDue` whenever the next payment block arrives (one installment per call). " +
		"Each payment reserves and approves a claim in the treasury under the team's caps, earmark order, and reserve floor.\n\n" +
		"| Role | Address |\n| --- | --- |\n")
	for i, approver := range cfg.Approvers {
		page.WriteString("| Approver " + strconv.Itoa(i+1) + " | " + string(approver) + " |\n")
	}
	page.WriteString("\n")
	if program.Status == treasury.Active {
		page.WriteString("[Propose a schedule](" + tx.Call("ProposeSchedule", args...) + ")")
	}
	if program.Status == treasury.Closed && program.UnpaidClaims == 0 && p.schedules != nil {
		if program.Status == treasury.Active {
			page.WriteString(" · ")
		}
		page.WriteString("[Prune schedules](" + tx.Call("PruneClosed", args...) + ")")
	}
	page.WriteString("\n")
	if program.Pruned || p.schedules == nil {
		return page.String() + "\nSchedule records were pruned.\n"
	}

	due := DueSchedules(id, lane)
	if len(due) > 0 {
		page.WriteString("\n## Due payments\n\n")
		for _, sid := range due {
			s := p.mustSchedule(sid)
			page.WriteString("- [Schedule #" + number(sid) + "](" + localURL(":"+number(id)+"/"+lane+"/"+number(sid)) + ") · " +
				string(s.recipient) + " · " + budget.MarkdownText(program.FormatAmount(s.amount)) +
				" · payment " + number(s.paidCount+1) + " of " + number(s.totalPayments) +
				" (due block " + budget.FormatInt(s.nextDueHeight) + ") · [Run PayDue](" +
				tx.Call("PayDue", "programID", number(id), "lane", lane, "scheduleID", number(sid)) + ")\n")
		}
	}

	if p.schedules.Size() > 0 {
		page.WriteString("\n## Schedules\n\n| Schedule | Recipient | Amount | Every | Paid | Next due | Status |\n| --- | --- | --- | --- | --- | --- | --- |\n")
		p.schedules.ReverseIterateByOffset(0, recentLimit, func(_ string, value any) bool {
			s := value.(*schedule)
			nextDue := "—"
			if s.status == StatusActive && s.nextDueHeight > 0 {
				nextDue = budget.FormatInt(s.nextDueHeight)
				if s.isDue(height) {
					nextDue += " (due)"
				}
			}
			page.WriteString("| [#" + number(s.id) + "](" + localURL(":"+number(id)+"/"+lane+"/"+number(s.id)) + ") | " +
				string(s.recipient) + " | " + budget.MarkdownText(program.FormatAmount(s.amount)) + " | " +
				budget.FormatInt(s.everyBlocks) + " blocks (" + formatBlocksApprox(s.everyBlocks) + ") | " +
				number(s.paidCount) + " / " + number(s.totalPayments) + " | " + nextDue + " | " +
				scheduleStatusLabel(s, height) + " |\n")
			return false
		})
	} else {
		page.WriteString("\nNo schedules proposed yet.\n")
	}
	return page.String()
}

func (p *laneConfig) renderSchedule(program treasury.ProgramView, scheduleID int64) string {
	id, lane, cfg := program.ID, p.config.Lane, p.config
	back := "[Back to the team](" + localURL(":"+number(id)+"/"+lane) + ")"
	if program.Pruned || p.schedules == nil {
		return "# Stipends\n\nSchedule records were pruned. " + back
	}
	s := p.schedule(scheduleID)
	if s == nil {
		return "# Stipends\n\nSchedule not found. " + back
	}
	height := runtime.ChainHeight()
	view := s.view(height)
	tx := txlink.Realm(realmPath)
	args := []string{"programID", number(id), "lane", lane, "scheduleID", number(scheduleID)}

	var page strings.Builder
	page.WriteString("# Schedule " + number(scheduleID) + "\n\n" + back + " · [Fund " + number(id) + " in the treasury](" +
		treasuryURL(":"+number(id)) + ")\n\n**Status** " + scheduleStatusLabel(s, height) +
		" · **Amount** " + budget.MarkdownText(program.FormatAmount(view.Amount)) + " per payment" +
		"\n\n**Interval** every " + budget.FormatInt(view.EveryBlocks) + " blocks (" + formatBlocksApprox(view.EveryBlocks) + " at ~3.7 s/block)" +
		" · **Paid so far** " + number(view.PaidCount) + " of " + number(view.TotalPayments))
	if view.Status == StatusActive && view.NextDueHeight > 0 {
		page.WriteString(" · **Next due block** " + budget.FormatInt(view.NextDueHeight))
		if view.DueNow {
			page.WriteString(" (due now; current block " + budget.FormatInt(height) + ")")
		} else {
			page.WriteString(" (in " + budget.FormatInt(view.NextDueHeight-height) + " blocks)")
		}
	}
	page.WriteString("\n\n**Recipient** " + string(view.Recipient) +
		"\n\n**Proposer** " + string(view.Proposer))
	if view.Memo != "" {
		page.WriteString("\n\n**Memo** " + budget.MarkdownText(view.Memo))
	}
	if view.Status == StatusStopped {
		page.WriteString("\n\n**Stopped by** " + string(view.StoppedBy))
		if view.StopReason != "" {
			page.WriteString(" · **Reason** " + budget.MarkdownText(view.StopReason))
		}
	}
	page.WriteString("\n\n## Approvals (" + strconv.Itoa(cfg.Quorum) + " of " + strconv.Itoa(len(cfg.Approvers)) + " needed)\n\n" +
		"| Approver seat | Address | Vote | Signed by |\n| --- | --- | --- | --- |\n")
	for i, approver := range cfg.Approvers {
		vote, signer := view.Votes[i], string(view.Voters[i])
		switch {
		case vote == treasury.Approved:
			vote = "Approve"
		case vote == treasury.Rejected:
			vote = "Reject"
		case approver == view.Recipient:
			vote = "Recipient · ineligible"
		default:
			vote = "—"
		}
		if signer == "" {
			signer = "—"
		}
		page.WriteString("| " + strconv.Itoa(i+1) + " | " + string(approver) + " | " + vote + " | " + signer + " |\n")
	}

	switch view.Status {
	case StatusPending:
		page.WriteString("\nApprovers: [Approve schedule](" + tx.Call("ApproveSchedule", args...) + ") · [Reject schedule](" +
			tx.Call("RejectSchedule", args...) + ")\n")
		page.WriteString("\nApprovers or sponsor: [Stop schedule](" + tx.Call("StopSchedule", args...) + ")\n")
	case StatusActive:
		if view.DueNow {
			page.WriteString("\nPayment " + number(view.PaidCount+1) + " of " + number(view.TotalPayments) +
				" is due. Anyone can trigger it: [Run PayDue](" + tx.Call("PayDue", args...) + ")\n")
		} else {
			page.WriteString("\nNext payment (" + number(view.PaidCount+1) + " of " + number(view.TotalPayments) +
				") is due at block " + budget.FormatInt(view.NextDueHeight) + ".\n")
		}
		page.WriteString("\nApprovers or sponsor: [Stop schedule](" + tx.Call("StopSchedule", args...) + ")\n")
	}

	if len(view.PaidItems) > 0 {
		tTx := txlink.Realm(treasuryPath)
		page.WriteString("\n## Paid installments\n\n| Installment | Treasury item | Status | Action |\n| --- | --- | --- | --- |\n")
		for i, itemID := range view.PaidItems {
			res := treasury.GetReservation(id, lane, itemID)
			state, action := "claimable", "[Withdraw](" + tTx.Call("Withdraw", "programID", number(id), "lane", lane, "itemID", number(itemID)) + ")"
			if res.Paid {
				state, action = "withdrawn", "—"
			}
			page.WriteString("| " + strconv.Itoa(i+1) + " of " + number(view.TotalPayments) +
				" | [#" + number(itemID) + "](" + treasuryURL(":"+number(id)+"/"+lane+"/"+number(itemID)) + ") | " +
				state + " | " + action + " |\n")
		}
	}
	return page.String()
}

func scheduleStatusLabel(s *schedule, height int64) string {
	if s.status == StatusActive && s.isDue(height) {
		return "active · due now"
	}
	return s.status
}

// formatBlocksApprox converts a block count to an approximate wall-clock duration at ~3.7 s/block.
func formatBlocksApprox(blocks int64) string {
	// Multiply with 64-bit safety for large block intervals: 1 day ≈ 23,351 blocks (86,400 / 3.7).
	if blocks >= 23351 {
		daysTenths := budget.MulDiv(budget.Add(blocks, 1168), 37, 86400)
		whole := daysTenths / 10
		frac := daysTenths % 10
		if whole >= 10 || frac == 0 {
			if whole == 1 && frac == 0 {
				return "~1 day"
			}
			return "~" + budget.FormatInt(whole) + " days"
		}
		return "~" + budget.FormatInt(whole) + "." + number(frac) + " days"
	}
	seconds := budget.MulDiv(blocks, 37, 10)
	if seconds >= 3600 {
		hoursTenths := budget.MulDiv(blocks, 37, 3600)
		return "~" + budget.FormatInt(hoursTenths/10) + "." + number(hoursTenths%10) + " hours"
	}
	if seconds >= 60 {
		mins := (seconds + 30) / 60
		return "~" + budget.FormatInt(mins) + " min"
	}
	return "~" + budget.FormatInt(seconds) + " s"
}

func requireApprovers(approvers []address) {
	for i, approver := range approvers {
		budget.RequireAddress(approver)
		for _, previous := range approvers[:i] {
			if approver == previous {
				panic("approvers must be distinct")
			}
		}
	}
}

func (s *schedule) view(height int64) ScheduleView {
	return ScheduleView{
		ID:             s.id,
		Proposer:       s.proposer,
		Recipient:      s.recipient,
		Amount:         s.amount,
		EveryBlocks:    s.everyBlocks,
		TotalPayments:  s.totalPayments,
		PaidCount:      s.paidCount,
		ApprovedHeight: s.approvedHeight,
		NextDueHeight:  s.nextDueHeight,
		DueNow:         s.isDue(height),
		Status:         s.status,
		Memo:           s.memo,
		Votes:          append([]string(nil), s.votes...),
		Voters:         append([]address(nil), s.voters...),
		StoppedBy:      s.stoppedBy,
		StopReason:     s.stopReason,
		LastItemID:     s.lastItemID,
		PaidItems:      append([]int64(nil), s.paidItems...),
	}
}

func (s *schedule) isDue(height int64) bool {
	return s.status == StatusActive && s.paidCount < s.totalPayments && height >= s.nextDueHeight
}

func (s *schedule) voted(caller address) bool {
	for _, voter := range s.voters {
		if voter == caller {
			return true
		}
	}
	return false
}

func (s *schedule) tally(approvers []address) (approvals, rejections, remaining int) {
	for i, vote := range s.votes {
		switch vote {
		case treasury.Approved:
			approvals++
		case treasury.Rejected:
			rejections++
		default:
			if approvers[i] != s.recipient && !s.voted(approvers[i]) {
				remaining++
			}
		}
	}
	return
}

func (s *schedule) deadlocked(cfg Config) bool {
	approvals, rejections, remaining := s.tally(cfg.Approvers)
	return approvals+remaining < cfg.Quorum && rejections+remaining < cfg.Quorum
}

func mustLane(programID int64, lane string) *laneConfig {
	p, _ := lanes.Get(budget.PolicyLaneKey(programID, lane)).(*laneConfig)
	if p == nil {
		panic("stipends lane is not configured")
	}
	return p
}

func (p *laneConfig) schedule(scheduleID int64) *schedule {
	if p.schedules == nil || scheduleID <= 0 {
		return nil
	}
	s, _ := p.schedules.Get(itemKey(scheduleID)).(*schedule)
	return s
}

func (p *laneConfig) mustSchedule(scheduleID int64) *schedule {
	s := p.schedule(scheduleID)
	if s == nil {
		panic("schedule not found")
	}
	return s
}

func (p *laneConfig) isApprover(caller address) bool {
	for _, approver := range p.config.Approvers {
		if approver == caller {
			return true
		}
	}
	return false
}

func (p *laneConfig) approverIndex(caller address) int {
	for i, approver := range p.config.Approvers {
		if approver == caller {
			return i
		}
	}
	panic("only a configured stipends approver can do that")
}

func callerAddress(cur realm) address {
	if !cur.IsCurrent() || cur.PkgPath() != realmPath {
		panic("invalid stipends context")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("unexpected attached coins")
	}
	return cur.Previous().Address()
}

func itemKey(id int64) string {
	const zeros = "0000000000000000000"
	digits := number(id)
	return zeros[len(digits):] + digits
}

func localURL(rest string) string {
	return strings.TrimPrefix(realmPath, "gno.land") + rest
}

func treasuryURL(rest string) string {
	return strings.TrimPrefix(treasuryPath, "gno.land") + rest
}

func number(n int64) string {
	return strconv.FormatInt(n, 10)
}

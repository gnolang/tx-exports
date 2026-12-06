package stoptag

// transitionRule says that action, applied to an asset in status From, moves
// it to status To.
type transitionRule struct {
	Action Action
	From   AssetStatus
	To     AssetStatus
}

// transitions is the complete StopTag state machine. A pair of action and
// current status that is not listed here is rejected with
// ErrInvalidTransition. Nothing else may change an asset's status.
//
//	normal path:  AVAILABLE --issue--> CHECKED_OUT --return--> AVAILABLE
//	fault path:   CHECKED_OUT --report-fault--> HELD --record-repair-->
//	              REPAIR_RECORDED --clear-repair--> AVAILABLE
//	desk hold:    AVAILABLE --hold--> HELD
//	second fault: REPAIR_RECORDED --hold--> HELD (invalidates the pending repair)
//
// Issue is listed only from AVAILABLE, so checkout is refused in both hold
// states (HELD and REPAIR_RECORDED) and while the asset is already out.
var transitions = []transitionRule{
	{ActionRegister, StatusNone, StatusAvailable},
	{ActionIssue, StatusAvailable, StatusCheckedOut},
	{ActionReturn, StatusCheckedOut, StatusAvailable},
	{ActionReportFault, StatusCheckedOut, StatusHeld},
	{ActionHold, StatusAvailable, StatusHeld},
	{ActionHold, StatusRepairRecorded, StatusHeld},
	{ActionRecordRepair, StatusHeld, StatusRepairRecorded},
	{ActionClearRepair, StatusRepairRecorded, StatusAvailable},
}

// nextStatus returns the status that action moves an asset in status from to,
// and false when the state machine does not allow that action from there.
func nextStatus(from AssetStatus, action Action) (AssetStatus, bool) {
	for _, r := range transitions {
		if r.Action == action && r.From == from {
			return r.To, true
		}
	}
	return StatusNone, false
}

// checkoutBlocked reports whether status is one of the two hold states, in
// which Issue must be refused until a repair is cleared.
func checkoutBlocked(s AssetStatus) bool {
	return s == StatusHeld || s == StatusRepairRecorded
}

package stoptag

// Limits. Every stored field is fixed-size or bounded, so gas and storage stay
// predictable. Tune these before the first deploy, then measure gas again on
// limit-sized inputs (see TestGas_LimitSizedInputs).
const (
	MaxAssets   = 16 // registered assets: a small capped list
	MaxStaff    = 16 // addresses holding at least one staff role
	MaxHistory  = 16 // recent transitions kept per asset; older ones stay in tx events
	MinLabelLen = 3  // shortest accepted asset label
	MaxLabelLen = 24 // longest accepted asset label
)

// AssetStatus is the lifecycle state of one asset. The zero value StatusNone
// marks "not registered", so a zero Asset can never pass as AVAILABLE.
type AssetStatus uint8

const (
	StatusNone           AssetStatus = iota // not registered; never stored on a registered asset
	StatusAvailable                         // AVAILABLE: may be issued
	StatusCheckedOut                        // CHECKED_OUT: issued to the recorded borrower
	StatusHeld                              // HELD: fault reported or desk hold; checkout refused
	StatusRepairRecorded                    // REPAIR_RECORDED: repair recorded, not cleared; checkout refused
)

// String returns the status name shown on status pages and in events.
func (s AssetStatus) String() string {
	switch s {
	case StatusAvailable:
		return "AVAILABLE"
	case StatusCheckedOut:
		return "CHECKED_OUT"
	case StatusHeld:
		return "HELD"
	case StatusRepairRecorded:
		return "REPAIR_RECORDED"
	default:
		return "NONE"
	}
}

// Action names one entry point of the state machine. Transition records and
// events store the action that caused them.
type Action uint8

const (
	ActionNone         Action = iota
	ActionRegister            // admin registers a new asset label
	ActionIssue               // desk issues an available asset to a borrower
	ActionReturn              // the recorded borrower returns the asset without a fault
	ActionReportFault         // the recorded borrower returns the asset with a fault
	ActionHold                // desk puts an asset on hold (new fault, or before any checkout)
	ActionRecordRepair        // a maintainer records the repair of a held asset
	ActionClearRepair         // a different inspector clears that exact repair revision
)

// String returns the action name used on status pages and in events.
func (a Action) String() string {
	switch a {
	case ActionRegister:
		return "register"
	case ActionIssue:
		return "issue"
	case ActionReturn:
		return "return"
	case ActionReportFault:
		return "report-fault"
	case ActionHold:
		return "hold"
	case ActionRecordRepair:
		return "record-repair"
	case ActionClearRepair:
		return "clear-repair"
	default:
		return "none"
	}
}

// FaultCode is the fixed vocabulary for faults. StopTag stores a code, never a
// freeform report, serial number or personal name.
type FaultCode uint8

const (
	FaultNone        FaultCode = iota
	FaultNotWorking            // "not-working": does not power on or does not do its job
	FaultDamaged               // "damaged": visible physical damage
	FaultMissingPart           // "missing-part": a part or accessory is missing
	FaultOther                 // "other": anything else; details stay off-chain
)

// String returns the code as accepted by ParseFaultCode.
func (c FaultCode) String() string {
	switch c {
	case FaultNotWorking:
		return "not-working"
	case FaultDamaged:
		return "damaged"
	case FaultMissingPart:
		return "missing-part"
	case FaultOther:
		return "other"
	default:
		return "none"
	}
}

// ParseFaultCode maps the string argument of ReportFault and Hold to a code.
// It returns false for anything outside the fixed vocabulary, including "none".
func ParseFaultCode(s string) (FaultCode, bool) {
	switch s {
	case "not-working":
		return FaultNotWorking, true
	case "damaged":
		return FaultDamaged, true
	case "missing-part":
		return FaultMissingPart, true
	case "other":
		return FaultOther, true
	default:
		return FaultNone, false
	}
}

// RepairCode is the fixed vocabulary for recorded repairs.
type RepairCode uint8

const (
	RepairNone         RepairCode = iota
	RepairFixed                   // "fixed": the reported fault was fixed
	RepairPartReplaced            // "part-replaced": a part or accessory was replaced
	RepairNoFaultFound            // "no-fault-found": checked; the fault could not be reproduced
)

// String returns the code as accepted by ParseRepairCode.
func (c RepairCode) String() string {
	switch c {
	case RepairFixed:
		return "fixed"
	case RepairPartReplaced:
		return "part-replaced"
	case RepairNoFaultFound:
		return "no-fault-found"
	default:
		return "none"
	}
}

// ParseRepairCode maps the string argument of RecordRepair to a code. It
// returns false for anything outside the fixed vocabulary, including "none".
func ParseRepairCode(s string) (RepairCode, bool) {
	switch s {
	case "fixed":
		return RepairFixed, true
	case "part-replaced":
		return RepairPartReplaced, true
	case "no-fault-found":
		return RepairNoFaultFound, true
	default:
		return RepairNone, false
	}
}

// Asset is one loanable item, identified by the public label on its QR tag.
// Only fixed fields are stored: no serial numbers, names or freeform text.
type Asset struct {
	Label         string          // public desk label, e.g. "AV-TRIPOD-01" (see validLabel)
	Status        AssetStatus     // current lifecycle state
	Rev           uint64          // 1 at registration, +1 on every accepted transition
	Borrower      address         // recorded borrower while CHECKED_OUT, empty otherwise
	Fault         FaultCode       // fault behind the current hold, FaultNone when not held
	Repair        *RepairRevision // pending repair while REPAIR_RECORDED, nil otherwise
	LastCleared   *RepairRevision // most recent cleared repair: the attestation shown on the status page
	UpdatedAt     int64           // block time (unix seconds) of the last transition
	UpdatedHeight int64           // block height of the last transition
	History       []Transition    // recent transitions, oldest first, at most MaxHistory entries
}

// RepairRevision is one recorded repair. ClearRepair must name its Rev
// exactly, and the inspector who clears it must differ from its Maintainer.
type RepairRevision struct {
	Rev            uint64     // asset revision produced by RecordRepair
	Code           RepairCode // what the maintainer did
	Maintainer     address    // signer who recorded the repair; may never clear it
	RecordedAt     int64      // block time (unix seconds) of RecordRepair
	RecordedHeight int64      // block height of RecordRepair
	Inspector      address    // signer who cleared it; empty until cleared
	ClearedAt      int64      // block time (unix seconds) of ClearRepair; 0 until cleared
	ClearedHeight  int64      // block height of ClearRepair; 0 until cleared
}

// Transition is one accepted state change, as kept in Asset.History and
// mirrored by one EventTransition event.
type Transition struct {
	Rev    uint64      // asset revision after this transition
	Action Action      // entry point that caused it
	From   AssetStatus // status before
	To     AssetStatus // status after
	Actor  address     // signer who performed it (the attester)
	Code   uint8       // FaultCode for report-fault and hold, RepairCode for record-repair, 0 otherwise
	Height int64       // block height
	Time   int64       // block time (unix seconds)
}

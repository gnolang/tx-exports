package stiles

// Error codes. Every guard panics with one of these, optionally followed by ": detail".
const (
	ErrNotRealm            = "ERR_NOT_REALM"
	ErrNotAdmin            = "ERR_NOT_ADMIN"
	ErrDuplicate           = "ERR_DUPLICATE"
	ErrUnknownRealm        = "ERR_UNKNOWN_REALM"
	ErrBadPath             = "ERR_BAD_PATH"
	ErrBadAdmin            = "ERR_BAD_ADMIN"
	ErrNilFactory          = "ERR_NIL_FACTORY"
	ErrNilLedger           = "ERR_NIL_LEDGER"
	ErrDelay               = "ERR_DELAY"
	ErrRulesParse          = "ERR_RULES_PARSE"
	ErrPendingExists       = "ERR_PENDING_EXISTS"
	ErrNoPending           = "ERR_NO_PENDING"
	ErrNoChange            = "ERR_NO_CHANGE"
	ErrScenarioParse       = "ERR_SCENARIO_PARSE"
	ErrSuiteFull           = "ERR_SUITE_FULL"
	ErrInSuite             = "ERR_IN_SUITE"
	ErrBadClass            = "ERR_BAD_CLASS"
	ErrSuccessorAdmin      = "ERR_SUCCESSOR_ADMIN"
	ErrAlreadySuperseded   = "ERR_ALREADY_SUPERSEDED"
	ErrNotSuccessor        = "ERR_NOT_SUCCESSOR"
	ErrSuccessorSuperseded = "ERR_SUCCESSOR_SUPERSEDED"
	ErrDupRun              = "ERR_DUP_RUN"
	ErrEmptySuite          = "ERR_EMPTY_SUITE"
	ErrHarness             = "ERR_HARNESS"
	ErrNothingToAudit      = "ERR_NOTHING_TO_AUDIT"
	ErrUnknownRun          = "ERR_UNKNOWN_RUN"
	ErrUnknownFinding      = "ERR_UNKNOWN_FINDING"
	ErrMissingInvariant    = "ERR_MISSING_INVARIANT"
)

func fail(code, detail string) {
	if detail == "" {
		panic(code)
	}
	panic(code + ": " + detail)
}

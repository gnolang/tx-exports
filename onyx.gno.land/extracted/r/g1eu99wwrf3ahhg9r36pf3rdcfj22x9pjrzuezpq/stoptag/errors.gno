package stoptag

import "errors"

// Every rejected call panics with exactly one of these errors, so the
// transaction aborts with no state change. Tests assert on these messages.
var (
	ErrNotImplemented    = errors.New("stoptag: not implemented yet")
	ErrInvalidRealm      = errors.New("stoptag: invalid realm token")
	ErrCallerNotUser     = errors.New("stoptag: caller must be a user account, not a realm")
	ErrNotAdmin          = errors.New("stoptag: caller is not the admin")
	ErrNotDesk           = errors.New("stoptag: caller does not hold the desk role")
	ErrNotMaintainer     = errors.New("stoptag: caller does not hold the maintainer role")
	ErrNotInspector      = errors.New("stoptag: caller does not hold the inspector role")
	ErrNotBorrower       = errors.New("stoptag: caller is not the recorded borrower")
	ErrSameSigner        = errors.New("stoptag: the maintainer who recorded a repair cannot clear it")
	ErrUnknownAsset      = errors.New("stoptag: unknown asset")
	ErrDuplicateAsset    = errors.New("stoptag: asset already registered")
	ErrAssetLimit        = errors.New("stoptag: asset limit reached")
	ErrStaffLimit        = errors.New("stoptag: staff limit reached")
	ErrInvalidLabel      = errors.New("stoptag: invalid asset label")
	ErrInvalidAddress    = errors.New("stoptag: invalid address")
	ErrInvalidRole       = errors.New("stoptag: invalid role")
	ErrInvalidFault      = errors.New("stoptag: invalid fault code")
	ErrInvalidRepair     = errors.New("stoptag: invalid repair code")
	ErrStaleRevision     = errors.New("stoptag: stale revision")
	ErrInvalidTransition = errors.New("stoptag: action not allowed in the current status")
)

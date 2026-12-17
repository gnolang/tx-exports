package xrealm

type FailureCode int

const (
	ErrNone FailureCode = iota
	ErrManifestInvalid
	ErrNotRegistered
	ErrCapabilityMissing
	ErrVersionIncompatible
	ErrModeUnsupported
	ErrRealmMismatch
	ErrOriginNotAllowed
	ErrStaleToken
	ErrPreconditionFailed
	ErrPostconditionFailed
	ErrDuplicateVersion
	ErrDeprecated
	ErrReceiptInvalid
	ErrReceiptUnauthorized
	ErrSnapshotInvalid
)

func (code FailureCode) String() string {
	switch code {
	case ErrNone:
		return "none"
	case ErrManifestInvalid:
		return "manifest-invalid"
	case ErrNotRegistered:
		return "not-registered"
	case ErrCapabilityMissing:
		return "capability-missing"
	case ErrVersionIncompatible:
		return "version-incompatible"
	case ErrModeUnsupported:
		return "mode-unsupported"
	case ErrRealmMismatch:
		return "realm-mismatch"
	case ErrOriginNotAllowed:
		return "origin-not-allowed"
	case ErrStaleToken:
		return "stale-token"
	case ErrPreconditionFailed:
		return "precondition-failed"
	case ErrPostconditionFailed:
		return "postcondition-failed"
	case ErrDuplicateVersion:
		return "duplicate-version"
	case ErrDeprecated:
		return "deprecated"
	case ErrReceiptInvalid:
		return "receipt-invalid"
	case ErrReceiptUnauthorized:
		return "receipt-unauthorized"
	case ErrSnapshotInvalid:
		return "snapshot-invalid"
	default:
		panic("xrealm: unknown failure code")
	}
}

type Failure struct {
	Code    FailureCode
	Subject string
	Detail  string
}

type Status int

const (
	StatusPassed Status = iota + 1
	StatusFailed
)

func (status Status) String() string {
	switch status {
	case StatusPassed:
		return "passed"
	case StatusFailed:
		return "failed"
	default:
		panic("xrealm: unknown status")
	}
}

type Outcome struct {
	Status  Status
	Failure *Failure
}

func Passed() Outcome {
	return Outcome{Status: StatusPassed}
}

func Failed(code FailureCode, subject string, detail string) Outcome {
	return Outcome{
		Status: StatusFailed,
		Failure: &Failure{
			Code:    code,
			Subject: subject,
			Detail:  detail,
		},
	}
}

func (outcome Outcome) IsOK() bool {
	return outcome.Status == StatusPassed
}

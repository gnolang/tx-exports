// Package fault defines the coded errors of the Coo packages and realms.
//
// Every failure carries a stable code that clients map without parsing free text.
// Pure packages return *Error values;
// a realm turns them into a panic with Panic, whose message reads "coo: <code>: <detail>".
// Broken invariants (corrupt storage, impossible states) panic directly through Invariant:
// they mean a bug, never bad input.
package fault

// Error codes.
const (
	CodeUnauthorized    = "unauthorized"
	CodeInvalidArgument = "invalid_argument"
	CodeNotFound        = "not_found"
	CodePayment         = "payment"
	CodeInactive        = "inactive"
	CodeAlreadyClaimed  = "already_claimed"
	CodeBadSignature    = "bad_signature"
	CodeHalted          = "halted"
	CodeRateLimited     = "rate_limited"
	CodeInvariant       = "invariant"
)

// panicPrefix starts every panic message raised through this package.
const panicPrefix = "coo: "

// Error is a coded failure: "<code>: <detail>".
type Error struct {
	Code   string
	Detail string
}

// Error implements the error interface.
func (e *Error) Error() string {
	return e.Code + ": " + e.Detail
}

// New returns a coded error. It is never nil.
func New(code, detail string) *Error {
	return &Error{Code: code, Detail: detail}
}

// Unauthorized returns an unauthorized error.
func Unauthorized(detail string) *Error {
	return New(CodeUnauthorized, detail)
}

// InvalidArgument returns an invalid_argument error.
func InvalidArgument(detail string) *Error {
	return New(CodeInvalidArgument, detail)
}

// NotFound returns a not_found error.
func NotFound(detail string) *Error {
	return New(CodeNotFound, detail)
}

// Inactive returns an inactive error.
func Inactive(detail string) *Error {
	return New(CodeInactive, detail)
}

// AlreadyClaimed returns an already_claimed error.
func AlreadyClaimed(detail string) *Error {
	return New(CodeAlreadyClaimed, detail)
}

// BadSignature returns a bad_signature error.
func BadSignature(detail string) *Error {
	return New(CodeBadSignature, detail)
}

// RateLimited returns a rate_limited error.
func RateLimited(detail string) *Error {
	return New(CodeRateLimited, detail)
}

// Fail panics with a coded message: "coo: <code>: <detail>".
func Fail(code, detail string) {
	panic(panicPrefix + code + ": " + detail)
}

// Panic panics with err in the realm format.
// A nil err is a no-op.
// A coded error keeps its code; any other error becomes an invariant failure.
// A nil *Error wrapped in a non-nil error interface is an invariant failure too:
// it means a function returned a typed nil instead of nil.
func Panic(err error) {
	if err == nil {
		return
	}

	if coded, ok := err.(*Error); ok {
		if coded == nil {
			Fail(CodeInvariant, "nil *fault.Error passed as a non-nil error")
		}

		Fail(coded.Code, coded.Detail)
	}

	Fail(CodeInvariant, err.Error())
}

// Invariant panics with an invariant failure when condition is false.
func Invariant(condition bool, detail string) {
	if !condition {
		Fail(CodeInvariant, detail)
	}
}

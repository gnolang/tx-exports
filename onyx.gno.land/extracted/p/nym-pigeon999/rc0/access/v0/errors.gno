package access

// Error codes returned by Manager.
// A realm turns them into its own panic format, e.g. panic("treasury: " + err.Error()).
const (
	ErrUnauthorized    = "unauthorized"
	ErrInvalidArgument = "invalid_argument"
	ErrNotFound        = "not_found"
)

// Error is a coded access-control failure: "<code>: <detail>".
type Error struct {
	Code   string
	Detail string
}

// Error implements the error interface.
func (e *Error) Error() string { return e.Code + ": " + e.Detail }

// newError returns a coded error as an error value. It is never nil.
func newError(code, detail string) error { return &Error{Code: code, Detail: detail} }

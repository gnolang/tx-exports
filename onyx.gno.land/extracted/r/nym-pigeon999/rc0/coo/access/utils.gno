package access

import (
	"strconv"

	"gno.land/p/nym-pigeon999/rc0/access/v0"
)

// Error codes.
// Panics read "access: <code>: <detail>".
const (
	ErrUnauthorized    = access.ErrUnauthorized
	ErrInvalidArgument = access.ErrInvalidArgument
	ErrNotFound        = access.ErrNotFound
	ErrInvariant       = "invariant"
)

// fail panics with a coded message: "access: <code>: <detail>".
func fail(code, detail string) {
	panic("access: " + code + ": " + detail)
}

// Address is this realm's address. It holds nothing.
func Address() address {
	return self
}

// formatRoleID formats a role id for events.
func formatRoleID(roleID uint64) string {
	return strconv.FormatUint(roleID, 10)
}

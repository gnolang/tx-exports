package access

import "gno.land/p/nym-pigeon999/rc1/access/v0"

// must panics with err in this realm's format.
// A nil err is a no-op.
func must(err error) {
	if err == nil {
		return
	}

	if accessError, ok := err.(*access.Error); ok {
		fail(accessError.Code, accessError.Detail)
	}

	fail(ErrInvalidArgument, err.Error())
}

// invariant fails when a condition that only a bug can break is false.
func invariant(holds bool, detail string) {
	if !holds {
		fail(ErrInvariant, detail)
	}
}

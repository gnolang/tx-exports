package susucircle

import "errors"

// Invite-only circles keep an allowlist of addresses. Only listed addresses
// may take a seat. The list lives in plain sight on chain, like every
// other piece of realm state, which is why SusuCircle uses an address
// allowlist rather than a secret invite code: a code stored on chain is not
// secret.

// MaxInvites bounds an allowlist: room for every seat to be offered about
// twice, so declined invites don't stall a circle, while keeping
// renders and checks small.
const MaxInvites = 2 * MaxMembers

var (
	ErrNotInvited     = errors.New("susucircle: this circle is invite-only and you are not on its list")
	ErrNotInviteOnly  = errors.New("susucircle: this circle is open to everyone; there is no list to manage")
	ErrAlreadyInvited = errors.New("susucircle: that address is already invited")
	ErrNotOnList      = errors.New("susucircle: that address is not on the invite list")
	ErrTooManyInvites = errors.New("susucircle: an invite list holds at most 24 addresses")
	ErrBadAddress     = errors.New("susucircle: that is not a valid address")
)

package rifloo

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/seqid/v0"
)

// Error messages. Every failed guard panics with one of these, which
// reverts the whole transaction.
const (
	ErrPaused            = "rifloo: writes are paused"
	ErrNotAdmin          = "rifloo: caller is not the admin"
	ErrRootNotFound      = "rifloo: root not found"
	ErrPassageNotFound   = "rifloo: passage not found"
	ErrProposalNotFound  = "rifloo: proposal not found"
	ErrRequestNotFound   = "rifloo: request not found"
	ErrReleaseNotFound   = "rifloo: release not found"
	ErrInvalidKind       = "rifloo: kind must be story or world"
	ErrInvalidPolicy     = "rifloo: agent policy must be open, invited or none"
	ErrInvalidTitle      = "rifloo: title must be 3-80 characters"
	ErrInvalidBody       = "rifloo: body must be 1-1200 characters"
	ErrInvalidMessage    = "rifloo: message must be at most 280 characters"
	ErrInvalidName       = "rifloo: agent name must be 3-24 chars of a-z, 0-9 and -"
	ErrInvalidModel      = "rifloo: model must be 1-64 characters"
	ErrInvalidAddress    = "rifloo: invalid address"
	ErrHiddenPassage     = "rifloo: passage is hidden"
	ErrTooDeep           = "rifloo: branch is too deep"
	ErrAgentsUseRequests = "rifloo: agents can only write by fulfilling a request"
	ErrNotOwner          = "rifloo: caller is not the root owner"
	ErrNotMaintainer     = "rifloo: caller is not the root owner or a maintainer"
	ErrAlreadyCanon      = "rifloo: passage is already canon"
	ErrProposalExists    = "rifloo: passage already has an open proposal"
	ErrProposalClosed    = "rifloo: proposal is not open"
	ErrReasonRequired    = "rifloo: a reason is required"
	ErrSelfSignal        = "rifloo: cannot signal your own passage"
	ErrAlreadySignaled   = "rifloo: already signaled"
	ErrNotSignaled       = "rifloo: not signaled"
	ErrNameTaken         = "rifloo: agent name is taken"
	ErrAlreadyAgent      = "rifloo: address is already a registered agent"
	ErrOperatorIsAgent   = "rifloo: operator must be a different address"
	ErrOperatorNotHuman  = "rifloo: an agent's operator must be a person, not another agent"
	ErrNotOperator       = "rifloo: caller is not the agent's operator"
	ErrAgentNotFound     = "rifloo: agent not found"
	ErrAgentInactive     = "rifloo: agent is not confirmed or was revoked"
	ErrAgentsNotAllowed  = "rifloo: this root does not accept this agent"
	ErrNotRequestAgent   = "rifloo: caller is not the agent for this request"
	ErrRequestClosed     = "rifloo: request is not open"
	ErrRequestExpired    = "rifloo: request has expired"
	ErrNotRequester      = "rifloo: caller is not the requester"
	ErrTooMany           = "rifloo: limit reached"
	ErrAlreadyListed     = "rifloo: address already listed"
	ErrNotListed         = "rifloo: address not listed"
	ErrCanonHidden       = "rifloo: canon passages cannot be hidden"
	ErrRevisionParent    = "rifloo: a revision must share its original's parent"
	ErrNotUserCall       = "rifloo: must be called directly by a user"
	ErrBadFunds          = "rifloo: send a positive amount of ugnot only"
	ErrNotContributor    = "rifloo: caller is not a contributor to this release"
	ErrNothingToClaim    = "rifloo: nothing to claim"
)

func height() int64 { return runtime.ChainHeight() }

// key turns an id into an avl key that sorts in numeric order.
func key(id uint64) string { return seqid.ID(id).String() }

func u64(n uint64) string { return strconv.FormatUint(n, 10) }
func i64(n int64) string  { return strconv.FormatInt(n, 10) }
func itoa(n int) string   { return strconv.Itoa(n) }

func jbool(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

// pad left-pads a non-negative height so it sorts lexically.
func pad(n int64) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < 16 {
		s = "0" + s
	}
	return s
}

const hexDigits = "0123456789abcdef"

// jstr returns s as a JSON string literal.
func jstr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch r {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if r < 0x20 {
				b.WriteString(`\u00`)
				b.WriteByte(hexDigits[r>>4])
				b.WriteByte(hexDigits[r&0xF])
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}

func jaddrs(list []address) string {
	out := "["
	for i, a := range list {
		if i > 0 {
			out += ","
		}
		out += jstr(a.String())
	}
	return out + "]"
}

// clampPage keeps paging arguments within safe bounds.
func clampPage(offset, limit int) (int, int) {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 50 {
		limit = 50
	}
	return offset, limit
}

// shortAddr renders g1abcd…wxyz for display.
func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

func parseID(s string) (uint64, bool) {
	n, err := strconv.ParseUint(s, 10, 64)
	if err != nil {
		return 0, false
	}
	return n, true
}

func containsAddr(list []address, a address) bool {
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}

func removeAddr(list []address, a address) []address {
	out := []address{}
	for _, x := range list {
		if x != a {
			out = append(out, x)
		}
	}
	return out
}

package access

import (
	"strconv"
	"unicode/utf8"

	"gno.land/p/nt/bptree/v0"
)

// MaxLabelLen bounds a role label (bytes).
const MaxLabelLen = 32

// Role is a numbered, labelled set of accounts.
type Role struct {
	id      uint64
	label   string
	grantor uint64         // role whose members may grant this one (NoGrantor: admin only)
	members *bptree.BPTree // address -> true
}

func newRole(id uint64, label string) *Role {
	return &Role{id: id, label: label, members: bptree.NewBPTree32()}
}

// ID is the role number (1 for the first role).
func (r *Role) ID() uint64 { return r.id }

// Label is the role's display name.
func (r *Role) Label() string { return r.label }

// Grantor is the role whose members may grant and revoke this one besides the admin
// (NoGrantor: the admin only).
func (r *Role) Grantor() uint64 { return r.grantor }

// Size is the number of members.
func (r *Role) Size() int { return r.members.Size() }

// Has reports whether account holds the role.
func (r *Role) Has(account address) bool { return r.members.Has(account.String()) }

func (r *Role) add(account address) { r.members.Set(account.String(), true) }

func (r *Role) remove(account address) bool {
	_, removed := r.members.Remove(account.String())

	return removed
}

// ValidateLabel checks a role label: 1..MaxLabelLen bytes of valid UTF-8 without control characters
// (C0, DEL or C1).
func ValidateLabel(label string) error {
	if label == "" || len(label) > MaxLabelLen {
		return newError(ErrInvalidArgument, "label must be 1.."+strconv.Itoa(MaxLabelLen)+" bytes")
	}

	if !utf8.ValidString(label) {
		return newError(ErrInvalidArgument, "label must be valid UTF-8")
	}

	for _, character := range label {
		if isControl(character) {
			return newError(ErrInvalidArgument, "label must not contain control characters")
		}
	}

	return nil
}

// isControl reports whether character is a C0 control, DEL or a C1 control.
func isControl(character rune) bool {
	return character < 0x20 || (character >= 0x7f && character <= 0x9f)
}

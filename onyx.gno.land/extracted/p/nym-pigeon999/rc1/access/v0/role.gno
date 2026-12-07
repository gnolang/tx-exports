package access

import (
	"strconv"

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

// ValidateLabel checks a role label: 1..MaxLabelLen chars of a-z, 0-9 and "_".
// Labels show up in Render output and events, so they stay plain identifiers.
func ValidateLabel(label string) error {
	if label == "" || len(label) > MaxLabelLen {
		return newError(ErrInvalidArgument, "label must be 1.."+strconv.Itoa(MaxLabelLen)+" chars")
	}

	for index := 0; index < len(label); index++ {
		character := label[index]
		isLetter := character >= 'a' && character <= 'z'
		isDigit := character >= '0' && character <= '9'

		if !isLetter && !isDigit && character != '_' {
			return newError(ErrInvalidArgument, "label may only contain a-z 0-9 _")
		}
	}

	return nil
}

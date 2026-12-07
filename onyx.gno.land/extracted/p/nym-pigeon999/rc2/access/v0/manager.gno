// Package access is an access manager for Coo realms,
// in the style of the gnoswap AccessManager and OpenZeppelin's AccessControl:
//
//   - admin: the root of trust, a single account (the deployer at first) held in an ownable.Ownable.
//     The admin creates roles, sets who may grant each role, and grants or revokes any role.
//     The seat moves in two steps: the admin proposes a successor (ProposeAdmin),
//     which then accepts (AcceptAdmin), so a mistyped address never takes it.
//   - roles: numbered, labelled sets of accounts.
//     A realm decides what each role may do (e.g. the Coo treasury's "manager" withdraws funds).
//     Each role has a grantor role whose members may grant and revoke it besides the admin
//     (NoGrantor: the admin only).
//     A grantor is set once, by the admin, and a role is never its own grantor,
//     so a role's members cannot add to their own role.
//
// A governance or operator account is a role like any other, granted by the admin.
// A realm gives that role its powers (e.g. as the grantor of the keeper role)
// and keeps the admin's own powers to the admin.
//
// A Manager is a plain object: the realm keeps it in a package variable
// and passes the caller it authenticated (cur.Previous().Address()) as `by`.
// Mutating methods return an *Error instead of panicking, so the realm chooses its own panic format.
//
// The methods trust `by`: they never authenticate it themselves.
// Whoever holds a *Manager can pass the admin's address and grant any role,
// so the realm must keep it in an unexported variable and never return it
// (or a *Role it holds) from an exported function.
package access

import (
	"strconv"
	"strings"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/ownable/v0"
)

// NoGrantor is the grantor of a role that only the admin grants.
const NoGrantor uint64 = 0

// roleKeyWidth is the number of digits of a role key.
// Role ids are zero-padded so the tree iterates them in numeric order.
const roleKeyWidth = 20

// Manager holds the admin and the roles.
type Manager struct {
	// owner holds the admin seat.
	//
	// Ownable's own TransferOwnership is not used:
	// it moves the seat in one step and accepts any valid address,
	// so a typo (or an all-caps spelling, which never matches a caller) would lose the seat for good.
	// AcceptAdmin installs a new Ownable for the successor instead.
	//
	// DropOwnership is not exposed:
	// without an admin, nobody could grant the roles only the admin grants.
	owner        *ownable.Ownable
	pendingAdmin address        // proposed successor ("" when none)
	roles        *bptree.BPTree // padded role id -> *Role
	lastRoleID   uint64
}

// New returns a manager administered by admin, with no roles.
// It panics if admin is not a valid lowercase address.
func New(admin address) *Manager {
	if !admin.IsValid() {
		panic("access: invalid admin address " + strconv.Quote(admin.String()))
	}

	if checkLowercase(admin) != nil {
		panic("access: admin address must be lowercase " + strconv.Quote(admin.String()))
	}

	return &Manager{owner: ownable.NewWithAddress(admin), roles: bptree.NewBPTree32()}
}

// Admin is the admin account.
func (m *Manager) Admin() address { return m.owner.Owner() }

// PendingAdmin is the proposed successor of the admin ("" when none).
func (m *Manager) PendingAdmin() address { return m.pendingAdmin }

// IsAdmin reports whether account is the admin.
func (m *Manager) IsAdmin(account address) bool {
	return account != "" && m.owner.OwnedBy(account)
}

// CheckAdmin fails unless by is the admin.
func (m *Manager) CheckAdmin(by address) error {
	if !m.IsAdmin(by) {
		return newError(ErrUnauthorized, "admin only")
	}

	return nil
}

// ProposeAdmin proposes candidate as the next admin;
// the seat moves only when candidate calls AcceptAdmin.
// A new proposal replaces the previous one, and "" withdraws it.
// Admin only.
func (m *Manager) ProposeAdmin(by, candidate address) error {
	if err := m.CheckAdmin(by); err != nil {
		return err
	}

	if candidate != "" {
		if err := checkAddress(candidate); err != nil {
			return err
		}
	}

	m.pendingAdmin = candidate

	return nil
}

// AcceptAdmin moves the admin seat to by, which must be the proposed successor.
// The previous admin loses its authority.
func (m *Manager) AcceptAdmin(by address) error {
	if m.pendingAdmin == "" || by != m.pendingAdmin {
		return newError(ErrUnauthorized, "only the proposed admin can accept")
	}

	m.owner = ownable.NewWithAddress(by)
	m.pendingAdmin = ""

	return nil
}

// AddRole creates a role that only the admin grants and returns its id.
// Admin only.
func (m *Manager) AddRole(by address, label string) (uint64, error) {
	if err := m.CheckAdmin(by); err != nil {
		return 0, err
	}

	if err := ValidateLabel(label); err != nil {
		return 0, err
	}

	if m.lastRoleID == ^uint64(0) {
		return 0, newError(ErrInvalidArgument, "role ids exhausted")
	}

	m.lastRoleID++
	role := newRole(m.lastRoleID, label)
	m.roles.Set(roleKey(role.id), role)

	return role.id, nil
}

// SetRoleGrantor lets the members of grantor grant and revoke role id, besides the admin.
// It can be set once per role; grantor must be another existing role.
// Admin only.
func (m *Manager) SetRoleGrantor(by address, id, grantor uint64) error {
	if err := m.CheckAdmin(by); err != nil {
		return err
	}

	role, err := m.existingRole(id)
	if err != nil {
		return err
	}

	if role.grantor != NoGrantor {
		return newError(ErrInvalidArgument, "role "+formatID(id)+" already has a grantor")
	}

	if grantor == id {
		return newError(ErrInvalidArgument, "a role cannot grant itself")
	}

	if _, err := m.existingRole(grantor); err != nil {
		return err
	}

	role.grantor = grantor

	return nil
}

// CanGrant reports whether by may grant and revoke role id:
// the admin, or a member of the role's grantor.
func (m *Manager) CanGrant(by address, id uint64) bool {
	if m.IsAdmin(by) {
		return true
	}

	role := m.Role(id)

	return role != nil && role.grantor != NoGrantor && m.HasRole(role.grantor, by)
}

// checkGrant fails unless role exists and by may grant it.
func (m *Manager) checkGrant(by address, id uint64) (*Role, error) {
	role, err := m.existingRole(id)
	if err != nil {
		return nil, err
	}

	if !m.CanGrant(by, id) {
		detail := "admin only"
		if role.grantor != NoGrantor {
			detail = "admin or role " + formatID(role.grantor) + " only"
		}

		return nil, newError(ErrUnauthorized, detail)
	}

	return role, nil
}

// SetRoleLabel renames a role. Admin only.
func (m *Manager) SetRoleLabel(by address, id uint64, label string) error {
	if err := m.CheckAdmin(by); err != nil {
		return err
	}

	if err := ValidateLabel(label); err != nil {
		return err
	}

	role, err := m.existingRole(id)
	if err != nil {
		return err
	}

	role.label = label

	return nil
}

// Grant adds account to a role.
// The admin, or a member of the role's grantor.
func (m *Manager) Grant(by address, id uint64, account address) error {
	role, err := m.checkGrant(by, id)
	if err != nil {
		return err
	}

	if err := checkAddress(account); err != nil {
		return err
	}

	if role.Has(account) {
		return newError(ErrInvalidArgument, "account already has role "+formatID(id))
	}

	role.add(account)

	return nil
}

// Revoke removes account from a role.
// The admin, or a member of the role's grantor.
func (m *Manager) Revoke(by address, id uint64, account address) error {
	role, err := m.checkGrant(by, id)
	if err != nil {
		return err
	}

	if err := checkLowercase(account); err != nil {
		return err
	}

	if !role.remove(account) {
		return newError(ErrNotFound, "account does not have role "+formatID(id))
	}

	return nil
}

// Renounce lets caller drop one of its own roles (e.g. a key it believes leaked).
// confirmation must equal caller, so a role is never dropped by a mistyped call.
func (m *Manager) Renounce(caller address, id uint64, confirmation address) error {
	if caller == "" || confirmation != caller {
		return newError(ErrInvalidArgument, "callerConfirmation must be the caller's address")
	}

	role, err := m.existingRole(id)
	if err != nil {
		return err
	}

	if !role.remove(caller) {
		return newError(ErrNotFound, "caller does not have role "+formatID(id))
	}

	return nil
}

// Role returns the role with this id, or nil.
func (m *Manager) Role(id uint64) *Role {
	value := m.roles.Get(roleKey(id))
	if value == nil {
		return nil
	}

	return asRole(value)
}

// HasRole reports whether account holds the role (false for unknown roles).
func (m *Manager) HasRole(id uint64, account address) bool {
	role := m.Role(id)

	return role != nil && account != "" && role.Has(account)
}

// checkAddress fails unless account is a valid, lowercase address.
func checkAddress(account address) error {
	if !account.IsValid() {
		return newError(ErrInvalidArgument, "invalid address")
	}

	return checkLowercase(account)
}

// checkLowercase fails when account has uppercase letters.
// An all-caps bech32 address is valid and names the same account,
// but the admin seat and role members are compared as strings,
// so it would never match the account's (lowercase) caller address.
func checkLowercase(account address) error {
	text := account.String()
	for index := 0; index < len(text); index++ {
		if text[index] >= 'A' && text[index] <= 'Z' {
			return newError(ErrInvalidArgument, "address must be lowercase")
		}
	}

	return nil
}

// existingRole returns the role with this id, or a not_found error.
func (m *Manager) existingRole(id uint64) (*Role, error) {
	role := m.Role(id)
	if role == nil {
		return nil, newError(ErrNotFound, "role "+formatID(id))
	}

	return role, nil
}

// asRole unwraps a value of the roles tree.
func asRole(value any) *Role {
	role, ok := value.(*Role)
	if !ok || role == nil {
		panic("access: corrupt role entry")
	}

	return role
}

// roleKey is the roles tree key of id: its decimal digits, zero-padded to roleKeyWidth.
func roleKey(id uint64) string {
	digits := formatID(id)

	return strings.Repeat("0", roleKeyWidth-len(digits)) + digits
}

// formatID formats a role id in decimal.
func formatID(id uint64) string { return strconv.FormatUint(id, 10) }

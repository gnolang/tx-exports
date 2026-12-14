// Wristband: the lendable, expiring access pass, a feature of Propforge.
//
// Propforge is the issuer. It owns the pass map and the venue registry and is
// the source of truth for every pass; any realm (3D or not) calls the
// non-crossing IsValid and GetPassView functions to gate entry. The wristband
// is also published as a 3D prop model (item_wristband) that gnomes wear, but
// nothing here depends on that.
//
// Rules enforced here:
//   - The pass owner is always the transaction caller, never a user argument.
//   - Validate before mutate. A failed call leaves state untouched.
//   - Expiry and delegation are computed from time.Now(), so no keeper runs.
package propforge

import (
	"chain"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1xlctt0s9japau5n4afdgzqudpx5rj8eplew93q/pass"
)

// Venue is one registered door that accepts Wristband passes.
type Venue struct {
	ID   string
	Name string
	Path string
}

var (
	passes     = make(map[string]*pass.Pass)
	passIDs    []string
	venues     = make(map[string]*Venue)
	venueIDs   []string
	nextPassID uint64 = 1
	issuerAddr address
	policy     = pass.Policy{
		DurationSeconds:      86400,
		Delegable:            true,
		MaxDelegationSeconds: 3600,
		PriceUGNOT:           0,
	}
)

func init() {
	// During MsgAddPackage the previous realm is the deployer EOA.
	// Capture it once; it is the only issuer authority this realm has.
	issuerAddr = unsafe.PreviousRealm().Address()

	// Propforge's own door (pass-gated forks) and the Commons vault.
	registerVenue(ForkVenue, "Propforge", RealmPath)
	registerVenue("vault", "The Vault", "gno.land/r/g1xlctt0s9japau5n4afdgzqudpx5rj8eplew93q/vault")
}

// ClaimDefault creates a 24-hour, all-venue pass owned by the caller.
func ClaimDefault(cur realm) (string, error) {
	return claim(cur.Previous().Address(), policy.DurationSeconds, "*")
}

// Claim creates a pass owned by the caller with the requested duration and scope.
func Claim(cur realm, durationSeconds int64, venueScope string) (string, error) {
	return claim(cur.Previous().Address(), durationSeconds, venueScope)
}

func claim(caller address, durationSeconds int64, venueScope string) (string, error) {
	if caller == address("") {
		return "", errors.New("propforge: empty caller")
	}
	if durationSeconds <= 0 {
		return "", errors.New("propforge: duration must be positive")
	}
	if !validScope(venueScope) {
		return "", errors.New("propforge: unknown venue scope")
	}

	id := formatPassID(nextPassID)
	p, err := pass.New(id, caller, time.Now().Unix(), durationSeconds, venueScope)
	if err != nil {
		return "", err
	}

	nextPassID++
	passes[id] = p
	passIDs = append(passIDs, id)

	chain.Emit(
		"PassClaimed",
		"passID", id,
		"owner", caller.String(),
		"expiresAt", strconv.FormatInt(p.ExpiresAt(), 10),
		"venueScope", venueScope,
	)
	return id, nil
}

// SeedPass creates a pass for a demo address. Issuer-only.
func SeedPass(cur realm, owner string, durationSeconds int64, venueScope string) (string, error) {
	if !isIssuer(cur.Previous().Address()) {
		return "", errors.New("propforge: not issuer")
	}
	ownerAddr := address(owner)
	if !ownerAddr.IsValid() {
		return "", errors.New("propforge: invalid owner address")
	}
	return claim(ownerAddr, durationSeconds, venueScope)
}

// Delegate starts an exclusive, time-boxed delegation of a pass. Owner-only.
func Delegate(cur realm, passID, to string, seconds int64) error {
	caller := cur.Previous().Address()
	p, err := mustGetPass(passID)
	if err != nil {
		return err
	}
	if caller != p.Owner() {
		return errors.New("propforge: not pass owner")
	}
	if !policy.Delegable {
		return errors.New("propforge: delegation is disabled")
	}
	if seconds <= 0 {
		return errors.New("propforge: delegation must be positive")
	}
	if seconds > policy.MaxDelegationSeconds {
		return errors.New("propforge: delegation exceeds policy maximum")
	}

	toAddr := address(to)
	if !toAddr.IsValid() {
		return errors.New("propforge: invalid delegate address")
	}

	now := time.Now().Unix()
	until := now + seconds
	if until > p.ExpiresAt() {
		return errors.New("propforge: delegation outlives the pass")
	}
	if err := p.Delegate(toAddr, now, until); err != nil {
		return err
	}

	chain.Emit(
		"PassDelegated",
		"passID", passID,
		"owner", p.Owner().String(),
		"delegate", toAddr.String(),
		"until", strconv.FormatInt(until, 10),
	)
	return nil
}

// Recall clears an active delegation. Owner-only.
func Recall(cur realm, passID string) error {
	caller := cur.Previous().Address()
	p, err := mustGetPass(passID)
	if err != nil {
		return err
	}
	if caller != p.Owner() {
		return errors.New("propforge: not pass owner")
	}
	if err := p.Recall(time.Now().Unix()); err != nil {
		return err
	}

	chain.Emit(
		"PassRecalled",
		"passID", passID,
		"owner", p.Owner().String(),
	)
	return nil
}

// Revoke permanently closes a pass. Owner-only and irreversible.
func Revoke(cur realm, passID string) error {
	caller := cur.Previous().Address()
	p, err := mustGetPass(passID)
	if err != nil {
		return err
	}
	if caller != p.Owner() {
		return errors.New("propforge: not pass owner")
	}
	if err := p.Revoke(); err != nil {
		return err
	}

	chain.Emit(
		"PassRevoked",
		"passID", passID,
		"owner", p.Owner().String(),
	)
	return nil
}

// RegisterVenue adds or updates a venue. Issuer-only.
func RegisterVenue(cur realm, venueID, name, path string) error {
	if !isIssuer(cur.Previous().Address()) {
		return errors.New("propforge: not issuer")
	}
	if err := validateVenue(venueID, name, path); err != nil {
		return err
	}
	registerVenue(venueID, name, path)
	chain.Emit(
		"VenueRegistered",
		"venueID", venueID,
		"name", name,
		"path", path,
	)
	return nil
}

// IsValid reports whether addr may enter venueID with passID right now.
// Non-crossing: venues and queries call this directly.
func IsValid(passID string, addr address, venueID string) bool {
	p, ok := passes[passID]
	if !ok {
		return false
	}
	return p.IsValid(addr, venueID, time.Now().Unix())
}

// GetPassView returns a value snapshot of a pass at the current block time.
// Non-crossing: venues use it for their door page and JSON contract.
func GetPassView(passID string) (pass.View, bool) {
	p, ok := passes[passID]
	if !ok {
		return pass.View{}, false
	}
	return p.ViewAt(time.Now().Unix()), true
}

// GetVenue returns a registered venue.
func GetVenue(venueID string) (Venue, bool) {
	v, ok := venues[venueID]
	if !ok {
		return Venue{}, false
	}
	return *v, true
}

// GetPolicy returns the issuer policy.
func GetPolicy() pass.Policy {
	return policy
}

// IssuerAddress returns the deployer address captured at initialization.
func IssuerAddress() address {
	return issuerAddr
}

func isIssuer(addr address) bool {
	return issuerAddr != address("") && addr == issuerAddr
}

func mustGetPass(passID string) (*pass.Pass, error) {
	p, ok := passes[passID]
	if !ok {
		return nil, errors.New("propforge: pass not found")
	}
	return p, nil
}

func formatPassID(n uint64) string {
	s := strconv.FormatUint(n, 10)
	for len(s) < 6 {
		s = "0" + s
	}
	return "wb-" + s
}

func validScope(scope string) bool {
	if scope == "*" {
		return true
	}
	_, ok := venues[scope]
	return ok
}

func registerVenue(id, name, path string) {
	if v, ok := venues[id]; ok {
		v.Name = name
		v.Path = path
		return
	}
	venues[id] = &Venue{ID: id, Name: name, Path: path}
	venueIDs = append(venueIDs, id)
}

func validateVenue(id, name, path string) error {
	if !validVenueID(id) {
		return errors.New("propforge: invalid venue ID")
	}
	if !validVenueName(name) {
		return errors.New("propforge: invalid venue name")
	}
	if !validVenuePath(path) {
		return errors.New("propforge: invalid venue path")
	}
	return nil
}

func validVenueID(id string) bool {
	if len(id) < 2 || len(id) > 32 {
		return false
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		if i == 0 {
			if c < 'a' || c > 'z' {
				return false
			}
			continue
		}
		if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' {
			continue
		}
		return false
	}
	return true
}

func validVenueName(name string) bool {
	if len(name) < 1 || len(name) > 64 {
		return false
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == ' ' || c == '-' {
			continue
		}
		return false
	}
	return true
}

func validVenuePath(path string) bool {
	const prefix = "gno.land/r/"
	if !strings.HasPrefix(path, prefix) || len(path) == len(prefix) || len(path) > 128 {
		return false
	}
	for i := 0; i < len(path); i++ {
		c := path[i]
		if c <= ' ' || c == 127 || c == '`' || c == '"' || c == '\'' {
			return false
		}
	}
	return true
}

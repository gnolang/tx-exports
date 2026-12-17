package kilnswitch_v1

import (
	"chain/runtime"
	"chain/runtime/unsafe"

	ks "gno.land/p/g1sj0rglavvfqfrg5nd4h4lhdle5vtqqp44xap5e/kilnswitch_v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const maxHistory = 15

// ToggleEvent records an immutable audit entry whenever a flag is updated or tripped.
type ToggleEvent struct {
	BlockHeight int64
	Actor       address
	Action      string // "SET" or "TRIP"
	FlagKey     string
	Enabled     bool
	RolloutPct  uint8
	Reason      string
}

// Project holds the configuration, access control, FlagSet, and recent audit log for a registered realm.
type Project struct {
	ID          string
	Name        string
	Description string
	Admin       address
	Guardians   *avl.Tree // key: address.String() -> value: bool
	Flags       *ks.FlagSet
	History     []ToggleEvent
	CreatedAt   int64
}

var (
	// projects maps projectID (string) -> *Project
	projects = avl.NewTree()
)

// RegisterProject creates a new isolated namespace owned by the caller.
func RegisterProject(cur realm, id, name, description string) {
	if id == "" || name == "" {
		panic("kilnswitch: project id and name are required")
	}
	if projects.Has(id) {
		panic(ufmt.Sprintf("kilnswitch: project %q already exists", id))
	}

	caller := unsafe.PreviousRealm().Address()
	proj := &Project{
		ID:          id,
		Name:        name,
		Description: description,
		Admin:       caller,
		Guardians:   avl.NewTree(),
		Flags:       ks.NewFlagSet(),
		History:     make([]ToggleEvent, 0, maxHistory),
		CreatedAt:   runtime.ChainHeight(),
	}
	projects.Set(id, proj)
}

// AddGuardian grants emergency pause (circuit-breaker) rights to an address.
func AddGuardian(cur realm, projectID string, guardian address) {
	proj := mustGetProject(projectID)
	requireAdmin(proj)

	if !guardian.IsValid() {
		panic("kilnswitch: invalid guardian address")
	}
	proj.Guardians.Set(guardian.String(), true)
}

// RemoveGuardian revokes emergency pause rights from an address.
func RemoveGuardian(cur realm, projectID string, guardian address) {
	proj := mustGetProject(projectID)
	requireAdmin(proj)
	proj.Guardians.Remove(guardian.String())
}

// TransferAdmin transfers full ownership of a project to a new Admin address.
func TransferAdmin(cur realm, projectID string, newAdmin address) {
	proj := mustGetProject(projectID)
	requireAdmin(proj)

	if !newAdmin.IsValid() {
		panic("kilnswitch: invalid new admin address")
	}
	proj.Admin = newAdmin
}

// SetFlag allows the Project Admin to create, enable, disable, or update rollout % for a flag.
func SetFlag(cur realm, projectID, flagKey string, enabled bool, rolloutPct uint8, reason string) {
	proj := mustGetProject(projectID)
	requireAdmin(proj)

	height := runtime.ChainHeight()
	proj.Flags.Set(flagKey, enabled, rolloutPct, reason, height)
	recordEvent(proj, ToggleEvent{
		BlockHeight: height,
		Actor:       unsafe.PreviousRealm().Address(),
		Action:      "SET",
		FlagKey:     flagKey,
		Enabled:     enabled,
		RolloutPct:  rolloutPct,
		Reason:      reason,
	})
}

// TripBreaker is an emergency circuit breaker callable by EITHER the Admin OR any Guardian.
func TripBreaker(cur realm, projectID, flagKey, reason string) {
	proj := mustGetProject(projectID)
	requireAdminOrGuardian(proj)

	if reason == "" {
		reason = "Emergency circuit breaker tripped"
	}
	height := runtime.ChainHeight()
	proj.Flags.Trip(flagKey, reason, height)
	recordEvent(proj, ToggleEvent{
		BlockHeight: height,
		Actor:       unsafe.PreviousRealm().Address(),
		Action:      "TRIP",
		FlagKey:     flagKey,
		Enabled:     false,
		RolloutPct:  0,
		Reason:      reason,
	})
}

// --- Public Cross-Realm Query API (for external dApps/realms to import) ---

// IsActive checks if a project's flag is currently enabled.
func IsActive(projectID, flagKey string) bool {
	proj, ok := getProject(projectID)
	if !ok {
		return false
	}
	return proj.Flags.IsEnabled(flagKey)
}

// IsActiveForUser checks if a user address falls inside a project's percentage rollout.
func IsActiveForUser(projectID, flagKey string, user address) bool {
	proj, ok := getProject(projectID)
	if !ok {
		return false
	}
	return proj.Flags.IsEnabledForAddress(flagKey, user)
}

// RequireActive panics (reverts) if a project's flag is paused or missing.
func RequireActive(projectID, flagKey string) {
	proj := mustGetProject(projectID)
	proj.Flags.RequireActive(flagKey)
}

// --- Internal Helpers ---

func recordEvent(proj *Project, ev ToggleEvent) {
	if len(proj.History) >= maxHistory {
		proj.History = append(proj.History[1:], ev)
		return
	}
	proj.History = append(proj.History, ev)
}

func getProject(id string) (*Project, bool) {
	val := projects.Get(id)
	if val == nil {
		return nil, false
	}
	return val.(*Project), true
}

func mustGetProject(id string) *Project {
	proj, ok := getProject(id)
	if !ok {
		panic(ufmt.Sprintf("kilnswitch: project %q not found", id))
	}
	return proj
}

func requireAdmin(proj *Project) {
	caller := unsafe.PreviousRealm().Address()
	if caller != proj.Admin {
		panic("kilnswitch: caller is not project admin")
	}
}

func requireAdminOrGuardian(proj *Project) {
	caller := unsafe.PreviousRealm().Address()
	if caller == proj.Admin {
		return
	}
	if proj.Guardians.Has(caller.String()) {
		return
	}
	panic("kilnswitch: caller is neither admin nor guardian")
}

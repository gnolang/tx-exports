// Package storage_registry provides canonical module discovery for AstroLend's
// modular 4-Layer Gno Storage Suite, allowing independent upgrades of policies,
// adapters, grants, showcases, and future Fixed Bonds with zero core redeploy.
package storage_registry

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-astro000/astrolend_beta/types"
)

const (
	DefaultFallbackAdminPath = "gno.land/r/nym-astro000/astrolend_beta/governance"
	DefaultTimelockSec       = int64(86_400)
	MaxRealmPathLen          = 128
)

type pendingRegistryUpdate struct {
	VaultPath         string
	BountyPolicyPath  string
	StGnotAdapterPath string
	GrantsPath        string
	BondsPath         string
	ShowcasePath      string
	LegacyPoolPath    string
	ValidAt           int64
	Pending           bool
}

var (
	selfAddr     address
	admin        address
	pendingAdmin address

	activeVault         string
	activeBountyPolicy  string
	activeStGnotAdapter string
	activeGrants        string
	activeBonds         string // Reserved slot for upcoming Fixed-Term Storage Bonds
	activeShowcase      string
	activeLegacyPool    string

	version       uint64 = 1
	sealed        bool
	timelockSec   int64 = DefaultTimelockSec
	pendingUpdate pendingRegistryUpdate
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = chain.PackageAddress(DefaultFallbackAdminPath)
	}
	admin = deployer
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func rejectUnexpectedSend(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic(types.ErrInvalidAmount)
	}
}

func validateRealmPath(p string, allowEmpty bool) {
	if p == "" {
		if allowEmpty {
			return
		}
		panic(types.ErrInvalidConfig)
	}
	if !strings.HasPrefix(p, "gno.land/r/") || len(p) > MaxRealmPathLen {
		panic(types.ErrInvalidConfig)
	}
	for i := 0; i < len(p); i++ {
		c := p[i]
		if c <= 0x20 || c >= 0x7f || c == '"' || c == '\\' {
			panic(types.ErrInvalidConfig)
		}
	}
}

func Admin() address               { return admin }
func PendingAdmin() address        { return pendingAdmin }
func Address() address             { return selfAddr }
func ActiveVault() string          { return activeVault }
func ActiveBountyPolicy() string   { return activeBountyPolicy }
func ActiveStGnotAdapter() string  { return activeStGnotAdapter }
func ActiveGrants() string         { return activeGrants }
func ActiveBonds() string          { return activeBonds }
func ActiveShowcase() string       { return activeShowcase }
func ActiveLegacyPool() string     { return activeLegacyPool }
func Version() uint64              { return version }

func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !newAdmin.IsValid() || newAdmin == admin || newAdmin == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = newAdmin
	chain.Emit("StorageRegistryAdminProposed", "candidate", newAdmin.String())
}

func AcceptAdmin(cur realm) {
	rejectUnexpectedSend(cur)
	if cur.Previous().Address() != pendingAdmin || !pendingAdmin.IsValid() {
		panic(types.ErrUnauthorized)
	}
	admin = pendingAdmin
	pendingAdmin = ""
	chain.Emit("StorageRegistryAdminAccepted", "admin", admin.String())
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	pendingAdmin = ""
}

func applyModules(
	vaultPath, bountyPolicyPath, stGnotAdapterPath, grantsPath, bondsPath, showcasePath, legacyPoolPath string,
) {
	activeVault = vaultPath
	activeBountyPolicy = bountyPolicyPath
	activeStGnotAdapter = stGnotAdapterPath
	activeGrants = grantsPath
	activeBonds = bondsPath
	activeShowcase = showcasePath
	activeLegacyPool = legacyPoolPath
	version++
	sealed = true

	chain.Emit(
		"StorageRegistryUpdated",
		"version", strconv.FormatUint(version, 10),
		"vault", activeVault,
		"bounty", activeBountyPolicy,
		"grants", activeGrants,
		"bonds", activeBonds,
	)
}

func SetModules(
	cur realm,
	vaultPath string,
	bountyPolicyPath string,
	stGnotAdapterPath string,
	grantsPath string,
	bondsPath string,
	showcasePath string,
	legacyPoolPath string,
) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if sealed {
		panic(types.ErrTimelockNotElapsed)
	}
	validateRealmPath(vaultPath, false)
	validateRealmPath(bountyPolicyPath, false)
	validateRealmPath(stGnotAdapterPath, false)
	validateRealmPath(grantsPath, false)
	validateRealmPath(bondsPath, true)
	validateRealmPath(showcasePath, false)
	validateRealmPath(legacyPoolPath, true)
	applyModules(vaultPath, bountyPolicyPath, stGnotAdapterPath, grantsPath, bondsPath, showcasePath, legacyPoolPath)
}

func ProposeModules(
	cur realm,
	vaultPath, bountyPolicyPath, stGnotAdapterPath, grantsPath, bondsPath, showcasePath, legacyPoolPath string,
) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	validateRealmPath(vaultPath, false)
	validateRealmPath(bountyPolicyPath, false)
	validateRealmPath(stGnotAdapterPath, false)
	validateRealmPath(grantsPath, false)
	validateRealmPath(bondsPath, true)
	validateRealmPath(showcasePath, false)
	validateRealmPath(legacyPoolPath, true)
	validAt := time.Now().Unix() + timelockSec
	pendingUpdate = pendingRegistryUpdate{
		VaultPath:         vaultPath,
		BountyPolicyPath:  bountyPolicyPath,
		StGnotAdapterPath: stGnotAdapterPath,
		GrantsPath:        grantsPath,
		BondsPath:         bondsPath,
		ShowcasePath:      showcasePath,
		LegacyPoolPath:    legacyPoolPath,
		ValidAt:           validAt,
		Pending:           true,
	}
	chain.Emit("StorageRegistryModulesProposed", "valid_at", strconv.FormatInt(validAt, 10))
}

func AcceptModules(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !pendingUpdate.Pending {
		panic(types.ErrNoPendingChange)
	}
	if time.Now().Unix() < pendingUpdate.ValidAt {
		panic(types.ErrTimelockNotElapsed)
	}
	u := pendingUpdate
	pendingUpdate = pendingRegistryUpdate{}
	applyModules(u.VaultPath, u.BountyPolicyPath, u.StGnotAdapterPath, u.GrantsPath, u.BondsPath, u.ShowcasePath, u.LegacyPoolPath)
}

func CancelPendingModules(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	pendingUpdate = pendingRegistryUpdate{}
}

func SetActiveVault(cur realm, path string) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if sealed {
		panic(types.ErrTimelockNotElapsed)
	}
	validateRealmPath(path, false)
	activeVault = path
	version++
	chain.Emit("StorageRegistrySlotUpdated", "slot", "vault", "path", path)
}

func SetActiveBountyPolicy(cur realm, path string) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if sealed {
		panic(types.ErrTimelockNotElapsed)
	}
	validateRealmPath(path, false)
	activeBountyPolicy = path
	version++
	chain.Emit("StorageRegistrySlotUpdated", "slot", "bounty_policy", "path", path)
}

func SetActiveStGnotAdapter(cur realm, path string) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if sealed {
		panic(types.ErrTimelockNotElapsed)
	}
	validateRealmPath(path, false)
	activeStGnotAdapter = path
	version++
	chain.Emit("StorageRegistrySlotUpdated", "slot", "stgnot_adapter", "path", path)
}

func SetActiveGrants(cur realm, path string) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if sealed {
		panic(types.ErrTimelockNotElapsed)
	}
	validateRealmPath(path, false)
	activeGrants = path
	version++
	chain.Emit("StorageRegistrySlotUpdated", "slot", "grants", "path", path)
}

func SetActiveBonds(cur realm, path string) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if sealed {
		panic(types.ErrTimelockNotElapsed)
	}
	validateRealmPath(path, true)
	activeBonds = path
	version++
	chain.Emit("StorageRegistrySlotUpdated", "slot", "bonds", "path", path)
}

func SetActiveShowcase(cur realm, path string) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if sealed {
		panic(types.ErrTimelockNotElapsed)
	}
	validateRealmPath(path, false)
	activeShowcase = path
	version++
	chain.Emit("StorageRegistrySlotUpdated", "slot", "showcase", "path", path)
}

func SetActiveLegacyPool(cur realm, path string) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if sealed {
		panic(types.ErrTimelockNotElapsed)
	}
	validateRealmPath(path, true)
	activeLegacyPool = path
	version++
	chain.Emit("StorageRegistrySlotUpdated", "slot", "legacy_pool", "path", path)
}

func ExportStorageRegistryJSON() string {
	return `{"version":` + strconv.FormatUint(version, 10) +
		`,"admin":` + strconv.Quote(admin.String()) +
		`,"active_vault":` + strconv.Quote(activeVault) +
		`,"active_bounty_policy":` + strconv.Quote(activeBountyPolicy) +
		`,"active_stgnot_adapter":` + strconv.Quote(activeStGnotAdapter) +
		`,"active_grants":` + strconv.Quote(activeGrants) +
		`,"active_bonds":` + strconv.Quote(activeBonds) +
		`,"active_showcase":` + strconv.Quote(activeShowcase) +
		`,"active_legacy_pool":` + strconv.Quote(activeLegacyPool) + `}`
}

func Render(path string) string {
	_ = path
	return "# AstroLend Storage Module Registry (`storage_registry`)\n\n" +
		"- Version: `" + strconv.FormatUint(version, 10) + "`\n" +
		"- Vault: `" + activeVault + "`\n" +
		"- Bounty Policy: `" + activeBountyPolicy + "`\n" +
		"- stGNOT Adapter: `" + activeStGnotAdapter + "`\n" +
		"- Grants Paymaster: `" + activeGrants + "`\n" +
		"- Fixed Bonds (Reserved): `" + activeBonds + "`\n" +
		"- Showcase: `" + activeShowcase + "`\n" +
		"- Legacy Pool: `" + activeLegacyPool + "`\n"
}

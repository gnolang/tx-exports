// Package storage_registry provides canonical module discovery for AstroLend's
// modular 4-Layer Gno Storage Suite, allowing independent upgrades of policies,
// adapters, grants, showcases, and future Fixed Bonds with zero core redeploy.
package storage_registry

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/types"
)

const DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")

var (
	admin        address
	pendingAdmin address

	activeVault         string
	activeBountyPolicy  string
	activeStGnotAdapter string
	activeGrants        string
	activeBonds         string // Reserved slot for upcoming Fixed-Term Storage Bonds
	activeShowcase      string
	activeLegacyPool    string

	version uint64 = 1
)

func init(cur realm) {
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func validateRealmPath(p string, allowEmpty bool) {
	if p == "" {
		if allowEmpty {
			return
		}
		panic(types.ErrInvalidConfig)
	}
	if !strings.HasPrefix(p, "gno.land/r/") {
		panic(types.ErrInvalidConfig)
	}
}

func Admin() address               { return admin }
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
	if !newAdmin.IsValid() || newAdmin == admin {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = newAdmin
}

func AcceptAdmin(cur realm) {
	if cur.Previous().Address() != pendingAdmin || !pendingAdmin.IsValid() {
		panic(types.ErrUnauthorized)
	}
	admin = pendingAdmin
	pendingAdmin = ""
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
	validateRealmPath(vaultPath, false)
	validateRealmPath(bountyPolicyPath, false)
	validateRealmPath(stGnotAdapterPath, false)
	validateRealmPath(grantsPath, false)
	validateRealmPath(bondsPath, true)
	validateRealmPath(showcasePath, false)
	validateRealmPath(legacyPoolPath, true)

	activeVault = vaultPath
	activeBountyPolicy = bountyPolicyPath
	activeStGnotAdapter = stGnotAdapterPath
	activeGrants = grantsPath
	activeBonds = bondsPath
	activeShowcase = showcasePath
	activeLegacyPool = legacyPoolPath
	version++

	chain.Emit(
		"StorageRegistryUpdated",
		"version", strconv.FormatUint(version, 10),
		"vault", activeVault,
		"bounty", activeBountyPolicy,
		"grants", activeGrants,
	)
}

func SetActiveVault(cur realm, path string) {
	assertAdmin(cur)
	validateRealmPath(path, false)
	activeVault = path
	version++
}

func SetActiveBountyPolicy(cur realm, path string) {
	assertAdmin(cur)
	validateRealmPath(path, false)
	activeBountyPolicy = path
	version++
}

func SetActiveStGnotAdapter(cur realm, path string) {
	assertAdmin(cur)
	validateRealmPath(path, false)
	activeStGnotAdapter = path
	version++
}

func SetActiveGrants(cur realm, path string) {
	assertAdmin(cur)
	validateRealmPath(path, false)
	activeGrants = path
	version++
}

func SetActiveBonds(cur realm, path string) {
	assertAdmin(cur)
	validateRealmPath(path, true)
	activeBonds = path
	version++
}

func SetActiveShowcase(cur realm, path string) {
	assertAdmin(cur)
	validateRealmPath(path, false)
	activeShowcase = path
	version++
}

func SetActiveLegacyPool(cur realm, path string) {
	assertAdmin(cur)
	validateRealmPath(path, true)
	activeLegacyPool = path
	version++
}

func ExportStorageRegistryJSON() string {
	return `{"version":` + strconv.FormatUint(version, 10) +
		`,"admin":"` + admin.String() + `"` +
		`,"active_vault":"` + activeVault + `"` +
		`,"active_bounty_policy":"` + activeBountyPolicy + `"` +
		`,"active_stgnot_adapter":"` + activeStGnotAdapter + `"` +
		`,"active_grants":"` + activeGrants + `"` +
		`,"active_bonds":"` + activeBonds + `"` +
		`,"active_showcase":"` + activeShowcase + `"` +
		`,"active_legacy_pool":"` + activeLegacyPool + `"}`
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

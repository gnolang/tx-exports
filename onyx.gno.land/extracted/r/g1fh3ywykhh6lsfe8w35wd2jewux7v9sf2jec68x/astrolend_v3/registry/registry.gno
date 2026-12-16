// Package registry tracks active AstroLend realm paths (core, vault, adapters)
// and verified market listings for frontends, SDKs, and external integrators.
package registry

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/types"
	"gno.land/p/nt/avl/v0"
)

const DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")

type MarketListing struct {
	MarketID    string
	Label       string
	CorePath    string
	VaultPath   string
	Verified    bool
	RiskTier    string
}

var (
	selfAddr        address
	admin           address
	pendingAdmin    address
	activeCorePath  string
	activeVaultPath string
	listings        avl.Tree // marketID -> *MarketListing
	listingOrder    []string
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	activeCorePath = "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/core_v1"
	activeVaultPath = "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/vault_v2"
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func Admin() address           { return admin }
func PendingAdmin() address    { return pendingAdmin }
func ActiveCorePath() string   { return activeCorePath }
func ActiveVaultPath() string  { return activeVaultPath }

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() || candidate == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = candidate
	chain.Emit("RegistryAdminProposed", "admin", admin.String(), "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
	if !pendingAdmin.IsValid() || cur.Previous().Address() != pendingAdmin {
		panic(types.ErrUnauthorized)
	}
	old := admin
	admin = pendingAdmin
	pendingAdmin = address("")
	chain.Emit("RegistryAdminAccepted", "old", old.String(), "new", admin.String())
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = address("")
}

func SetActiveCore(cur realm, pkgPath string) {
	assertAdmin(cur)
	if pkgPath == "" {
		panic(types.ErrInvalidConfig)
	}
	activeCorePath = pkgPath
	chain.Emit("ActiveCoreUpdated", "core_path", pkgPath)
}

func SetActiveVault(cur realm, pkgPath string) {
	assertAdmin(cur)
	if pkgPath == "" {
		panic(types.ErrInvalidConfig)
	}
	activeVaultPath = pkgPath
	chain.Emit("ActiveVaultUpdated", "vault_path", pkgPath)
}

func RegisterMarket(cur realm, marketID, label, corePath, vaultPath, riskTier string, verified bool) {
	assertAdmin(cur)
	if marketID == "" || corePath == "" {
		panic(types.ErrInvalidConfig)
	}
	if !listings.Has(marketID) {
		listingOrder = append(listingOrder, marketID)
	}
	listings.Set(marketID, &MarketListing{
		MarketID:  marketID,
		Label:     label,
		CorePath:  corePath,
		VaultPath: vaultPath,
		Verified:  verified,
		RiskTier:  riskTier,
	})
	chain.Emit("MarketListed", "market_id", marketID, "label", label, "verified", strconv.FormatBool(verified))
}

func ExportRegistryJSON() string {
	var b strings.Builder
	b.WriteString(`{"active_core":` + strconv.Quote(activeCorePath) + `,"active_vault":` + strconv.Quote(activeVaultPath) + `,"markets":[`)
	for i, id := range listingOrder {
		if i > 0 {
			b.WriteByte(',')
		}
		m := listings.Get(id).(*MarketListing)
		b.WriteString(`{"market_id":` + strconv.Quote(m.MarketID) +
			`,"label":` + strconv.Quote(m.Label) +
			`,"core_path":` + strconv.Quote(m.CorePath) +
			`,"vault_path":` + strconv.Quote(m.VaultPath) +
			`,"risk_tier":` + strconv.Quote(m.RiskTier) +
			`,"verified":` + strconv.FormatBool(m.Verified) + `}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# AstroLend Protocol Registry\n\n")
	b.WriteString("- Active Core: `" + activeCorePath + "`\n")
	b.WriteString("- Active Vault: `" + activeVaultPath + "`\n\n")
	b.WriteString("| MarketID | Label | Tier | Verified |\n|---|---|---|---|\n")
	for _, id := range listingOrder {
		m := listings.Get(id).(*MarketListing)
		b.WriteString("| `" + m.MarketID + "` | " + m.Label + " | " + m.RiskTier + " | " + strconv.FormatBool(m.Verified) + " |\n")
	}
	return b.String()
}

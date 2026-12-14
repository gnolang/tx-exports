// Package registry tracks active AstroLend realm paths (core, vault, adapters)
// and verified market listings for frontends, SDKs, and external integrators.
package registry

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v1/types"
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
	admin           address
	activeCorePath  string
	activeVaultPath string
	listings        avl.Tree // marketID -> *MarketListing
	listingOrder    []string
)

func init(cur realm) {
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	activeCorePath = "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v1/core_v1"
	activeVaultPath = "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v1/vault_v1"
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func Admin() address           { return admin }
func ActiveCorePath() string   { return activeCorePath }
func ActiveVaultPath() string  { return activeVaultPath }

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
	b.WriteString(`{"active_core":"` + activeCorePath + `","active_vault":"` + activeVaultPath + `","markets":[`)
	for i, id := range listingOrder {
		if i > 0 {
			b.WriteByte(',')
		}
		m := listings.Get(id).(*MarketListing)
		b.WriteString(`{"market_id":"` + m.MarketID +
			`","label":"` + m.Label +
			`","core_path":"` + m.CorePath +
			`","vault_path":"` + m.VaultPath +
			`","risk_tier":"` + m.RiskTier +
			`","verified":` + strconv.FormatBool(m.Verified) + `}`)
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

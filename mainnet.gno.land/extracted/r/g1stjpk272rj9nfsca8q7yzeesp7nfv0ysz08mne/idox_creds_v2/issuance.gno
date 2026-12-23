package idox_creds_v2

import (
	"chain/runtime"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

type IssuerGrant struct {
	AllowedRoles []string
	Jurisdiction string
	MaxMints     uint64
	MintedCount  uint64
	ExpiresBlock int64
	Active       bool
}

var (
	governanceRealm   address
	requireGovSignOff bool
	delegatedIssuers  *avl.Tree // addr.String() -> *IssuerGrant
	approvedGovProps  *avl.Tree // propKey -> bool
)

func initIssuance() {
	if delegatedIssuers == nil {
		delegatedIssuers = avl.NewTree()
	}
	if approvedGovProps == nil {
		approvedGovProps = avl.NewTree()
	}
}

// SetGovernanceConfig binds the DAO realm (e.g. gno.land/r/g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne/dao_station_v2)
// and toggles whether high-privilege mints/grants require governance approval.
func SetGovernanceConfig(cur realm, govRealm address, requireSignOff bool) {
	initIssuance()
	caller := cur.Previous().Address()
	if caller != adminAddr && (governanceRealm == "" || caller != governanceRealm) {
		panic("unauthorized: only root admin or governance realm")
	}
	governanceRealm = govRealm
	requireGovSignOff = requireSignOff
}

// ApproveGovernanceIssuance is called by governanceRealm (or recorded when a
// dao_station proposal passes) to authorize a specific mint/grant action key.
func ApproveGovernanceIssuance(cur realm, actionKey string) {
	initIssuance()
	caller := cur.Previous().Address()
	if governanceRealm == "" || caller != governanceRealm {
		panic("unauthorized: caller is not configured governanceRealm")
	}
	approvedGovProps.Set(actionKey, true)
}

// GrantIssuerRights delegates scoped credential issuance to an admin, org, or underwriter.
func GrantIssuerRights(
	cur realm,
	issuer address,
	allowedRolesCSV string,
	jurisdiction string,
	maxMints uint64,
	validBlocks int64,
	govActionKey string,
) {
	initIssuance()
	caller := cur.Previous().Address()
	if caller != adminAddr && (governanceRealm == "" || caller != governanceRealm) {
		panic("unauthorized: only root admin or governance")
	}
	if requireGovSignOff && caller != governanceRealm {
		if !consumeGovApproval(govActionKey) {
			panic("governance sign-off required for GrantIssuerRights")
		}
	}

	var roles []string
	for _, r := range strings.Split(allowedRolesCSV, ",") {
		if trimmed := strings.TrimSpace(r); trimmed != "" {
			roles = append(roles, trimmed)
		}
	}

	var expires int64
	if validBlocks > 0 {
		expires = runtime.ChainHeight() + validBlocks
	}

	delegatedIssuers.Set(issuer.String(), &IssuerGrant{
		AllowedRoles: roles,
		Jurisdiction: jurisdiction,
		MaxMints:     maxMints,
		ExpiresBlock: expires,
		Active:       true,
	})
}

func RevokeIssuerRights(cur realm, issuer address) {
	initIssuance()
	caller := cur.Previous().Address()
	if caller != adminAddr && (governanceRealm == "" || caller != governanceRealm) {
		panic("unauthorized: only root admin or governance")
	}
	v := delegatedIssuers.Get(issuer.String())
	if v == nil {
		panic("issuer grant not found")
	}
	v.(*IssuerGrant).Active = false
}

func consumeGovApproval(actionKey string) bool {
	if actionKey == "" || approvedGovProps == nil {
		return false
	}
	if !approvedGovProps.Has(actionKey) {
		return false
	}
	approvedGovProps.Remove(actionKey)
	return true
}

// authorizeMint checks Phase 1 (adminAddr), Phase 2 (delegated IssuerGrant),
// and Phase 3 (governanceRealm sign-off) before mintInternal creates a badge.
func authorizeMint(caller address, role, jurisdiction string) {
	initIssuance()

	// Root admin or governanceRealm always has authority (unless gov sign-off is enforced for admin)
	if caller == governanceRealm && governanceRealm != "" {
		return
	}
	if caller == adminAddr {
		if requireGovSignOff && (role == "auditor" || role == "underwriter" || role == "ISSUER_ADMIN") {
			panic("governance sign-off required to mint privileged role: " + role)
		}
		return
	}

	v := delegatedIssuers.Get(caller.String())
	if v == nil {
		panic("unauthorized: only admin or active delegated issuer can mint credentials")
	}
	g := v.(*IssuerGrant)
	if !g.Active {
		panic("unauthorized: issuer grant revoked")
	}
	if g.ExpiresBlock > 0 && runtime.ChainHeight() > g.ExpiresBlock {
		panic("unauthorized: issuer grant expired")
	}
	if g.MaxMints > 0 && g.MintedCount >= g.MaxMints {
		panic("unauthorized: issuer mint quota exhausted")
	}
	if g.Jurisdiction != "" && g.Jurisdiction != "*" && g.Jurisdiction != jurisdiction {
		panic("unauthorized: issuer not scoped for jurisdiction " + jurisdiction)
	}
	if len(g.AllowedRoles) > 0 {
		allowed := false
		for _, r := range g.AllowedRoles {
			if r == role {
				allowed = true
				break
			}
		}
		if !allowed {
			panic("unauthorized: issuer not scoped for role " + role)
		}
	}

	g.MintedCount++
}

func RenderIssuanceStatus() string {
	initIssuance()
	govStr := "none"
	if governanceRealm != "" {
		govStr = governanceRealm.String()
	}
	return ufmt.Sprintf("RootAdmin: `%s` | GovernanceRealm: `%s` | RequireGovSignOff: %v | DelegatedIssuers: %d",
		adminAddr.String(), govStr, requireGovSignOff, delegatedIssuers.Size())
}

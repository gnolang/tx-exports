package idox_creds_v2

import (
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	RoleContractor  = "contractor"
	RoleOperator    = "operator"
	RoleInspector   = "inspector"
	RoleAuditor     = "auditor"
	RoleUnderwriter = "underwriter"
	RoleSupplier    = "supplier"
	RoleCarrier     = "carrier"
	RoleBorrower    = "borrower"

	DomainUniversal    = "universal"
	DomainConstruction = "construction"
	DomainEquipment    = "equipment_fleet"
	DomainCleanEnergy  = "clean_energy"
	DomainTradeFinance = "trade_finance"
	DomainCommercial   = "commercial_credit"
)

type Credential struct {
	TokenID            uint64
	Owner              address
	Domain             string
	Role               string
	CredType           string
	Jurisdiction       string
	Issuer             address
	IssuedBlock        int64
	ExpiresBlock       int64
	Revoked            bool
	RevokeReason       string
	DossierHash        string
	X402Slug           string
	BioAttestationHash string
}

var (
	adminAddr   address
	tokenSeq    seqid.ID
	credentials *avl.Tree // seqid string -> *Credential
	byOwner     *avl.Tree // ownerAddr -> *avl.Tree (tokenID string -> bool)
)

func init(cur realm) {
	adminAddr = cur.Previous().Address()
	if adminAddr == "" {
		adminAddr = cur.Address()
	}
	credentials = avl.NewTree()
	byOwner = avl.NewTree()
}

func getCredential(tokenID uint64) *Credential {
	raw := credentials.Get(seqid.ID(tokenID).String())
	if raw == nil {
		panic("credential not found")
	}
	return raw.(*Credential)
}

func isActive(c *Credential) bool {
	if c.Revoked {
		return false
	}
	if c.ExpiresBlock > 0 && runtime.ChainHeight() > c.ExpiresBlock {
		return false
	}
	return true
}

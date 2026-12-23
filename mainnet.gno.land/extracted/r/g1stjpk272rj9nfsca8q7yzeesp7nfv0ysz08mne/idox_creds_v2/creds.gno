package idox_creds_v2

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

func isAllowedRole(role string) bool {
	switch role {
	case RoleContractor, RoleOperator, RoleInspector, RoleAuditor,
		RoleUnderwriter, RoleSupplier, RoleCarrier, RoleBorrower:
		return true
	default:
		return false
	}
}

// MintCredential preserves the v2 signature (defaults Domain to DomainConstruction for contractor/inspector, or DomainUniversal otherwise).
func MintCredential(
	cur realm,
	owner address,
	role string,
	credType string,
	jurisdiction string,
	validBlocks int64,
	dossierHash string,
	x402Slug string,
	bioAttestationHash string,
) uint64 {
	domain := DomainUniversal
	if role == RoleContractor || role == RoleInspector {
		domain = DomainConstruction
	}
	return mintInternal(cur, owner, domain, role, credType, jurisdiction, validBlocks, dossierHash, x402Slug, bioAttestationHash)
}

// MintDomainCredential issues a Soulbound credential scoped to any loan/credit vertical.
func MintDomainCredential(
	cur realm,
	owner address,
	domain string,
	role string,
	credType string,
	jurisdiction string,
	validBlocks int64,
	dossierHash string,
	x402Slug string,
	bioAttestationHash string,
) uint64 {
	if domain == "" {
		domain = DomainUniversal
	}
	return mintInternal(cur, owner, domain, role, credType, jurisdiction, validBlocks, dossierHash, x402Slug, bioAttestationHash)
}

func mintInternal(
	cur realm,
	owner address,
	domain string,
	role string,
	credType string,
	jurisdiction string,
	validBlocks int64,
	dossierHash string,
	x402Slug string,
	bioAttestationHash string,
) uint64 {
	caller := cur.Previous().Address()
	authorizeMint(caller, role, jurisdiction)
	if !IsRoleAccepted(role) {
		panic("invalid role: must be contractor, operator, inspector, auditor, underwriter, supplier, carrier, or borrower")
	}
	if credType == "" {
		panic("credType cannot be empty")
	}

	now := runtime.ChainHeight()
	var expires int64
	if validBlocks > 0 {
		expires = now + validBlocks
	}

	id := tokenSeq.Next()
	c := &Credential{
		TokenID:            uint64(id),
		Owner:              owner,
		Domain:             domain,
		Role:               role,
		CredType:           credType,
		Jurisdiction:       jurisdiction,
		Issuer:             caller,
		IssuedBlock:        now,
		ExpiresBlock:       expires,
		DossierHash:        dossierHash,
		X402Slug:           x402Slug,
		BioAttestationHash: bioAttestationHash,
	}

	key := id.String()
	credentials.Set(key, c)

	ownerKey := owner.String()
	var ownerSet *avl.Tree
	if raw := byOwner.Get(ownerKey); raw != nil {
		ownerSet = raw.(*avl.Tree)
	} else {
		ownerSet = avl.NewTree()
		byOwner.Set(ownerKey, ownerSet)
	}
	ownerSet.Set(key, true)

	chain.Emit(
		"credential_minted",
		"token_id", strconv.FormatUint(c.TokenID, 10),
		"owner", ownerKey,
		"domain", domain,
		"role", role,
		"cred_type", credType,
		"jurisdiction", jurisdiction,
	)
	return c.TokenID
}

func RenewCredential(cur realm, tokenID uint64, extraBlocks int64, newDossierHash string) {
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: only admin can renew credentials")
	}
	if extraBlocks <= 0 {
		panic("extraBlocks must be positive")
	}
	c := getCredential(tokenID)
	if c.Revoked {
		panic("cannot renew revoked credential")
	}

	base := runtime.ChainHeight()
	if c.ExpiresBlock > base {
		base = c.ExpiresBlock
	}
	c.ExpiresBlock = base + extraBlocks
	if newDossierHash != "" {
		c.DossierHash = newDossierHash
	}

	chain.Emit(
		"credential_renewed",
		"token_id", strconv.FormatUint(tokenID, 10),
		"expires_block", strconv.FormatInt(c.ExpiresBlock, 10),
	)
}

func RevokeCredential(cur realm, tokenID uint64, reason string) {
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: only admin can revoke credentials")
	}
	c := getCredential(tokenID)
	c.Revoked = true
	c.RevokeReason = reason

	chain.Emit(
		"credential_revoked",
		"token_id", strconv.FormatUint(tokenID, 10),
		"reason", reason,
	)
}

func TransferFrom(cur realm, from, to address, tokenID uint64) {
	panic("soulbound: credentials are non-transferable")
}

func SafeTransferFrom(cur realm, from, to address, tokenID uint64) {
	panic("soulbound: credentials are non-transferable")
}

func OwnerOf(tokenID uint64) address {
	return getCredential(tokenID).Owner
}

func HasActiveCredential(owner address, credType string, jurisdiction string) bool {
	return hasActiveRoleCredential(owner, "", "", credType, jurisdiction)
}

func HasActiveDomainCredential(owner address, domain string, credType string, jurisdiction string) bool {
	return hasActiveRoleCredential(owner, domain, "", credType, jurisdiction)
}

func IsActiveInspector(owner address, credType string, jurisdiction string) bool {
	return hasActiveRoleCredential(owner, "", RoleInspector, credType, jurisdiction)
}

func IsActiveVerifier(owner address, credType string, jurisdiction string) bool {
	if hasActiveRoleCredential(owner, "", RoleInspector, credType, jurisdiction) {
		return true
	}
	return hasActiveRoleCredential(owner, "", RoleAuditor, credType, jurisdiction)
}

func hasActiveRoleCredential(owner address, requiredDomain string, requiredRole string, credType string, jurisdiction string) bool {
	rawSet := byOwner.Get(owner.String())
	if rawSet == nil {
		return false
	}
	ownerSet := rawSet.(*avl.Tree)
	found := false
	ownerSet.Iterate("", "", func(key string, _ any) bool {
		rawCred := credentials.Get(key)
		if rawCred == nil {
			return false
		}
		c := rawCred.(*Credential)
		if requiredDomain != "" && c.Domain != requiredDomain && c.Domain != DomainUniversal {
			return false
		}
		if requiredRole != "" && c.Role != requiredRole {
			return false
		}
		if c.CredType != credType {
			return false
		}
		if jurisdiction != "" && c.Jurisdiction != jurisdiction {
			return false
		}
		if isActive(c) {
			found = true
			return true
		}
		return false
	})
	return found
}

func Render(path string) string {
	if path == "json/directory" {
		return RenderDirectoryJSON()
	}
	if path == "json/issuance" {
		return RenderIssuanceStatus()
	}
	if path == "json/admin" {
		return RenderAdminJSON()
	}
	out := "# Idox Soulbound Credential Registry (Multi-Vertical)\n\n"
	if credentials.Size() == 0 {
		return out + "_No credentials minted yet._\n"
	}
	out += "| Token | Owner | Domain | Role | Type | Jurisdiction | Status | Expires |\n"
	out += "| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n"
	credentials.Iterate("", "", func(key string, value any) bool {
		c := value.(*Credential)
		status := "ACTIVE"
		if c.Revoked {
			status = "REVOKED"
		} else if !isActive(c) {
			status = "EXPIRED"
		}
		out += ufmt.Sprintf("| #%d | `%s` | `%s` | %s | `%s` | `%s` | **%s** | %d |\n",
			c.TokenID, c.Owner.String(), c.Domain, c.Role, c.CredType, c.Jurisdiction, status, c.ExpiresBlock)
		return false
	})
	return out
}

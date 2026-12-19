package dao_station_v2

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

type DAOEarmark struct {
	DAOSlug           string
	MultisigRealm     address
	MultisigID        uint64
	MultisigThreshold uint64
	FounderBadgeType  string
	SignerBadgeType   string
	Signers           []address
	ActiveBadges      *avl.Tree // address.String() -> bool
}

var daoEarmarks *avl.Tree // slug -> *DAOEarmark

func ensureEarmarks() {
	if daoEarmarks == nil {
		daoEarmarks = avl.NewTree()
	}
}

// BindDAOMultisigAndBadges links an M-of-N multisig wallet to a launched DAO and
// earmarks the founder and initial signers with deterministic Soulbound badge types.
func BindDAOMultisigAndBadges(
	cur realm,
	slug string,
	multisigRealm address,
	multisigID uint64,
	threshold uint64,
	signersCSV string,
) {
	ensureEarmarks()
	spec := getDAOBySlug(slug)
	if spec.ClawedBack {
		panic("dao is clawed back")
	}
	caller := cur.Previous().Address()
	if caller != spec.Founder && (spec.Gov.GovernanceRealm == "" || caller != spec.Gov.GovernanceRealm) {
		panic("unauthorized: only founder or governance can bind multisig and badges")
	}
	if multisigRealm == "" || multisigID == 0 {
		panic("multisigRealm and multisigID are required")
	}

	badges := avl.NewTree()
	var signers []address
	for _, raw := range strings.Split(signersCSV, ",") {
		s := strings.TrimSpace(raw)
		if s == "" || badges.Has(s) {
			continue
		}
		a := address(s)
		badges.Set(a.String(), true)
		signers = append(signers, a)
	}
	if len(signers) == 0 || threshold == 0 || threshold > uint64(len(signers)) {
		panic("invalid signers or multisig threshold")
	}
	// Ensure founder is always earmarked as well
	badges.Set(spec.Founder.String(), true)

	founderBadge := "DAO_FOUNDER:" + slug
	signerBadge := "DAO_SIGNER:" + slug

	daoEarmarks.Set(slug, &DAOEarmark{
		DAOSlug:           slug,
		MultisigRealm:     multisigRealm,
		MultisigID:        multisigID,
		MultisigThreshold: threshold,
		FounderBadgeType:  founderBadge,
		SignerBadgeType:   signerBadge,
		Signers:           signers,
		ActiveBadges:      badges,
	})

	chain.Emit(
		"dao_wallet_earmarked",
		"slug", slug,
		"multisig_id", strconv.FormatUint(multisigID, 10),
		"founder_badge", founderBadge,
		"signer_badge", signerBadge,
	)
}

// RevokeEarmarkedSigner strips a signer's DAO badge earmark immediately on-chain.
func RevokeEarmarkedSigner(cur realm, slug string, signer address, reason string) {
	ensureEarmarks()
	spec := getDAOBySlug(slug)
	caller := cur.Previous().Address()
	allowed := caller == spec.Founder ||
		(spec.Gov.GovernanceRealm != "" && caller == spec.Gov.GovernanceRealm) ||
		(spec.Gov.IdoxProtocolGovRealm != "" && caller == spec.Gov.IdoxProtocolGovRealm) ||
		(spec.Gov.GnolandGovRealm != "" && caller == spec.Gov.GnolandGovRealm)
	if !allowed {
		panic("unauthorized: cannot revoke DAO signer earmark")
	}
	if reason == "" {
		panic("revocation reason is required")
	}

	raw := daoEarmarks.Get(slug)
	if raw == nil {
		panic("dao earmark not configured")
	}
	em := raw.(*DAOEarmark)
	em.ActiveBadges.Set(signer.String(), false)

	chain.Emit(
		"dao_signer_revoked",
		"slug", slug,
		"signer", signer.String(),
		"reason", reason,
	)
}

// HasDAOBadge returns true if the wallet currently holds an active earmarked badge for the DAO.
func HasDAOBadge(slug string, wallet address) bool {
	if daoEarmarks == nil {
		return false
	}
	raw := daoEarmarks.Get(slug)
	if raw == nil {
		return false
	}
	em := raw.(*DAOEarmark)
	v := em.ActiveBadges.Get(wallet.String())
	if v == nil {
		return false
	}
	return v.(bool)
}

// RenderDAOJSON returns structured portal state for dao.idox.studio/?dao=<slug>.
func RenderDAOJSON(slug string) string {
	if daosBySlug == nil || !daosBySlug.Has(slug) {
		return `{"error":"dao not found"}`
	}
	spec := getDAOBySlug(slug)

	var msID, msThresh uint64
	var msRealm, founderBadge, signerBadge string
	if daoEarmarks != nil {
		if raw := daoEarmarks.Get(slug); raw != nil {
			em := raw.(*DAOEarmark)
			msID = em.MultisigID
			msThresh = em.MultisigThreshold
			msRealm = em.MultisigRealm.String()
			founderBadge = em.FounderBadgeType
			signerBadge = em.SignerBadgeType
		}
	}

	var srcSB strings.Builder
	srcSB.WriteString("[")
	for i, s := range spec.FundingSources {
		if i > 0 {
			srcSB.WriteString(",")
		}
		srcSB.WriteString(ufmt.Sprintf(
			`{"id":%d,"kind":%d,"pool_id":%q,"public_board_ref":%q,"allocated_ugnot":%d,"disbursed_ugnot":%d,"clawed_back_ugnot":%d,"approved":%v,"active":%v}`,
			s.ID, uint8(s.Kind), s.PoolID, s.PublicBoardRef, s.AllocatedUgnot, s.DisbursedUgnot, s.ClawedBackUgnot, s.ApprovedByGov, s.Active,
		))
	}
	srcSB.WriteString("]")

	var ledSB strings.Builder
	ledSB.WriteString("[")
	for i, e := range spec.SpendLedger {
		if i > 0 {
			ledSB.WriteString(",")
		}
		ledSB.WriteString(ufmt.Sprintf(
			`{"seq":%d,"pool_id":%q,"recipient":%q,"amount_ugnot":%d,"action_type":%q,"reason":%q,"evidence_cid":%q,"board_ref":%q,"block":%d}`,
			e.Seq, e.PoolID, e.Recipient.String(), e.AmountUgnot, e.ActionType, e.Reason, e.EvidenceCID, e.BoardRef, e.RecordedBlock,
		))
	}
	ledSB.WriteString("]")

	return ufmt.Sprintf(
		`{"dao_id":%d,"slug":%q,"display_name":%q,"tagline":%q,"founder":%q,"treasury":%q,"public_board_ref":%q,"private_vault_room_ref":%q,"multisig_realm":%q,"multisig_id":%d,"multisig_threshold":%d,"founder_badge":%q,"signer_badge":%q,"clawed_back":%v,"clawback_reason":%q,"funding_sources":%s,"spend_ledger":%s}`,
		spec.DAOID, spec.Slug, spec.DisplayName, spec.Tagline, spec.Founder.String(), spec.TreasuryAddr.String(),
		spec.PublicBoardRef, spec.PrivateVaultRoomRef, msRealm, msID, msThresh, founderBadge, signerBadge,
		spec.ClawedBack, spec.ClawbackReason, srcSB.String(), ledSB.String(),
	)
}

func RenderDAOsJSON() string {
	if daosBySlug == nil || daosBySlug.Size() == 0 {
		return "[]"
	}
	var sb strings.Builder
	sb.WriteString("[")
	first := true
	daosBySlug.Iterate("", "", func(slug string, _ any) bool {
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString(RenderDAOJSON(slug))
		return false
	})
	sb.WriteString("]")
	return sb.String()
}

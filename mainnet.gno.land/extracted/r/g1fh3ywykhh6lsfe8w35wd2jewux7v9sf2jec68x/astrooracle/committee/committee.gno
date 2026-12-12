package committee

import (
	"chain"
	"chain/runtime"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/verifier_v3"
)

const (
	DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
)

var (
	ErrUnauthorized   = errors.New("astrooracle_committee: unauthorized caller")
	ErrInvalidAddress = errors.New("astrooracle_committee: invalid address")
	ErrInvalidHexKey  = errors.New("astrooracle_committee: invalid hex public key")
	ErrNoPendingAdmin = errors.New("astrooracle_committee: no pending admin handover")
	ErrPaused         = errors.New("astrooracle_committee: committee verification is paused")
)

var (
	admin        address
	pendingAdmin address
	guardian     address
	paused       bool
	cm           *verifier_v3.CommitteeManager
	payoutAddrs  map[uint16]address
)

func init(cur realm) {
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	guardian = deployer
	cm = verifier_v3.NewCommitteeManager(1)
	payoutAddrs = make(map[uint16]address)
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(ErrUnauthorized)
	}
}

func assertAdminOrGuardian(cur realm) {
	caller := cur.Previous().Address()
	if caller != admin && caller != guardian {
		panic(ErrUnauthorized)
	}
}

// --- Governance & RBAC ---

func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	if !newAdmin.IsValid() {
		panic(ErrInvalidAddress)
	}
	prev := admin
	admin = newAdmin
	pendingAdmin = ""
	chain.Emit("CommitteeAdminTransferred", "from", prev.String(), "to", newAdmin.String())
}

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() {
		panic(ErrInvalidAddress)
	}
	pendingAdmin = candidate
	chain.Emit("CommitteeAdminProposed", "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
	if !pendingAdmin.IsValid() {
		panic(ErrNoPendingAdmin)
	}
	if cur.Previous().Address() != pendingAdmin {
		panic(ErrUnauthorized)
	}
	prev := admin
	admin = pendingAdmin
	pendingAdmin = ""
	chain.Emit("CommitteeAdminAccepted", "from", prev.String(), "to", admin.String())
}

func SetGuardian(cur realm, newGuardian address) {
	assertAdmin(cur)
	if !newGuardian.IsValid() {
		panic(ErrInvalidAddress)
	}
	guardian = newGuardian
	chain.Emit("CommitteeGuardianUpdated", "guardian", newGuardian.String())
}

func Pause(cur realm) {
	assertAdminOrGuardian(cur)
	paused = true
	chain.Emit("CommitteePaused", "by", cur.Previous().Address().String())
}

func Unpause(cur realm) {
	assertAdmin(cur)
	paused = false
	chain.Emit("CommitteeUnpaused", "by", cur.Previous().Address().String())
}

// --- Committee Configuration ---

func SetConcentrationCaps(cur realm, maxOrgBps, maxRegionBps uint64) {
	assertAdmin(cur)
	cm.SetConcentrationCaps(maxOrgBps, maxRegionBps)
	chain.Emit(
		"CommitteeCapsUpdated",
		"max_org_bps", strconv.FormatUint(maxOrgBps, 10),
		"max_region_bps", strconv.FormatUint(maxRegionBps, 10),
	)
}

func SetThreshold(cur realm, threshold int) {
	assertAdmin(cur)
	if err := cm.SetThreshold(threshold); err != nil {
		panic(err)
	}
	chain.Emit(
		"CommitteeThresholdUpdated",
		"epoch", strconv.FormatUint(cm.CurrentEpoch(), 10),
		"threshold", strconv.Itoa(threshold),
	)
}

func addSignerInternal(pubKeyHex, label, org, region string, payoutAddr address) uint16 {
	if payoutAddr != "" && !payoutAddr.IsValid() {
		panic(ErrInvalidAddress)
	}
	rawPub, err := hex.DecodeString(strings.TrimSpace(pubKeyHex))
	if err != nil || len(rawPub) != 32 {
		panic(ErrInvalidHexKey)
	}
	id, err := cm.AddSigner(rawPub, label, org, region)
	if err != nil {
		panic(err)
	}
	if payoutAddr != "" {
		payoutAddrs[id] = payoutAddr
	}
	chain.Emit(
		"CommitteeSignerAdded",
		"id", strconv.Itoa(int(id)),
		"epoch", strconv.FormatUint(cm.CurrentEpoch(), 10),
		"label", label,
		"org", org,
		"region", region,
	)
	return id
}

func AddSigner(cur realm, pubKeyHex, label, org, region string, payoutAddr address) uint16 {
	assertAdmin(cur)
	return addSignerInternal(pubKeyHex, label, org, region, payoutAddr)
}

func AddSignerDefault(cur realm, pubKeyHex, label, org, region string) uint16 {
	assertAdmin(cur)
	return addSignerInternal(pubKeyHex, label, org, region, "")
}

func SetSignerPayout(cur realm, id uint16, payoutAddr address) {
	assertAdmin(cur)
	if !payoutAddr.IsValid() {
		panic(ErrInvalidAddress)
	}
	recs := cm.List()
	if int(id) >= len(recs) {
		panic(verifier_v3.ErrSignerNotFound)
	}
	payoutAddrs[id] = payoutAddr
	chain.Emit(
		"CommitteeSignerPayoutUpdated",
		"id", strconv.Itoa(int(id)),
		"payout", payoutAddr.String(),
	)
}

func RemoveSigner(cur realm, id uint16) {
	assertAdmin(cur)
	if err := cm.RemoveSigner(id); err != nil {
		panic(err)
	}
	chain.Emit(
		"CommitteeSignerRemoved",
		"id", strconv.Itoa(int(id)),
		"epoch", strconv.FormatUint(cm.CurrentEpoch(), 10),
	)
}

// --- Cross-Realm Verification Helpers ---

func VerifyBatchForRealm(targetRealmPath string, raw []byte, maxPublishAge, maxFutureSkew int64) (verifier_v3.VerifiedBatchReport, error) {
	if paused {
		return verifier_v3.VerifiedBatchReport{}, ErrPaused
	}
	return cm.VerifyBatchEnvelope(runtime.ChainID(), targetRealmPath, raw, time.Now().Unix(), maxPublishAge, maxFutureSkew)
}

func VerifyBatchBase64ForRealm(targetRealmPath, encoded string, maxPublishAge, maxFutureSkew int64) (verifier_v3.VerifiedBatchReport, error) {
	if paused {
		return verifier_v3.VerifiedBatchReport{}, ErrPaused
	}
	return cm.VerifyBatchEnvelopeBase64(runtime.ChainID(), targetRealmPath, encoded, time.Now().Unix(), maxPublishAge, maxFutureSkew)
}

func VerifyPullForRealm(targetRealmPath string, raw []byte, maxPublishAge, maxFutureSkew int64) (verifier_v3.VerifiedPullFeed, error) {
	if paused {
		return verifier_v3.VerifiedPullFeed{}, ErrPaused
	}
	return cm.VerifyPullEnvelope(runtime.ChainID(), targetRealmPath, raw, time.Now().Unix(), maxPublishAge, maxFutureSkew)
}

func VerifyPullBase64ForRealm(targetRealmPath, encoded string, maxPublishAge, maxFutureSkew int64) (verifier_v3.VerifiedPullFeed, error) {
	if paused {
		return verifier_v3.VerifiedPullFeed{}, ErrPaused
	}
	return cm.VerifyPullEnvelopeBase64(runtime.ChainID(), targetRealmPath, encoded, time.Now().Unix(), maxPublishAge, maxFutureSkew)
}

// --- Read-Only Queries & Render ---

func CurrentEpoch() uint64 {
	return cm.CurrentEpoch()
}

func PreviousEpoch() uint64 {
	return cm.PreviousEpoch()
}

func GetThreshold() int {
	return cm.Threshold()
}

func ActiveCount() int {
	return cm.ActiveCount()
}

func IsPaused() bool {
	return paused
}

func Admin() address {
	return admin
}

func Guardian() address {
	return guardian
}

func ListSigners() []verifier_v3.SignerRecord {
	return cm.List()
}

func GetSignerPayout(id uint16) address {
	return payoutAddrs[id]
}

// ActivePayoutsForEpochMask returns valid payout addresses for active signers in epoch whose bit is set in mask.
func ActivePayoutsForEpochMask(epoch uint64, mask [4]uint64) []address {
	snap, err := cm.SnapshotForEpoch(epoch)
	if err != nil {
		return nil
	}
	out := make([]address, 0, len(snap.Signers))
	for _, s := range snap.Signers {
		if !s.Active {
			continue
		}
		word := int(s.ID) / 64
		bit := uint(s.ID % 64)
		if word >= 4 || (mask[word]&(uint64(1)<<bit)) == 0 {
			continue
		}
		payout := payoutAddrs[s.ID]
		if payout.IsValid() {
			out = append(out, payout)
		}
	}
	return out
}

func ExportCommitteeJSON() string {
	var b strings.Builder
	b.WriteString(`{"chain_id":"`)
	b.WriteString(types_v2.EscapeJSON(runtime.ChainID()))
	b.WriteString(`","paused":`)
	b.WriteString(strconv.FormatBool(paused))
	b.WriteString(`,"current_epoch":`)
	b.WriteString(strconv.FormatUint(cm.CurrentEpoch(), 10))
	b.WriteString(`,"previous_epoch":`)
	b.WriteString(strconv.FormatUint(cm.PreviousEpoch(), 10))
	b.WriteString(`,"threshold":`)
	b.WriteString(strconv.Itoa(cm.Threshold()))
	b.WriteString(`,"active_count":`)
	b.WriteString(strconv.Itoa(cm.ActiveCount()))
	b.WriteString(`,"admin":"`)
	b.WriteString(types_v2.EscapeJSON(admin.String()))
	b.WriteString(`","guardian":"`)
	b.WriteString(types_v2.EscapeJSON(guardian.String()))
	b.WriteString(`","signers":[`)
	recs := cm.List()
	for i, s := range recs {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"id":`)
		b.WriteString(strconv.Itoa(int(s.ID)))
		b.WriteString(`,"pub_key_hex":"`)
		b.WriteString(hex.EncodeToString(s.PubKey[:]))
		b.WriteString(`","label":"`)
		b.WriteString(types_v2.EscapeJSON(s.Label))
		b.WriteString(`","org":"`)
		b.WriteString(types_v2.EscapeJSON(s.Organization))
		b.WriteString(`","region":"`)
		b.WriteString(types_v2.EscapeJSON(s.Region))
		b.WriteString(`","active":`)
		b.WriteString(strconv.FormatBool(s.Active))
		b.WriteString(`,"payout":"`)
		b.WriteString(types_v2.EscapeJSON(payoutAddrs[s.ID].String()))
		b.WriteString(`"}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# AstroOracle v3 Committee Registry\n\n")
	b.WriteString("- **Epoch:** ")
	b.WriteString(strconv.FormatUint(cm.CurrentEpoch(), 10))
	b.WriteString(" (prev ")
	b.WriteString(strconv.FormatUint(cm.PreviousEpoch(), 10))
	b.WriteString(")\n- **Quorum:** ")
	b.WriteString(strconv.Itoa(cm.Threshold()))
	b.WriteString(" / ")
	b.WriteString(strconv.Itoa(cm.ActiveCount()))
	b.WriteString(" active signers\n- **Paused:** ")
	b.WriteString(strconv.FormatBool(paused))
	b.WriteString("\n\n| Slot ID | Label | Org | Region | Active | Payout |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- |\n")
	for _, s := range cm.List() {
		b.WriteString("| ")
		b.WriteString(strconv.Itoa(int(s.ID)))
		b.WriteString(" | ")
		b.WriteString(s.Label)
		b.WriteString(" | ")
		b.WriteString(s.Organization)
		b.WriteString(" | ")
		b.WriteString(s.Region)
		b.WriteString(" | ")
		b.WriteString(strconv.FormatBool(s.Active))
		b.WriteString(" | `")
		b.WriteString(payoutAddrs[s.ID].String())
		b.WriteString("` |\n")
	}
	return b.String()
}

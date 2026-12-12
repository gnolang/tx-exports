// Package por_v2 implements Astro Proof of Reserve (PoR): M-of-N Ed25519
// off-chain reserve attestations with an automatic pre-mint circuit breaker,
// bound to AstroOracle v2 (oracle_v2 + types_v2).
package por_v2

import (
	"chain"
	"chain/runtime"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/oracle_v2"
)

const (
	PoRDomainV1           = "ASTRO_POR_V1"
	MaxFutureSkewSec int64 = 30
	MaxSpreadSec     int64 = 60
	MaxHistoryRounds int   = 16
	MaxObservations  int   = 64
)

var (
	ErrUnauthorized     = errors.New("astrooracle/por_v2: unauthorized caller")
	ErrReserveExists    = errors.New("astrooracle/por_v2: reserve already configured")
	ErrReserveNotFound  = errors.New("astrooracle/por_v2: reserve not found")
	ErrInvalidReserve   = errors.New("astrooracle/por_v2: invalid reserve configuration")
	ErrInvalidPacked    = errors.New("astrooracle/por_v2: invalid packed reserve attestation")
	ErrDuplicateSigner  = errors.New("astrooracle/por_v2: duplicate signer in attestation")
	ErrUnauthorizedSign = errors.New("astrooracle/por_v2: unauthorized signer")
	ErrInvalidSignature = errors.New("astrooracle/por_v2: invalid ed25519 signature")
	ErrStaleAttestation = errors.New("astrooracle/por_v2: reserve attestation expired")
	ErrFutureAttest     = errors.New("astrooracle/por_v2: reserve attestation too far in future")
	ErrSpreadTooWide    = errors.New("astrooracle/por_v2: attestation timestamps spread too wide")
	ErrInsufficientQuor = errors.New("astrooracle/por_v2: insufficient signer quorum")
	ErrReplayAttest     = errors.New("astrooracle/por_v2: attestation not newer than latest round")
)

// ReserveAttestation records one verified M-of-N PoR snapshot.
type ReserveAttestation struct {
	ReserveID         string
	ReservesScaled    uint64
	LiabilitiesScaled uint64
	NavScaled         uint64
	BackingRatioBps   uint64
	Timestamp         int64
	BlockHeight       int64
	RoundID           uint64
	SignerCount       int
}

// ReserveFeed stores reserve configuration, circuit breaker state, and bounded history.
type ReserveFeed struct {
	ReserveID     string
	AssetSymbol   string
	Custodian     string
	AssetType     string // LST | BRIDGED | STABLECOIN | RWA
	Decimals      uint8
	MinBackingBps uint64
	MaxAgeSec     int64
	MintCapScaled uint64
	ManualPaused  bool
	AutoPaused    bool
	LastRoundID   uint64
	History       []ReserveAttestation
}

type signedPoRObs struct {
	reservesScaled    uint64
	liabilitiesScaled uint64
	navScaled         uint64
	timestamp         int64
	pubKeyHex         string
	sigBytes          []byte
}

var (
	reserveIDs []string
	reserves   map[string]*ReserveFeed
)

func init(cur realm) {
	_ = cur
	reserves = make(map[string]*ReserveFeed)
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != oracle_v2.Admin() {
		panic(ErrUnauthorized)
	}
}

func assertAdminOrGuardian(cur realm) {
	caller := cur.Previous().Address()
	if caller != oracle_v2.Admin() && caller != oracle_v2.Guardian() {
		panic(ErrUnauthorized)
	}
}

func appendLenPrefixed(dst []byte, s string) []byte {
	var lenBuf [2]byte
	binary.BigEndian.PutUint16(lenBuf[:], uint16(len(s)))
	dst = append(dst, lenBuf[:]...)
	return append(dst, s...)
}

// EncodePoRPayload builds the canonical binary payload signed by attestors.
func EncodePoRPayload(
	chainID, realmPath, reserveID string,
	reservesScaled, liabilitiesScaled, navScaled uint64,
	timestamp int64,
) []byte {
	totalLen := len(PoRDomainV1) + 2 + len(chainID) + 2 + len(realmPath) + 2 + len(reserveID) + 32
	buf := make([]byte, 0, totalLen)
	buf = append(buf, PoRDomainV1...)
	buf = appendLenPrefixed(buf, chainID)
	buf = appendLenPrefixed(buf, realmPath)
	buf = appendLenPrefixed(buf, reserveID)

	var num [8]byte
	binary.BigEndian.PutUint64(num[:], reservesScaled)
	buf = append(buf, num[:]...)
	binary.BigEndian.PutUint64(num[:], liabilitiesScaled)
	buf = append(buf, num[:]...)
	binary.BigEndian.PutUint64(num[:], navScaled)
	buf = append(buf, num[:]...)
	binary.BigEndian.PutUint64(num[:], uint64(timestamp))
	buf = append(buf, num[:]...)
	return buf
}

// PoRSigningDigest returns the SHA-256 digest verified by Ed25519 quorum signers.
func PoRSigningDigest(
	chainID, realmPath, reserveID string,
	reservesScaled, liabilitiesScaled, navScaled uint64,
	timestamp int64,
) [32]byte {
	payload := EncodePoRPayload(chainID, realmPath, reserveID, reservesScaled, liabilitiesScaled, navScaled, timestamp)
	return sha256.Sum256(payload)
}

// ConfigureReserveFeed registers or initializes a reserve feed guarded by PoR attestations.
func ConfigureReserveFeed(
	cur realm,
	reserveID, assetSymbol, custodian, assetType string,
	decimals uint8,
	minBackingBps uint64,
	maxAgeSec int64,
	mintCapScaled uint64,
) {
	assertAdmin(cur)
	reserveID = strings.TrimSpace(reserveID)
	if reserveID == "" || len(reserveID) > 64 || strings.TrimSpace(assetSymbol) == "" || maxAgeSec <= 0 || minBackingBps == 0 {
		panic(ErrInvalidReserve)
	}
	if _, exists := reserves[reserveID]; exists {
		panic(ErrReserveExists)
	}
	reserves[reserveID] = &ReserveFeed{
		ReserveID:     reserveID,
		AssetSymbol:   strings.TrimSpace(assetSymbol),
		Custodian:     strings.TrimSpace(custodian),
		AssetType:     strings.TrimSpace(assetType),
		Decimals:      decimals,
		MinBackingBps: minBackingBps,
		MaxAgeSec:     maxAgeSec,
		MintCapScaled: mintCapScaled,
		ManualPaused:  false,
		AutoPaused:    false,
		LastRoundID:   0,
		History:       make([]ReserveAttestation, 0, MaxHistoryRounds),
	}
	reserveIDs = append(reserveIDs, reserveID)
	sort.Strings(reserveIDs)
	chain.Emit("PoRReserveConfigured", "reserve_id", reserveID, "min_backing_bps", strconv.FormatUint(minBackingBps, 10))
}

// SetReserveManualPause allows Admin or Guardian to pause or unpause minting on a reserve manually.
func SetReserveManualPause(cur realm, reserveID string, paused bool) {
	assertAdminOrGuardian(cur)
	rf, ok := reserves[reserveID]
	if !ok {
		panic(ErrReserveNotFound)
	}
	rf.ManualPaused = paused
	chain.Emit("PoRManualPauseSet", "reserve_id", reserveID, "paused", strconv.FormatBool(paused))
}

func parsePackedAttestations(packed string) ([]signedPoRObs, error) {
	packed = strings.TrimSpace(packed)
	if packed == "" {
		return nil, ErrInvalidPacked
	}
	items := strings.Split(packed, ";")
	if len(items) == 0 || len(items) > MaxObservations {
		return nil, ErrInvalidPacked
	}
	out := make([]signedPoRObs, 0, len(items))
	for _, item := range items {
		item = strings.TrimSpace(item)
		if item == "" {
			return nil, ErrInvalidPacked
		}
		fields := strings.Split(item, "|")
		if len(fields) != 6 {
			return nil, ErrInvalidPacked
		}
		resAmt, err := strconv.ParseUint(strings.TrimSpace(fields[0]), 10, 64)
		if err != nil {
			return nil, ErrInvalidPacked
		}
		liabAmt, err := strconv.ParseUint(strings.TrimSpace(fields[1]), 10, 64)
		if err != nil {
			return nil, ErrInvalidPacked
		}
		navAmt, err := strconv.ParseUint(strings.TrimSpace(fields[2]), 10, 64)
		if err != nil {
			return nil, ErrInvalidPacked
		}
		ts, err := strconv.ParseInt(strings.TrimSpace(fields[3]), 10, 64)
		if err != nil || ts <= 0 {
			return nil, ErrInvalidPacked
		}
		pubHex := types_v2.NormalizeHex(fields[4])
		sigHex := types_v2.NormalizeHex(fields[5])
		if len(pubHex) != 64 || len(sigHex) != 128 {
			return nil, ErrInvalidPacked
		}
		sigBytes, err := hex.DecodeString(sigHex)
		if err != nil || len(sigBytes) != 64 {
			return nil, ErrInvalidPacked
		}
		out = append(out, signedPoRObs{
			reservesScaled:    resAmt,
			liabilitiesScaled: liabAmt,
			navScaled:         navAmt,
			timestamp:         ts,
			pubKeyHex:         pubHex,
			sigBytes:          sigBytes,
		})
	}
	return out, nil
}

func medianUint64(vals []uint64) uint64 {
	sorted := make([]uint64, len(vals))
	copy(sorted, vals)
	for i := 1; i < len(sorted); i++ {
		key := sorted[i]
		j := i - 1
		for j >= 0 && sorted[j] > key {
			sorted[j+1] = sorted[j]
			j--
		}
		sorted[j+1] = key
	}
	n := len(sorted)
	if n%2 == 1 {
		return sorted[n/2]
	}
	a, b := sorted[n/2-1], sorted[n/2]
	return a + (b-a)/2
}

func medianInt64(vals []int64) int64 {
	sorted := make([]int64, len(vals))
	copy(sorted, vals)
	for i := 1; i < len(sorted); i++ {
		key := sorted[i]
		j := i - 1
		for j >= 0 && sorted[j] > key {
			sorted[j+1] = sorted[j]
			j--
		}
		sorted[j+1] = key
	}
	n := len(sorted)
	if n%2 == 1 {
		return sorted[n/2]
	}
	a, b := sorted[n/2-1], sorted[n/2]
	return a + (b-a)/2
}

// UpdateReservePacked verifies M-of-N Ed25519 reserve attestations and updates the circuit breaker.
func UpdateReservePacked(cur realm, reserveID, packedAttestations string) uint64 {
	rf, ok := reserves[reserveID]
	if !ok {
		panic(ErrReserveNotFound)
	}
	obs, err := parsePackedAttestations(packedAttestations)
	if err != nil {
		panic(err)
	}

	activeSigners := oracle_v2.ListSigners()
	signerMap := make(map[string][]byte, len(activeSigners))
	for _, s := range activeSigners {
		if s.Active {
			signerMap[types_v2.NormalizeHex(s.PubKeyHex)] = s.PubKey
		}
	}
	threshold := oracle_v2.GetThreshold()
	if threshold < 1 || len(signerMap) < threshold || len(obs) < threshold {
		panic(ErrInsufficientQuor)
	}

	now := time.Now().Unix()
	chainID := runtime.ChainID()
	realmPath := cur.PkgPath()

	seen := make(map[string]bool, len(obs))
	resVals := make([]uint64, 0, len(obs))
	liabVals := make([]uint64, 0, len(obs))
	navVals := make([]uint64, 0, len(obs))
	tsVals := make([]int64, 0, len(obs))
	var minTs, maxTs int64

	for _, o := range obs {
		if seen[o.pubKeyHex] {
			panic(ErrDuplicateSigner)
		}
		seen[o.pubKeyHex] = true

		pubBytes, allowed := signerMap[o.pubKeyHex]
		if !allowed {
			panic(ErrUnauthorizedSign)
		}
		if o.timestamp-now > MaxFutureSkewSec {
			panic(ErrFutureAttest)
		}
		if now-o.timestamp > rf.MaxAgeSec {
			panic(ErrStaleAttestation)
		}

		digest := PoRSigningDigest(
			chainID,
			realmPath,
			reserveID,
			o.reservesScaled,
			o.liabilitiesScaled,
			o.navScaled,
			o.timestamp,
		)
		if !ed25519.Verify(pubBytes, digest[:], o.sigBytes) {
			panic(ErrInvalidSignature)
		}

		if len(tsVals) == 0 {
			minTs = o.timestamp
			maxTs = o.timestamp
		} else {
			if o.timestamp < minTs {
				minTs = o.timestamp
			}
			if o.timestamp > maxTs {
				maxTs = o.timestamp
			}
		}
		resVals = append(resVals, o.reservesScaled)
		liabVals = append(liabVals, o.liabilitiesScaled)
		navVals = append(navVals, o.navScaled)
		tsVals = append(tsVals, o.timestamp)
	}

	if maxTs-minTs > MaxSpreadSec {
		panic(ErrSpreadTooWide)
	}
	if len(resVals) < threshold {
		panic(ErrInsufficientQuor)
	}

	if len(rf.History) > 0 {
		latest := rf.History[len(rf.History)-1]
		if minTs <= latest.Timestamp {
			panic(ErrReplayAttest)
		}
	}

	medRes := medianUint64(resVals)
	medLiab := medianUint64(liabVals)
	medNav := medianUint64(navVals)
	medTs := medianInt64(tsVals)

	var ratioBps uint64 = 10000
	if medLiab > 0 {
		q, okDiv := types_v2.MulDiv64(medRes, types_v2.MaxBps, medLiab)
		if okDiv {
			ratioBps = q
		} else {
			ratioBps = ^uint64(0)
		}
	}

	rf.AutoPaused = ratioBps < rf.MinBackingBps
	rf.LastRoundID++
	att := ReserveAttestation{
		ReserveID:         reserveID,
		ReservesScaled:    medRes,
		LiabilitiesScaled: medLiab,
		NavScaled:         medNav,
		BackingRatioBps:   ratioBps,
		Timestamp:         medTs,
		BlockHeight:       runtime.ChainHeight(),
		RoundID:           rf.LastRoundID,
		SignerCount:       len(resVals),
	}
	if len(rf.History) >= MaxHistoryRounds {
		rf.History = append(rf.History[1:], att)
	} else {
		rf.History = append(rf.History, att)
	}

	if rf.AutoPaused {
		chain.Emit(
			"PoRCircuitBreakerTripped",
			"reserve_id", reserveID,
			"backing_ratio_bps", strconv.FormatUint(ratioBps, 10),
			"min_backing_bps", strconv.FormatUint(rf.MinBackingBps, 10),
		)
	}
	chain.Emit(
		"PoRReserveUpdated",
		"reserve_id", reserveID,
		"round_id", strconv.FormatUint(att.RoundID, 10),
		"backing_ratio_bps", strconv.FormatUint(ratioBps, 10),
		"auto_paused", strconv.FormatBool(rf.AutoPaused),
	)
	return att.RoundID
}

// AssertMintAllowed checks whether mintAmountScaled of the wrapped/synthetic asset is backed.
func AssertMintAllowed(reserveID string, mintAmountScaled uint64) (bool, string) {
	rf, ok := reserves[reserveID]
	if !ok {
		return false, "reserve_not_configured"
	}
	if rf.ManualPaused {
		return false, "manual_pause_active"
	}
	if rf.AutoPaused {
		return false, "undercollateralized_circuit_breaker"
	}
	if len(rf.History) == 0 {
		return false, "no_reserve_attestation"
	}
	latest := rf.History[len(rf.History)-1]
	now := time.Now().Unix()
	if now-latest.Timestamp > rf.MaxAgeSec {
		return false, "attestation_expired"
	}
	if latest.BackingRatioBps < rf.MinBackingBps {
		return false, "backing_below_minimum_bps"
	}
	newLiab := latest.LiabilitiesScaled + mintAmountScaled
	if newLiab < latest.LiabilitiesScaled {
		return false, "liability_overflow"
	}
	if newLiab > 0 {
		projectedBps, okDiv := types_v2.MulDiv64(latest.ReservesScaled, types_v2.MaxBps, newLiab)
		if !okDiv || projectedBps < rf.MinBackingBps {
			return false, "mint_breaches_backing_ratio"
		}
	}
	if rf.MintCapScaled > 0 && newLiab > rf.MintCapScaled {
		return false, "exceeds_mint_cap"
	}
	return true, "ok"
}

func escapeJSON(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	return s
}

// ExportPoRJSON serializes all configured reserve feeds and latest attestations for RPC clients.
func ExportPoRJSON() string {
	var b strings.Builder
	now := time.Now().Unix()
	signers := oracle_v2.ListSigners()

	b.WriteString(`{"chain_id":"`)
	b.WriteString(escapeJSON(runtime.ChainID()))
	b.WriteString(`","block_height":`)
	b.WriteString(strconv.FormatInt(runtime.ChainHeight(), 10))
	b.WriteString(`,"block_time":`)
	b.WriteString(strconv.FormatInt(now, 10))
	b.WriteString(`,"threshold":`)
	b.WriteString(strconv.Itoa(oracle_v2.GetThreshold()))
	b.WriteString(`,"signer_count":`)
	b.WriteString(strconv.Itoa(len(signers)))
	b.WriteString(`,"reserves":[`)

	for i, id := range reserveIDs {
		if i > 0 {
			b.WriteByte(',')
		}
		rf := reserves[id]
		hasAtt := len(rf.History) > 0
		var latest ReserveAttestation
		if hasAtt {
			latest = rf.History[len(rf.History)-1]
		}
		mintOK, _ := AssertMintAllowed(id, 0)

		b.WriteString(`{"reserve_id":"`)
		b.WriteString(escapeJSON(rf.ReserveID))
		b.WriteString(`","asset_symbol":"`)
		b.WriteString(escapeJSON(rf.AssetSymbol))
		b.WriteString(`","custodian":"`)
		b.WriteString(escapeJSON(rf.Custodian))
		b.WriteString(`","asset_type":"`)
		b.WriteString(escapeJSON(rf.AssetType))
		b.WriteString(`","decimals":`)
		b.WriteString(strconv.Itoa(int(rf.Decimals)))
		b.WriteString(`,"min_backing_bps":`)
		b.WriteString(strconv.FormatUint(rf.MinBackingBps, 10))
		b.WriteString(`,"max_age_sec":`)
		b.WriteString(strconv.FormatInt(rf.MaxAgeSec, 10))
		b.WriteString(`,"mint_cap_scaled":`)
		b.WriteString(strconv.FormatUint(rf.MintCapScaled, 10))
		b.WriteString(`,"manual_paused":`)
		b.WriteString(strconv.FormatBool(rf.ManualPaused))
		b.WriteString(`,"auto_paused":`)
		b.WriteString(strconv.FormatBool(rf.AutoPaused))
		b.WriteString(`,"mint_allowed":`)
		b.WriteString(strconv.FormatBool(mintOK))
		b.WriteString(`,"has_attestation":`)
		b.WriteString(strconv.FormatBool(hasAtt))
		b.WriteString(`,"reserves_scaled":`)
		b.WriteString(strconv.FormatUint(latest.ReservesScaled, 10))
		b.WriteString(`,"liabilities_scaled":`)
		b.WriteString(strconv.FormatUint(latest.LiabilitiesScaled, 10))
		b.WriteString(`,"nav_scaled":`)
		b.WriteString(strconv.FormatUint(latest.NavScaled, 10))
		b.WriteString(`,"backing_ratio_bps":`)
		b.WriteString(strconv.FormatUint(latest.BackingRatioBps, 10))
		b.WriteString(`,"timestamp":`)
		b.WriteString(strconv.FormatInt(latest.Timestamp, 10))
		b.WriteString(`,"block_height":`)
		b.WriteString(strconv.FormatInt(latest.BlockHeight, 10))
		b.WriteString(`,"round_id":`)
		b.WriteString(strconv.FormatUint(latest.RoundID, 10))
		b.WriteString(`,"signer_count":`)
		b.WriteString(strconv.Itoa(latest.SignerCount))
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}

// Render presents a GnoWeb overview of Astro Proof of Reserve v2 state.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Astro Proof of Reserve (PoR v2)\n\n")
	b.WriteString("| Reserve | Asset | Type | Custodian | Backing Ratio | Mint Guard |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- |\n")
	if len(reserveIDs) == 0 {
		b.WriteString("| _none_ | - | - | - | - | - |\n")
		return b.String()
	}
	for _, id := range reserveIDs {
		rf := reserves[id]
		ratioStr := "Pending"
		if len(rf.History) > 0 {
			ratioStr = types_v2.FormatFixed(rf.History[len(rf.History)-1].BackingRatioBps, 2) + "%"
		}
		mintOK, reason := AssertMintAllowed(id, 0)
		guard := "OPEN"
		if !mintOK {
			guard = "BLOCKED (" + reason + ")"
		}
		b.WriteString("| " + rf.ReserveID + " | " + rf.AssetSymbol + " | " + rf.AssetType + " | " + rf.Custodian + " | " + ratioStr + " | " + guard + " |\n")
	}
	return b.String()
}

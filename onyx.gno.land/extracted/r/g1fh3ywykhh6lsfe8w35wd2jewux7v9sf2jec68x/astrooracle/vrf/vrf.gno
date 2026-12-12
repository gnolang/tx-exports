// Package vrf implements Astro VRF: verifiable deterministic M-of-N RFC 8032 Ed25519
// threshold randomness for Gno.land gaming, NFTs, and fair raffles.
// Note: ASTRO_VRF_V1 uses canonical sorted Ed25519 M-of-N quorum hashing on GnoVM today,
// with BLS12-381 unique threshold signatures planned once GnoVM pairing precompiles arrive.
package vrf

import (
	"chain"
	"chain/runtime"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/oracle_v2"
)

const (
	VRFDomainV1             = "ASTRO_VRF_V1"
	VRFOutputDomainV1       = "ASTRO_VRF_OUT_V1"
	MaxActiveRequests       = 64
	MaxRecentHistory        = 32
	MaxNumWords       uint8 = 8
	MaxSeedLen              = 128
	MaxMemoLen              = 96
	MaxProofEntries         = 64
	DefaultMinConfirmBlocks = int64(1)
	DefaultMaxFulfillBlocks = int64(300)
	MaxConfirmBlocks        = int64(20)
)

var (
	ErrUnauthorized     = errors.New("astrooracle/vrf: unauthorized caller")
	ErrPaused           = errors.New("astrooracle/vrf: module or oracle paused")
	ErrInvalidSeed      = errors.New("astrooracle/vrf: seed must be 1..128 printable chars without comma/semicolon")
	ErrInvalidNumWords  = errors.New("astrooracle/vrf: numWords must be 1..8")
	ErrInvalidConfig    = errors.New("astrooracle/vrf: invalid confirmation or fulfill config")
	ErrNoActiveSigners  = errors.New("astrooracle/vrf: oracle_v2 has zero active signers")
	ErrQueueFull        = errors.New("astrooracle/vrf: active VRF request queue full")
	ErrRequestNotFound  = errors.New("astrooracle/vrf: request not found")
	ErrNotPending       = errors.New("astrooracle/vrf: request is not pending")
	ErrTooEarly         = errors.New("astrooracle/vrf: confirmation blocks not yet elapsed")
	ErrExpired          = errors.New("astrooracle/vrf: request fulfill window expired")
	ErrNotExpired       = errors.New("astrooracle/vrf: request not yet expired")
	ErrInvalidProof     = errors.New("astrooracle/vrf: invalid packed proof format")
	ErrDuplicateSigner  = errors.New("astrooracle/vrf: duplicate signer in proof")
	ErrUnauthorizedSign = errors.New("astrooracle/vrf: unauthorized signer")
	ErrInvalidSignature = errors.New("astrooracle/vrf: invalid or non-canonical ed25519 signature")
	ErrInsufficientQuor = errors.New("astrooracle/vrf: insufficient valid signer quorum")
)

// VRFRequest tracks one consumer randomness request through PENDING -> FULFILLED / CANCELLED.
type VRFRequest struct {
	ID            uint64
	Requester     address
	Seed          string
	Memo          string
	NumWords      uint8
	MinSigners    int
	RequestHeight int64
	RequestTime   int64
	Status        string // PENDING | FULFILLED | CANCELLED
	OutputHex     string
	Words         []uint64
	FulfillHeight int64
	FulfillTime   int64
	SignerCount   int
}

type verifiedProofEntry struct {
	pubKeyHex string
	pubBytes  []byte
	sigBytes  []byte
}

var (
	selfPkgPath      string
	paused           bool
	minConfirmBlocks int64
	maxFulfillBlocks int64

	nextRequestID  uint64
	fulfilledCount uint64
	cancelledCount uint64

	activeOrder []uint64
	activeReqs  map[uint64]*VRFRequest
	recentReqs  []*VRFRequest
	byID        map[uint64]*VRFRequest
)

func init(cur realm) {
	selfPkgPath = cur.PkgPath()
	minConfirmBlocks = DefaultMinConfirmBlocks
	maxFulfillBlocks = DefaultMaxFulfillBlocks
	activeReqs = make(map[uint64]*VRFRequest)
	byID = make(map[uint64]*VRFRequest)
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

func isPausedState() bool {
	return paused || oracle_v2.IsPaused()
}

func appendLenPrefixed(dst []byte, s string) []byte {
	if len(s) > 0xffff {
		panic("astrooracle/vrf: string exceeds uint16 length prefix")
	}
	var lenBuf [2]byte
	binary.BigEndian.PutUint16(lenBuf[:], uint16(len(s)))
	dst = append(dst, lenBuf[:]...)
	return append(dst, s...)
}

// EncodeVRFPayload produces the exact domain-separated binary message signed by validators.
func EncodeVRFPayload(
	chainID, realmPath string,
	requestID uint64,
	seed, requester string,
	requestHeight int64,
	numWords uint8,
) []byte {
	buf := make([]byte, 0, len(VRFDomainV1)+2+len(chainID)+2+len(realmPath)+8+2+len(seed)+2+len(requester)+8+1)
	buf = append(buf, VRFDomainV1...)
	buf = appendLenPrefixed(buf, chainID)
	buf = appendLenPrefixed(buf, realmPath)

	var num8 [8]byte
	binary.BigEndian.PutUint64(num8[:], requestID)
	buf = append(buf, num8[:]...)

	buf = appendLenPrefixed(buf, seed)
	buf = appendLenPrefixed(buf, requester)

	binary.BigEndian.PutUint64(num8[:], uint64(requestHeight))
	buf = append(buf, num8[:]...)
	buf = append(buf, numWords)
	return buf
}

func validateSeed(seed string) error {
	if len(seed) == 0 || len(seed) > MaxSeedLen {
		return ErrInvalidSeed
	}
	for i := 0; i < len(seed); i++ {
		c := seed[i]
		if c < 0x20 || c == 0x7f || c == ',' || c == ';' {
			return ErrInvalidSeed
		}
	}
	return nil
}

func sanitizeMemo(memo string) string {
	memo = strings.TrimSpace(memo)
	var b strings.Builder
	for _, r := range memo {
		if r < 0x20 || r == 0x7f {
			continue
		}
		b.WriteRune(r)
		if b.Len() >= MaxMemoLen {
			break
		}
	}
	return strings.TrimSpace(b.String())
}

func activeSignerLookup() map[string][]byte {
	list := oracle_v2.ListSigners()
	out := make(map[string][]byte, len(list))
	for _, s := range list {
		if !s.Active {
			continue
		}
		out[types_v2.NormalizeHex(s.PubKeyHex)] = s.PubKey
	}
	return out
}

func verifyVRFProofInternal(
	chainID, realmPath string,
	requestID uint64,
	seed, requester string,
	requestHeight int64,
	numWords uint8,
	minRequired int,
	packedProofs string,
) (string, []uint64, int, error) {
	if err := validateSeed(seed); err != nil {
		return "", nil, 0, err
	}
	if numWords < 1 || numWords > MaxNumWords {
		return "", nil, 0, ErrInvalidNumWords
	}
	packedProofs = strings.TrimSpace(packedProofs)
	if packedProofs == "" {
		return "", nil, 0, ErrInvalidProof
	}

	items := strings.Split(packedProofs, ";")
	if len(items) == 0 || len(items) > MaxProofEntries {
		return "", nil, 0, ErrInvalidProof
	}

	signers := activeSignerLookup()
	if len(signers) == 0 {
		return "", nil, 0, ErrNoActiveSigners
	}
	if minRequired < 1 {
		minRequired = oracle_v2.GetThreshold()
	}
	if minRequired < 1 {
		minRequired = 1
	}

	digest := sha256.Sum256(EncodeVRFPayload(chainID, realmPath, requestID, seed, requester, requestHeight, numWords))
	seen := make(map[string]bool, len(items))
	verified := make([]verifiedProofEntry, 0, len(items))

	for _, item := range items {
		item = strings.TrimSpace(item)
		if item == "" {
			return "", nil, 0, ErrInvalidProof
		}
		parts := strings.Split(item, ",")
		if len(parts) != 2 {
			return "", nil, 0, ErrInvalidProof
		}
		pubHex := types_v2.NormalizeHex(parts[0])
		sigHex := types_v2.NormalizeHex(parts[1])
		if len(pubHex) != 64 || len(sigHex) != 128 {
			return "", nil, 0, ErrInvalidProof
		}
		if seen[pubHex] {
			return "", nil, 0, ErrDuplicateSigner
		}
		pubBytes, ok := signers[pubHex]
		if !ok || len(pubBytes) != 32 {
			return "", nil, 0, ErrUnauthorizedSign
		}
		sigBytes, err := hex.DecodeString(sigHex)
		if err != nil || len(sigBytes) != 64 {
			return "", nil, 0, ErrInvalidSignature
		}
		// Reject non-canonical RFC 8032 high-order S bits.
		if sigBytes[63]&0xe0 != 0 {
			return "", nil, 0, ErrInvalidSignature
		}
		if !ed25519.Verify(pubBytes, digest[:], sigBytes) {
			return "", nil, 0, ErrInvalidSignature
		}
		seen[pubHex] = true
		verified = append(verified, verifiedProofEntry{
			pubKeyHex: pubHex,
			pubBytes:  pubBytes,
			sigBytes:  sigBytes,
		})
	}

	if len(verified) < minRequired {
		return "", nil, 0, ErrInsufficientQuor
	}

	// Deterministic canonical ordering by ascending pubKeyHex so submission order never alters output.
	for i := 1; i < len(verified); i++ {
		key := verified[i]
		j := i - 1
		for j >= 0 && verified[j].pubKeyHex > key.pubKeyHex {
			verified[j+1] = verified[j]
			j--
		}
		verified[j+1] = key
	}

	outBuf := make([]byte, 0, len(VRFOutputDomainV1)+16+2+len(seed)+len(verified)*96)
	outBuf = append(outBuf, VRFOutputDomainV1...)
	var num8 [8]byte
	binary.BigEndian.PutUint64(num8[:], requestID)
	outBuf = append(outBuf, num8[:]...)
	binary.BigEndian.PutUint64(num8[:], uint64(requestHeight))
	outBuf = append(outBuf, num8[:]...)
	outBuf = appendLenPrefixed(outBuf, seed)
	for _, v := range verified {
		outBuf = append(outBuf, v.pubBytes...)
		outBuf = append(outBuf, v.sigBytes...)
	}

	outHash := sha256.Sum256(outBuf)
	outputHex := hex.EncodeToString(outHash[:])

	words := make([]uint64, numWords)
	var wordIn [33]byte
	copy(wordIn[:32], outHash[:])
	for i := uint8(0); i < numWords; i++ {
		wordIn[32] = i
		wh := sha256.Sum256(wordIn[:])
		words[i] = binary.BigEndian.Uint64(wh[:8])
	}

	return outputHex, words, len(verified), nil
}

// VerifyVRFProof performs stateless read-only verification and derives deterministic uint64 words.
func VerifyVRFProof(
	requestID uint64,
	seed, requester string,
	requestHeight int64,
	numWords uint8,
	packedProofs string,
) (string, []uint64, int, error) {
	return verifyVRFProofInternal(
		runtime.ChainID(),
		selfPkgPath,
		requestID,
		seed,
		requester,
		requestHeight,
		numWords,
		oracle_v2.GetThreshold(),
		packedProofs,
	)
}

func pushRecent(req *VRFRequest) {
	if len(recentReqs) >= MaxRecentHistory {
		oldest := recentReqs[0]
		recentReqs = recentReqs[1:]
		if oldest != nil {
			if _, stillActive := activeReqs[oldest.ID]; !stillActive {
				delete(byID, oldest.ID)
			}
		}
	}
	recentReqs = append(recentReqs, req)
}

func removeActiveOrder(id uint64) {
	for i, existing := range activeOrder {
		if existing == id {
			activeOrder = append(activeOrder[:i], activeOrder[i+1:]...)
			return
		}
	}
}

// --- Governance ---

// SetPaused allows Admin only to pause or unpause Astro VRF.
func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	paused = p
	chain.Emit("VRFPausedSet", "paused", strconv.FormatBool(p))
}

// EmergencyPause allows Admin or Guardian to halt VRF requests and fulfillments immediately.
func EmergencyPause(cur realm) {
	assertAdminOrGuardian(cur)
	paused = true
	chain.Emit("VRFEmergencyPaused", "by", cur.Previous().Address().String())
}

// SetConfig allows Admin to adjust confirmation delay and fulfillment timeout window (in blocks).
func SetConfig(cur realm, minConfirm, maxFulfill int64) {
	assertAdmin(cur)
	if minConfirm < 0 || minConfirm > MaxConfirmBlocks || maxFulfill <= minConfirm || maxFulfill > 10000 {
		panic(ErrInvalidConfig)
	}
	minConfirmBlocks = minConfirm
	maxFulfillBlocks = maxFulfill
	chain.Emit("VRFConfigUpdated", "min_confirm", strconv.FormatInt(minConfirm, 10), "max_fulfill", strconv.FormatInt(maxFulfill, 10))
}

// --- Consumer & Fulfiller Entrypoints ---

// RequestRandomWords registers a new verifiable randomness request bound to current block height.
func RequestRandomWords(cur realm, seed string, numWords uint8, memo string) uint64 {
	if isPausedState() {
		panic(ErrPaused)
	}
	if err := validateSeed(seed); err != nil {
		panic(err)
	}
	if numWords < 1 || numWords > MaxNumWords {
		panic(ErrInvalidNumWords)
	}
	if len(activeSignerLookup()) == 0 {
		panic(ErrNoActiveSigners)
	}
	if len(activeOrder) >= MaxActiveRequests {
		panic(ErrQueueFull)
	}

	thresh := oracle_v2.GetThreshold()
	if thresh < 1 {
		thresh = 1
	}

	nextRequestID++
	req := &VRFRequest{
		ID:            nextRequestID,
		Requester:     cur.Previous().Address(),
		Seed:          seed,
		Memo:          sanitizeMemo(memo),
		NumWords:      numWords,
		MinSigners:    thresh,
		RequestHeight: runtime.ChainHeight(),
		RequestTime:   time.Now().Unix(),
		Status:        "PENDING",
	}

	activeOrder = append(activeOrder, req.ID)
	activeReqs[req.ID] = req
	byID[req.ID] = req

	chain.Emit(
		"RandomnessRequested",
		"request_id", strconv.FormatUint(req.ID, 10),
		"requester", req.Requester.String(),
		"request_height", strconv.FormatInt(req.RequestHeight, 10),
		"num_words", strconv.Itoa(int(req.NumWords)),
	)
	return req.ID
}

// FulfillRandomWords verifies an M-of-N Ed25519 proof bundle and settles the request atomically.
func FulfillRandomWords(cur realm, requestID uint64, packedProofs string) string {
	_ = cur
	if isPausedState() {
		panic(ErrPaused)
	}
	req, ok := activeReqs[requestID]
	if !ok {
		panic(ErrRequestNotFound)
	}
	if req.Status != "PENDING" {
		panic(ErrNotPending)
	}

	height := runtime.ChainHeight()
	if height < req.RequestHeight+minConfirmBlocks {
		panic(ErrTooEarly)
	}
	if height > req.RequestHeight+maxFulfillBlocks {
		panic(ErrExpired)
	}

	outputHex, words, signerCount, err := verifyVRFProofInternal(
		runtime.ChainID(),
		selfPkgPath,
		req.ID,
		req.Seed,
		req.Requester.String(),
		req.RequestHeight,
		req.NumWords,
		req.MinSigners,
		packedProofs,
	)
	if err != nil {
		panic(err)
	}

	delete(activeReqs, requestID)
	removeActiveOrder(requestID)

	req.Status = "FULFILLED"
	req.OutputHex = outputHex
	req.Words = words
	req.FulfillHeight = height
	req.FulfillTime = time.Now().Unix()
	req.SignerCount = signerCount
	fulfilledCount++
	pushRecent(req)

	chain.Emit(
		"RandomnessFulfilled",
		"request_id", strconv.FormatUint(req.ID, 10),
		"output_hex", outputHex,
		"signer_count", strconv.Itoa(signerCount),
	)
	return outputHex
}

// CancelExpiredRequest deletes an expired PENDING request from active storage (refunding storage deposit).
func CancelExpiredRequest(cur realm, requestID uint64) {
	req, ok := activeReqs[requestID]
	if !ok {
		panic(ErrRequestNotFound)
	}
	if req.Status != "PENDING" {
		panic(ErrNotPending)
	}

	caller := cur.Previous().Address()
	height := runtime.ChainHeight()
	if caller != oracle_v2.Admin() && height <= req.RequestHeight+maxFulfillBlocks {
		panic(ErrNotExpired)
	}

	delete(activeReqs, requestID)
	removeActiveOrder(requestID)

	req.Status = "CANCELLED"
	req.FulfillHeight = height
	req.FulfillTime = time.Now().Unix()
	cancelledCount++
	pushRecent(req)

	chain.Emit("RandomnessCancelled", "request_id", strconv.FormatUint(req.ID, 10))
}

// --- Queries & Render ---

func writeJSONStr(b *strings.Builder, s string) {
	b.WriteByte('"')
	b.WriteString(types_v2.EscapeJSON(s))
	b.WriteByte('"')
}

func writeRequestJSON(b *strings.Builder, req *VRFRequest) {
	b.WriteString(`{"id":`)
	b.WriteString(strconv.FormatUint(req.ID, 10))
	b.WriteString(`,"requester":`)
	writeJSONStr(b, req.Requester.String())
	b.WriteString(`,"seed":`)
	writeJSONStr(b, req.Seed)
	b.WriteString(`,"memo":`)
	writeJSONStr(b, req.Memo)
	b.WriteString(`,"num_words":`)
	b.WriteString(strconv.Itoa(int(req.NumWords)))
	b.WriteString(`,"min_signers":`)
	b.WriteString(strconv.Itoa(req.MinSigners))
	b.WriteString(`,"request_height":`)
	b.WriteString(strconv.FormatInt(req.RequestHeight, 10))
	b.WriteString(`,"request_time":`)
	b.WriteString(strconv.FormatInt(req.RequestTime, 10))
	b.WriteString(`,"status":`)
	writeJSONStr(b, req.Status)
	b.WriteString(`,"output_hex":`)
	writeJSONStr(b, req.OutputHex)
	b.WriteString(`,"words":[`)
	for i, w := range req.Words {
		if i > 0 {
			b.WriteByte(',')
		}
		writeJSONStr(b, strconv.FormatUint(w, 10))
	}
	b.WriteString(`],"fulfill_height":`)
	b.WriteString(strconv.FormatInt(req.FulfillHeight, 10))
	b.WriteString(`,"fulfill_time":`)
	b.WriteString(strconv.FormatInt(req.FulfillTime, 10))
	b.WriteString(`,"signer_count":`)
	b.WriteString(strconv.Itoa(req.SignerCount))
	b.WriteByte('}')
}

// GetRequestJSON returns one active or recently settled VRF request as JSON.
func GetRequestJSON(requestID uint64) string {
	req, ok := byID[requestID]
	if !ok {
		return `{"found":false}`
	}
	var b strings.Builder
	b.WriteString(`{"found":true,"request":`)
	writeRequestJSON(&b, req)
	b.WriteByte('}')
	return b.String()
}

// ExportVRFJSON serializes VRF module state, active queue, and recent fulfilled history for vm/qeval.
func ExportVRFJSON() string {
	var b strings.Builder
	b.WriteString(`{"chain_id":`)
	writeJSONStr(&b, runtime.ChainID())
	b.WriteString(`,"realm_path":`)
	writeJSONStr(&b, selfPkgPath)
	b.WriteString(`,"paused":`)
	b.WriteString(strconv.FormatBool(isPausedState()))
	b.WriteString(`,"min_confirm_blocks":`)
	b.WriteString(strconv.FormatInt(minConfirmBlocks, 10))
	b.WriteString(`,"max_fulfill_blocks":`)
	b.WriteString(strconv.FormatInt(maxFulfillBlocks, 10))
	b.WriteString(`,"threshold":`)
	b.WriteString(strconv.Itoa(oracle_v2.GetThreshold()))
	b.WriteString(`,"signer_count":`)
	b.WriteString(strconv.Itoa(len(oracle_v2.ListSigners())))
	b.WriteString(`,"total_requests":`)
	b.WriteString(strconv.FormatUint(nextRequestID, 10))
	b.WriteString(`,"active_count":`)
	b.WriteString(strconv.Itoa(len(activeOrder)))
	b.WriteString(`,"fulfilled_count":`)
	b.WriteString(strconv.FormatUint(fulfilledCount, 10))
	b.WriteString(`,"cancelled_count":`)
	b.WriteString(strconv.FormatUint(cancelledCount, 10))

	b.WriteString(`,"active_requests":[`)
	for i := len(activeOrder) - 1; i >= 0; i-- {
		if i < len(activeOrder)-1 {
			b.WriteByte(',')
		}
		if req, ok := activeReqs[activeOrder[i]]; ok {
			writeRequestJSON(&b, req)
		}
	}

	b.WriteString(`],"recent_requests":[`)
	for i := len(recentReqs) - 1; i >= 0; i-- {
		if i < len(recentReqs)-1 {
			b.WriteByte(',')
		}
		writeRequestJSON(&b, recentReqs[i])
	}
	b.WriteString(`]}`)
	return b.String()
}

// Render presents a GnoWeb overview of Astro VRF queue and fulfilled randomness outcomes.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Astro VRF (Verifiable Threshold Randomness)\n\n")
	b.WriteString("- **Quorum:** " + strconv.Itoa(oracle_v2.GetThreshold()) + " / " + strconv.Itoa(len(oracle_v2.ListSigners())) + " Ed25519 signers\n")
	b.WriteString("- **Confirm Delay:** " + strconv.FormatInt(minConfirmBlocks, 10) + " blocks (Max window: " + strconv.FormatInt(maxFulfillBlocks, 10) + " blocks)\n")
	b.WriteString("- **Requests:** total=" + strconv.FormatUint(nextRequestID, 10) +
		", active=" + strconv.Itoa(len(activeOrder)) +
		", fulfilled=" + strconv.FormatUint(fulfilledCount, 10) + "\n\n")

	if len(activeOrder) > 0 {
		b.WriteString("## Active Pending Requests\n\n")
		b.WriteString("| ID | Height | Words | Seed | Memo |\n| :--- | :--- | :--- | :--- | :--- |\n")
		for i := len(activeOrder) - 1; i >= 0; i-- {
			if req, ok := activeReqs[activeOrder[i]]; ok {
				b.WriteString("| #" + strconv.FormatUint(req.ID, 10) +
					" | " + strconv.FormatInt(req.RequestHeight, 10) +
					" | " + strconv.Itoa(int(req.NumWords)) +
					" | `" + req.Seed + "`" +
					" | " + req.Memo + " |\n")
			}
		}
		b.WriteByte('\n')
	}

	if len(recentReqs) > 0 {
		b.WriteString("## Recent Fulfilled / Cancelled\n\n")
		b.WriteString("| ID | Status | Signers | Output Hash / First Word |\n| :--- | :--- | :--- | :--- |\n")
		for i := len(recentReqs) - 1; i >= 0; i-- {
			req := recentReqs[i]
			firstW := "-"
			if len(req.Words) > 0 {
				firstW = strconv.FormatUint(req.Words[0], 10)
			}
			b.WriteString("| #" + strconv.FormatUint(req.ID, 10) +
				" | " + req.Status +
				" | " + strconv.Itoa(req.SignerCount) +
				" | `" + firstW + "` |\n")
		}
	} else if len(activeOrder) == 0 {
		b.WriteString("_No VRF requests recorded yet._\n")
	}
	return b.String()
}

// Package functions implements Astro Functions: trust-minimized M-of-N Ed25519
// consensus attestations bridging HTTPS JSON Web2 APIs into Gno.land realms.
package functions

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
	FuncDomainV1             = "ASTRO_FUNC_V1"
	MaxActiveRequests        = 64
	MaxRecentHistory         = 32
	MaxURLLen                = 256
	MaxJSONPathLen           = 128
	MaxResultLen             = 256
	MaxMemoLen               = 96
	MaxAttestEntries         = 64
	DefaultMaxAgeSec         = int64(120)
	DefaultMaxFutureSkewSec  = int64(30)
	DefaultMaxSpreadSec      = int64(60)
	DefaultMaxFulfillBlocks  = int64(300)
)

var (
	ErrUnauthorized     = errors.New("astrooracle/functions: unauthorized caller")
	ErrPaused           = errors.New("astrooracle/functions: module or oracle paused")
	ErrInvalidURL       = errors.New("astrooracle/functions: url must be https:// without whitespace and 9..256 chars")
	ErrInvalidJSONPath  = errors.New("astrooracle/functions: jsonPath must be 1..128 printable chars")
	ErrInvalidValueType = errors.New("astrooracle/functions: valueType must be STRING, UINT64, INT64, or BOOL")
	ErrInvalidResult    = errors.New("astrooracle/functions: result value incompatible with declared valueType or length")
	ErrInvalidHTTPCode  = errors.New("astrooracle/functions: httpStatus must be 100..599")
	ErrInvalidConfig    = errors.New("astrooracle/functions: invalid age, spread, or fulfill window config")
	ErrNoActiveSigners  = errors.New("astrooracle/functions: oracle_v2 has zero active signers")
	ErrQueueFull        = errors.New("astrooracle/functions: active Functions request queue full")
	ErrRequestNotFound  = errors.New("astrooracle/functions: request not found")
	ErrNotPending       = errors.New("astrooracle/functions: request is not pending")
	ErrExpired          = errors.New("astrooracle/functions: request fulfill window expired")
	ErrNotExpired       = errors.New("astrooracle/functions: request not yet expired")
	ErrInvalidAttest    = errors.New("astrooracle/functions: invalid packed attestation format")
	ErrDuplicateSigner  = errors.New("astrooracle/functions: duplicate signer in attestation")
	ErrUnauthorizedSign = errors.New("astrooracle/functions: unauthorized signer")
	ErrInvalidSignature = errors.New("astrooracle/functions: invalid or non-canonical ed25519 signature")
	ErrStaleAttest      = errors.New("astrooracle/functions: attestation timestamp exceeded maxAge")
	ErrFutureAttest     = errors.New("astrooracle/functions: attestation timestamp exceeded maxFutureSkew")
	ErrSpreadTooWide    = errors.New("astrooracle/functions: attestation timestamps spread exceeded maxSpread")
	ErrInsufficientQuor = errors.New("astrooracle/functions: insufficient valid signer quorum")
)

// FunctionRequest tracks one Web2 HTTPS JSON request from PENDING -> FULFILLED / CANCELLED.
type FunctionRequest struct {
	ID            uint64
	Requester     address
	URL           string
	JSONPath      string
	ValueType     string // STRING | UINT64 | INT64 | BOOL
	Memo          string
	MinSigners    int
	RequestHeight int64
	RequestTime   int64
	Status        string // PENDING | FULFILLED | CANCELLED
	HTTPStatus    uint16
	ResultValue   string
	FulfillTime   int64
	FulfillHeight int64
	SignerCount   int
}

var (
	selfPkgPath      string
	paused           bool
	maxAgeSec        int64
	maxFutureSkewSec int64
	maxSpreadSec     int64
	maxFulfillBlocks int64

	nextRequestID  uint64
	fulfilledCount uint64
	cancelledCount uint64

	activeOrder []uint64
	activeReqs  map[uint64]*FunctionRequest
	recentReqs  []*FunctionRequest
	byID        map[uint64]*FunctionRequest
)

func init(cur realm) {
	selfPkgPath = cur.PkgPath()
	maxAgeSec = DefaultMaxAgeSec
	maxFutureSkewSec = DefaultMaxFutureSkewSec
	maxSpreadSec = DefaultMaxSpreadSec
	maxFulfillBlocks = DefaultMaxFulfillBlocks
	activeReqs = make(map[uint64]*FunctionRequest)
	byID = make(map[uint64]*FunctionRequest)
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
		panic("astrooracle/functions: string exceeds uint16 length prefix")
	}
	var lenBuf [2]byte
	binary.BigEndian.PutUint16(lenBuf[:], uint16(len(s)))
	dst = append(dst, lenBuf[:]...)
	return append(dst, s...)
}

// EncodeFuncPayload produces the exact domain-separated binary message signed by validators.
func EncodeFuncPayload(
	chainID, realmPath string,
	requestID uint64,
	url, jsonPath, valueType string,
	httpStatus uint16,
	resultValue string,
	timestamp int64,
) []byte {
	total := len(FuncDomainV1) + 2 + len(chainID) + 2 + len(realmPath) + 8 +
		2 + len(url) + 2 + len(jsonPath) + 2 + len(valueType) + 2 + 2 + len(resultValue) + 8
	buf := make([]byte, 0, total)
	buf = append(buf, FuncDomainV1...)
	buf = appendLenPrefixed(buf, chainID)
	buf = appendLenPrefixed(buf, realmPath)

	var num8 [8]byte
	binary.BigEndian.PutUint64(num8[:], requestID)
	buf = append(buf, num8[:]...)

	buf = appendLenPrefixed(buf, url)
	buf = appendLenPrefixed(buf, jsonPath)
	buf = appendLenPrefixed(buf, valueType)

	var code2 [2]byte
	binary.BigEndian.PutUint16(code2[:], httpStatus)
	buf = append(buf, code2[:]...)

	buf = appendLenPrefixed(buf, resultValue)
	binary.BigEndian.PutUint64(num8[:], uint64(timestamp))
	buf = append(buf, num8[:]...)
	return buf
}

func validateHTTPSURL(raw string) (string, error) {
	u := strings.TrimSpace(raw)
	if len(u) <= len("https://") || len(u) > MaxURLLen {
		return "", ErrInvalidURL
	}
	if !strings.HasPrefix(strings.ToLower(u), "https://") {
		return "", ErrInvalidURL
	}
	for i := 0; i < len(u); i++ {
		c := u[i]
		if c <= 0x20 || c == 0x7f {
			return "", ErrInvalidURL
		}
	}
	return u, nil
}

func validateJSONPath(raw string) (string, error) {
	p := strings.TrimSpace(raw)
	if len(p) == 0 || len(p) > MaxJSONPathLen {
		return "", ErrInvalidJSONPath
	}
	for i := 0; i < len(p); i++ {
		c := p[i]
		if c < 0x20 || c == 0x7f {
			return "", ErrInvalidJSONPath
		}
	}
	return p, nil
}

func normalizeValueType(raw string) (string, error) {
	t := strings.ToUpper(strings.TrimSpace(raw))
	switch t {
	case "STRING", "UINT64", "INT64", "BOOL":
		return t, nil
	default:
		return "", ErrInvalidValueType
	}
}

func validateTypedResult(valueType, resultValue string) error {
	if len(resultValue) > MaxResultLen {
		return ErrInvalidResult
	}
	switch valueType {
	case "STRING":
		return nil
	case "UINT64":
		_, err := strconv.ParseUint(resultValue, 10, 64)
		if err != nil {
			return ErrInvalidResult
		}
		return nil
	case "INT64":
		_, err := strconv.ParseInt(resultValue, 10, 64)
		if err != nil {
			return ErrInvalidResult
		}
		return nil
	case "BOOL":
		if resultValue != "true" && resultValue != "false" {
			return ErrInvalidResult
		}
		return nil
	default:
		return ErrInvalidValueType
	}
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

func medianInt64(vals []int64) int64 {
	cp := make([]int64, len(vals))
	copy(cp, vals)
	for i := 1; i < len(cp); i++ {
		key := cp[i]
		j := i - 1
		for j >= 0 && cp[j] > key {
			cp[j+1] = cp[j]
			j--
		}
		cp[j+1] = key
	}
	n := len(cp)
	if n == 0 {
		return 0
	}
	if n%2 == 1 {
		return cp[n/2]
	}
	return cp[n/2-1] + (cp[n/2]-cp[n/2-1])/2
}

func verifyAttestationsInternal(
	chainID, realmPath string,
	requestID uint64,
	url, jsonPath, valueType string,
	httpStatus uint16,
	resultValue, packedAttestations string,
	minRequired int,
	nowSec int64,
) (int, int64, error) {
	if _, err := validateHTTPSURL(url); err != nil {
		return 0, 0, err
	}
	if _, err := validateJSONPath(jsonPath); err != nil {
		return 0, 0, err
	}
	normType, err := normalizeValueType(valueType)
	if err != nil {
		return 0, 0, err
	}
	if httpStatus < 100 || httpStatus > 599 {
		return 0, 0, ErrInvalidHTTPCode
	}
	if httpStatus >= 200 && httpStatus < 300 {
		if err := validateTypedResult(normType, resultValue); err != nil {
			return 0, 0, err
		}
	} else if len(resultValue) > MaxResultLen {
		return 0, 0, ErrInvalidResult
	}

	packedAttestations = strings.TrimSpace(packedAttestations)
	if packedAttestations == "" {
		return 0, 0, ErrInvalidAttest
	}
	items := strings.Split(packedAttestations, ";")
	if len(items) == 0 || len(items) > MaxAttestEntries {
		return 0, 0, ErrInvalidAttest
	}

	signers := activeSignerLookup()
	if len(signers) == 0 {
		return 0, 0, ErrNoActiveSigners
	}
	if minRequired < 1 {
		minRequired = oracle_v2.GetThreshold()
	}
	if minRequired < 1 {
		minRequired = 1
	}

	seen := make(map[string]bool, len(items))
	timestamps := make([]int64, 0, len(items))
	var minTs, maxTs int64

	for i, item := range items {
		item = strings.TrimSpace(item)
		if item == "" {
			return 0, 0, ErrInvalidAttest
		}
		parts := strings.Split(item, ",")
		if len(parts) != 3 {
			return 0, 0, ErrInvalidAttest
		}
		ts, err := strconv.ParseInt(strings.TrimSpace(parts[0]), 10, 64)
		if err != nil || ts <= 0 {
			return 0, 0, ErrInvalidAttest
		}
		if maxAgeSec > 0 && nowSec-ts > maxAgeSec {
			return 0, 0, ErrStaleAttest
		}
		if ts > nowSec+maxFutureSkewSec {
			return 0, 0, ErrFutureAttest
		}

		pubHex := types_v2.NormalizeHex(parts[1])
		sigHex := types_v2.NormalizeHex(parts[2])
		if len(pubHex) != 64 || len(sigHex) != 128 {
			return 0, 0, ErrInvalidAttest
		}
		if seen[pubHex] {
			return 0, 0, ErrDuplicateSigner
		}
		pubBytes, ok := signers[pubHex]
		if !ok || len(pubBytes) != 32 {
			return 0, 0, ErrUnauthorizedSign
		}
		sigBytes, err := hex.DecodeString(sigHex)
		if err != nil || len(sigBytes) != 64 {
			return 0, 0, ErrInvalidSignature
		}
		if sigBytes[63]&0xe0 != 0 {
			return 0, 0, ErrInvalidSignature
		}

		digest := sha256.Sum256(EncodeFuncPayload(chainID, realmPath, requestID, url, jsonPath, normType, httpStatus, resultValue, ts))
		if !ed25519.Verify(pubBytes, digest[:], sigBytes) {
			return 0, 0, ErrInvalidSignature
		}

		seen[pubHex] = true
		timestamps = append(timestamps, ts)
		if i == 0 || ts < minTs {
			minTs = ts
		}
		if i == 0 || ts > maxTs {
			maxTs = ts
		}
	}

	if maxTs-minTs > maxSpreadSec {
		return 0, 0, ErrSpreadTooWide
	}
	if len(timestamps) < minRequired {
		return 0, 0, ErrInsufficientQuor
	}
	return len(timestamps), medianInt64(timestamps), nil
}

// VerifyFunctionAttestation performs stateless verification of an M-of-N HTTPS JSON consensus attestation.
func VerifyFunctionAttestation(
	requestID uint64,
	url, jsonPath, valueType string,
	httpStatus uint16,
	resultValue, packedAttestations string,
	nowSec int64,
) (int, int64, error) {
	if nowSec <= 0 {
		nowSec = time.Now().Unix()
	}
	return verifyAttestationsInternal(
		runtime.ChainID(),
		selfPkgPath,
		requestID,
		url,
		jsonPath,
		valueType,
		httpStatus,
		resultValue,
		packedAttestations,
		oracle_v2.GetThreshold(),
		nowSec,
	)
}

func pushRecent(req *FunctionRequest) {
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

// SetPaused allows Admin only to pause or unpause Astro Functions.
func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	paused = p
	chain.Emit("FunctionsPausedSet", "paused", strconv.FormatBool(p))
}

// EmergencyPause allows Admin or Guardian to halt Functions requests and fulfillments.
func EmergencyPause(cur realm) {
	assertAdminOrGuardian(cur)
	paused = true
	chain.Emit("FunctionsEmergencyPaused", "by", cur.Previous().Address().String())
}

// SetConfig adjusts max observation age, future skew, timestamp spread, and fulfill block window.
func SetConfig(cur realm, newMaxAgeSec, newMaxFutureSkewSec, newMaxSpreadSec, newMaxFulfillBlocks int64) {
	assertAdmin(cur)
	if newMaxAgeSec <= 0 || newMaxFutureSkewSec < 0 || newMaxSpreadSec <= 0 || newMaxFulfillBlocks <= 0 {
		panic(ErrInvalidConfig)
	}
	maxAgeSec = newMaxAgeSec
	maxFutureSkewSec = newMaxFutureSkewSec
	maxSpreadSec = newMaxSpreadSec
	maxFulfillBlocks = newMaxFulfillBlocks
	chain.Emit("FunctionsConfigUpdated", "max_age", strconv.FormatInt(newMaxAgeSec, 10), "max_spread", strconv.FormatInt(newMaxSpreadSec, 10))
}

// --- Consumer & Fulfiller Entrypoints ---

// SendRequest queues an on-chain request for an M-of-N attested HTTPS JSON value.
func SendRequest(cur realm, url, jsonPath, valueType, memo string) uint64 {
	if isPausedState() {
		panic(ErrPaused)
	}
	cleanURL, err := validateHTTPSURL(url)
	if err != nil {
		panic(err)
	}
	cleanPath, err := validateJSONPath(jsonPath)
	if err != nil {
		panic(err)
	}
	normType, err := normalizeValueType(valueType)
	if err != nil {
		panic(err)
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
	req := &FunctionRequest{
		ID:            nextRequestID,
		Requester:     cur.Previous().Address(),
		URL:           cleanURL,
		JSONPath:      cleanPath,
		ValueType:     normType,
		Memo:          sanitizeMemo(memo),
		MinSigners:    thresh,
		RequestHeight: runtime.ChainHeight(),
		RequestTime:   time.Now().Unix(),
		Status:        "PENDING",
	}

	activeOrder = append(activeOrder, req.ID)
	activeReqs[req.ID] = req
	byID[req.ID] = req

	chain.Emit(
		"FunctionRequestSent",
		"request_id", strconv.FormatUint(req.ID, 10),
		"requester", req.Requester.String(),
		"url", cleanURL,
		"value_type", normType,
	)
	return req.ID
}

// FulfillRequest verifies M-of-N attestations for requestID and commits the typed result into recent history.
func FulfillRequest(cur realm, requestID uint64, httpStatus uint16, resultValue, packedAttestations string) {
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
	if height > req.RequestHeight+maxFulfillBlocks {
		panic(ErrExpired)
	}

	nowSec := time.Now().Unix()
	signerCount, medianTs, err := verifyAttestationsInternal(
		runtime.ChainID(),
		selfPkgPath,
		req.ID,
		req.URL,
		req.JSONPath,
		req.ValueType,
		httpStatus,
		resultValue,
		packedAttestations,
		req.MinSigners,
		nowSec,
	)
	if err != nil {
		panic(err)
	}

	delete(activeReqs, requestID)
	removeActiveOrder(requestID)

	req.Status = "FULFILLED"
	req.HTTPStatus = httpStatus
	req.ResultValue = resultValue
	req.FulfillTime = medianTs
	req.FulfillHeight = height
	req.SignerCount = signerCount
	fulfilledCount++
	pushRecent(req)

	chain.Emit(
		"FunctionRequestFulfilled",
		"request_id", strconv.FormatUint(req.ID, 10),
		"http_status", strconv.Itoa(int(httpStatus)),
		"signer_count", strconv.Itoa(signerCount),
	)
}

// CancelExpiredRequest deletes an expired PENDING request from active storage.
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

	chain.Emit("FunctionRequestCancelled", "request_id", strconv.FormatUint(req.ID, 10))
}

// --- Queries & Render ---

func writeJSONStr(b *strings.Builder, s string) {
	b.WriteByte('"')
	b.WriteString(types_v2.EscapeJSON(s))
	b.WriteByte('"')
}

func writeRequestJSON(b *strings.Builder, req *FunctionRequest) {
	b.WriteString(`{"id":`)
	b.WriteString(strconv.FormatUint(req.ID, 10))
	b.WriteString(`,"requester":`)
	writeJSONStr(b, req.Requester.String())
	b.WriteString(`,"url":`)
	writeJSONStr(b, req.URL)
	b.WriteString(`,"json_path":`)
	writeJSONStr(b, req.JSONPath)
	b.WriteString(`,"value_type":`)
	writeJSONStr(b, req.ValueType)
	b.WriteString(`,"memo":`)
	writeJSONStr(b, req.Memo)
	b.WriteString(`,"min_signers":`)
	b.WriteString(strconv.Itoa(req.MinSigners))
	b.WriteString(`,"request_height":`)
	b.WriteString(strconv.FormatInt(req.RequestHeight, 10))
	b.WriteString(`,"request_time":`)
	b.WriteString(strconv.FormatInt(req.RequestTime, 10))
	b.WriteString(`,"status":`)
	writeJSONStr(b, req.Status)
	b.WriteString(`,"http_status":`)
	b.WriteString(strconv.Itoa(int(req.HTTPStatus)))
	b.WriteString(`,"result_value":`)
	writeJSONStr(b, req.ResultValue)
	b.WriteString(`,"fulfill_time":`)
	b.WriteString(strconv.FormatInt(req.FulfillTime, 10))
	b.WriteString(`,"fulfill_height":`)
	b.WriteString(strconv.FormatInt(req.FulfillHeight, 10))
	b.WriteString(`,"signer_count":`)
	b.WriteString(strconv.Itoa(req.SignerCount))
	b.WriteByte('}')
}

// GetResultJSON returns one active or recent Functions request as JSON.
func GetResultJSON(requestID uint64) string {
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

// ExportFunctionsJSON serializes Astro Functions state, queue, and recent attestations for vm/qeval.
func ExportFunctionsJSON() string {
	var b strings.Builder
	b.WriteString(`{"chain_id":`)
	writeJSONStr(&b, runtime.ChainID())
	b.WriteString(`,"realm_path":`)
	writeJSONStr(&b, selfPkgPath)
	b.WriteString(`,"paused":`)
	b.WriteString(strconv.FormatBool(isPausedState()))
	b.WriteString(`,"max_age_sec":`)
	b.WriteString(strconv.FormatInt(maxAgeSec, 10))
	b.WriteString(`,"max_spread_sec":`)
	b.WriteString(strconv.FormatInt(maxSpreadSec, 10))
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

// Render presents a GnoWeb summary of Astro Functions Web2 consensus requests and results.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Astro Functions (Consensus HTTPS JSON Bridge)\n\n")
	b.WriteString("- **Quorum:** " + strconv.Itoa(oracle_v2.GetThreshold()) + " / " + strconv.Itoa(len(oracle_v2.ListSigners())) + " Ed25519 signers\n")
	b.WriteString("- **Attestation Window:** maxAge=" + strconv.FormatInt(maxAgeSec, 10) + "s, maxSpread=" + strconv.FormatInt(maxSpreadSec, 10) + "s\n")
	b.WriteString("- **Requests:** total=" + strconv.FormatUint(nextRequestID, 10) +
		", active=" + strconv.Itoa(len(activeOrder)) +
		", fulfilled=" + strconv.FormatUint(fulfilledCount, 10) + "\n\n")

	if len(activeOrder) > 0 {
		b.WriteString("## Active Pending Requests\n\n")
		b.WriteString("| ID | Type | URL | JSONPath |\n| :--- | :--- | :--- | :--- |\n")
		for i := len(activeOrder) - 1; i >= 0; i-- {
			if req, ok := activeReqs[activeOrder[i]]; ok {
				b.WriteString("| #" + strconv.FormatUint(req.ID, 10) +
					" | " + req.ValueType +
					" | `" + req.URL + "`" +
					" | `" + req.JSONPath + "` |\n")
			}
		}
		b.WriteByte('\n')
	}

	if len(recentReqs) > 0 {
		b.WriteString("## Recent Fulfilled / Cancelled\n\n")
		b.WriteString("| ID | Status | HTTP | Type | Result |\n| :--- | :--- | :--- | :--- | :--- |\n")
		for i := len(recentReqs) - 1; i >= 0; i-- {
			req := recentReqs[i]
			b.WriteString("| #" + strconv.FormatUint(req.ID, 10) +
				" | " + req.Status +
				" | " + strconv.Itoa(int(req.HTTPStatus)) +
				" | " + req.ValueType +
				" | `" + req.ResultValue + "` |\n")
		}
	} else if len(activeOrder) == 0 {
		b.WriteString("_No Astro Functions requests recorded yet._\n")
	}
	return b.String()
}

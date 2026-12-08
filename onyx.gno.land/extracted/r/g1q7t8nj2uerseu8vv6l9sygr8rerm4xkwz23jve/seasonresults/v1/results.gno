package seasonresults

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	seasoncodec "gno.land/p/g1q7t8nj2uerseu8vv6l9sygr8rerm4xkwz23jve/seasoncodec/v1"
)

const (
	StatusOpen   = "open"
	StatusSealed = "sealed"
	StatusPruned = "pruned"

	DefaultGraceBlocks = int64(120)
	MaxEpochInt64      = int64(1<<63 - 1)
)

type epochMeta struct {
	status            string
	count             int
	rootHex           string
	sealedHeight      int64
	pruneAfter        int64
	manifestDigestHex string
	prunedHeight      int64
}

var (
	operator    address
	producer    string
	chainID     string
	graceBlocks int64 = DefaultGraceBlocks

	epochs       []epochMeta
	payload      [][]byte
	payloadEpoch int64
)

// init records the deploying user as the league operator and pins the
// producer identity and chain domain for every record this realm emits.
func init(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("seasonresults: deploy must be a direct user call")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("seasonresults: deploy must not attach coins")
	}
	operator = cur.Previous().Address()
	producer = cur.PkgPath()
	chainID = runtime.ChainID()
}

func assertOperator(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("seasonresults: operator must be called directly by a user account")
	}
	if cur.Previous().Address() != operator {
		panic("seasonresults: caller is not the operator")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("seasonresults: coin attachment is not accepted")
	}
}

func epochAt(epoch int64) (epochMeta, bool) {
	if epoch < 1 || epoch > int64(len(epochs)) {
		return epochMeta{}, false
	}
	return epochs[int(epoch-1)], true
}

func setEpochAt(epoch int64, meta epochMeta) {
	epochs[int(epoch-1)] = meta
}

func Open(cur realm) int64 {
	assertOperator(cur)
	if len(epochs) != 0 {
		last := epochs[len(epochs)-1]
		if last.status != StatusPruned {
			panic("seasonresults: previous epoch must be pruned before opening a new round")
		}
	}
	if int64(len(epochs)) >= MaxEpochInt64 {
		panic("seasonresults: epoch overflow")
	}
	next := int64(len(epochs)) + 1
	epochs = append(epochs, epochMeta{status: StatusOpen})
	payload = nil
	payloadEpoch = next
	return next
}

func Append(cur realm, epoch int64, matchID string, playerA address, playerB address, outcome int) int {
	assertOperator(cur)
	meta, ok := epochAt(epoch)
	if !ok {
		panic("seasonresults: epoch does not exist")
	}
	if meta.status != StatusOpen {
		panic("seasonresults: epoch is not open")
	}
	if meta.count >= seasoncodec.MaxLeafCount || len(payload) >= seasoncodec.MaxLeafCount {
		panic("seasonresults: epoch already has 32 records")
	}
	if payloadEpoch != epoch || len(payload) != meta.count {
		panic("seasonresults: epoch payload is unavailable")
	}
	if outcome < 1 || outcome > 3 {
		panic("seasonresults: outcome must be 1, 2, or 3")
	}

	ordinal := len(payload)
	record := seasoncodec.Record{
		ChainID:  chainID,
		Producer: producer,
		Epoch:    uint64(epoch),
		Ordinal:  uint8(ordinal),
		MatchID:  matchID,
		PlayerA:  playerA,
		PlayerB:  playerB,
		Outcome:  uint8(outcome),
	}
	raw, err := seasoncodec.EncodeRecord(record)
	if err != nil {
		panic("seasonresults: invalid record: " + err.Error())
	}
	for _, existing := range payload {
		prev, err := seasoncodec.DecodeRecord(existing)
		if err != nil {
			panic("seasonresults: stored record is corrupt: " + err.Error())
		}
		if prev.MatchID == matchID {
			panic("seasonresults: duplicate match_id in epoch")
		}
	}

	payload = append(payload, raw)
	meta.count = len(payload)
	setEpochAt(epoch, meta)
	return ordinal
}

func Seal(cur realm, epoch int64) string {
	assertOperator(cur)
	meta, ok := epochAt(epoch)
	if !ok {
		panic("seasonresults: epoch does not exist")
	}
	if meta.status != StatusOpen {
		panic("seasonresults: epoch is not open")
	}
	if payloadEpoch != epoch || len(payload) != meta.count {
		panic("seasonresults: epoch payload is unavailable")
	}
	if meta.count < 1 {
		panic("seasonresults: cannot seal an empty epoch")
	}
	root, err := seasoncodec.ComputeRoot(payload)
	if err != nil {
		panic("seasonresults: cannot compute root: " + err.Error())
	}
	if graceBlocks <= 0 {
		panic("seasonresults: graceBlocks must be positive")
	}
	height := runtime.ChainHeight()
	if height < 0 || height > MaxEpochInt64-graceBlocks {
		panic("seasonresults: prune_after overflow")
	}
	rootHex := seasoncodec.EncodeHex(root)
	meta.status = StatusSealed
	meta.rootHex = rootHex
	meta.sealedHeight = height
	meta.pruneAfter = height + graceBlocks
	setEpochAt(epoch, meta)
	chain.Emit("RoundSealed",
		"epoch", strconv.FormatInt(epoch, 10),
		"root", rootHex,
		"count", strconv.Itoa(meta.count),
	)
	return rootHex
}

func ConfirmExport(cur realm, epoch int64, rootHex, manifestDigestHex string) {
	assertOperator(cur)
	meta, ok := epochAt(epoch)
	if !ok {
		panic("seasonresults: epoch does not exist")
	}
	if meta.status != StatusSealed {
		panic("seasonresults: epoch is not sealed")
	}
	decodeFixedHex32(rootHex, "root")
	decodeFixedHex32(manifestDigestHex, "manifest digest")
	if rootHex != meta.rootHex {
		panic("seasonresults: root does not match sealed root")
	}
	if meta.manifestDigestHex == "" {
		meta.manifestDigestHex = manifestDigestHex
		setEpochAt(epoch, meta)
		chain.Emit("ArchiveExportConfirmed",
			"epoch", strconv.FormatInt(epoch, 10),
			"digest", manifestDigestHex,
		)
		return
	}
	if meta.manifestDigestHex != manifestDigestHex {
		panic("seasonresults: manifest digest already confirmed with a different value")
	}
}

func Prune(cur realm, epoch int64) {
	assertOperator(cur)
	meta, ok := epochAt(epoch)
	if !ok {
		panic("seasonresults: epoch does not exist")
	}
	if meta.status == StatusPruned {
		panic("seasonresults: epoch is already pruned")
	}
	if meta.status != StatusSealed {
		panic("seasonresults: epoch is not sealed")
	}
	if meta.manifestDigestHex == "" {
		panic("seasonresults: export must be confirmed before prune")
	}
	height := runtime.ChainHeight()
	if height < meta.pruneAfter {
		panic("seasonresults: prune height not reached")
	}
	if payloadEpoch != epoch {
		panic("seasonresults: epoch payload is unavailable")
	}

	payload = nil
	payloadEpoch = 0
	meta.status = StatusPruned
	meta.prunedHeight = height
	setEpochAt(epoch, meta)
	chain.Emit("RoundPruned",
		"epoch", strconv.FormatInt(epoch, 10),
		"root", meta.rootHex,
	)
}

func VerifyResult(epoch int64, ordinal int, recordHex, proofHex string) bool {
	meta, ok := epochAt(epoch)
	if !ok || (meta.status != StatusSealed && meta.status != StatusPruned) {
		return false
	}
	if meta.count < 1 || meta.count > seasoncodec.MaxLeafCount {
		return false
	}
	if ordinal < 0 || ordinal >= meta.count {
		return false
	}
	root, err := seasoncodec.DecodeHexMax(meta.rootHex, 32, "root")
	if err != nil || len(root) != 32 {
		return false
	}
	record, err := seasoncodec.DecodeRecordHex(recordHex)
	if err != nil {
		return false
	}
	if err := seasoncodec.ValidateRecordDomain(record, chainID, producer, uint64(epoch), uint8(ordinal)); err != nil {
		return false
	}
	recordBytes, err := seasoncodec.DecodeHexMax(recordHex, seasoncodec.MaxRecordBytes, "record")
	if err != nil {
		return false
	}
	proof, err := seasoncodec.DecodeHexMax(proofHex, seasoncodec.MaxProofBytes, "proof")
	if err != nil {
		return false
	}
	ok, err = seasoncodec.VerifyRecordProof(root, recordBytes, ordinal, meta.count, proof)
	if err != nil {
		return false
	}
	return ok
}

func decodeFixedHex32(value, name string) []byte {
	b, err := seasoncodec.DecodeHexMax(value, 32, name)
	if err != nil || len(b) != 32 {
		panic("seasonresults: invalid " + name)
	}
	return b
}

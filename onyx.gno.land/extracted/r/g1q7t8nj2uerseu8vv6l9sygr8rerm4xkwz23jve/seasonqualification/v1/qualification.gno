package seasonqualification

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"

	seasoncodec "gno.land/p/g1q7t8nj2uerseu8vv6l9sygr8rerm4xkwz23jve/seasoncodec/v1"
	seasonresults "gno.land/r/g1q7t8nj2uerseu8vv6l9sygr8rerm4xkwz23jve/seasonresults/v1"
)

const (
	// ResultsPackage is the pinned producer this realm verifies against.
	ResultsPackage = "gno.land/r/g1q7t8nj2uerseu8vv6l9sygr8rerm4xkwz23jve/seasonresults/v1"
	MaxEpoch       = int64(1<<63 - 1)
)

var claims map[string]bool

func init() {
	claims = make(map[string]bool)
}

func claimKey(destination int64, player address) string {
	return strconv.FormatInt(destination, 10) + ":" + string(player)
}

// Claim records one qualification pass for the calling user after verifying
// their winning record against the pinned results producer.
func Claim(cur realm, sourceEpoch int64, ordinal int, recordHex, proofHex string) int64 {
	if !cur.Previous().IsUserCall() {
		panic("seasonqualification: claim must be called directly by a user account")
	}
	caller := cur.Previous().Address()
	if len(unsafe.OriginSend()) != 0 {
		panic("seasonqualification: coin attachment is not accepted")
	}
	if sourceEpoch < 1 {
		panic("seasonqualification: source epoch out of range")
	}
	if sourceEpoch == MaxEpoch {
		panic("seasonqualification: destination epoch overflow")
	}
	destination := sourceEpoch + 1

	if ordinal < 0 || ordinal > seasoncodec.MaxLeafCount-1 {
		panic("seasonqualification: ordinal out of range")
	}
	if !seasonresults.VerifyResult(sourceEpoch, ordinal, recordHex, proofHex) {
		panic("seasonqualification: result proof does not verify")
	}
	record, err := seasoncodec.DecodeRecordHex(recordHex)
	if err != nil {
		panic("seasonqualification: invalid record: " + err.Error())
	}

	var winner address
	switch record.Outcome {
	case seasoncodec.OutcomePlayerAWin:
		winner = record.PlayerA
	case seasoncodec.OutcomePlayerBWin:
		winner = record.PlayerB
	case seasoncodec.OutcomeDraw:
		panic("seasonqualification: a draw does not qualify")
	default:
		panic("seasonqualification: invalid outcome")
	}
	if winner != caller {
		panic("seasonqualification: caller is not the winning player")
	}

	key := claimKey(destination, caller)
	if claims[key] {
		panic("seasonqualification: qualification already claimed")
	}
	claims[key] = true
	chain.Emit("QualificationClaimed",
		"source", strconv.FormatInt(sourceEpoch, 10),
		"destination", strconv.FormatInt(destination, 10),
		"account", string(caller),
	)
	return destination
}

// Qualified reports whether a player already holds a pass for destination.
func Qualified(destination int64, player address) bool {
	if destination < 1 {
		return false
	}
	return claims[claimKey(destination, player)]
}

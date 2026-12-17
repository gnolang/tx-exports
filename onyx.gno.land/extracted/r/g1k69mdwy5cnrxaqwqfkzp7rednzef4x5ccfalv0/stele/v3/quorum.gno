package stele

import "gno.land/p/g1k69mdwy5cnrxaqwqfkzp7rednzef4x5ccfalv0/stele/attest"

// The realm controls quorum parameters, never the receipt submitter.
var quorumK = 3
var quorumN = 5

func verifyQuorum(digest [32]byte, attestations []byte) bool {
	return attest.VerifyQuorum(digest, attestations, quorumK, quorumN, isActiveWitness)
}

func isActiveWitness(pubkey [32]byte) bool {
	witness, exists := GetWitness(pubkey)
	return exists && witness.WithdrawAfter == 0
}

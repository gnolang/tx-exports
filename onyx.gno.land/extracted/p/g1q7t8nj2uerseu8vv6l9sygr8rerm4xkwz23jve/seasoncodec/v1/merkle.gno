package seasoncodec

import "crypto/merkle"

func EncodeMerkleInput(records [][]byte) ([]byte, error) {
	if len(records) == 0 || len(records) > MaxLeafCount {
		return nil, errf("invalid record count")
	}
	// [4-byte BE count][4-byte BE len][data]...
	out := make([]byte, 0, 4+len(records)*4)
	out = appendU32(out, uint32(len(records)))
	for i, r := range records {
		if len(r) == 0 || len(r) > MaxRecordBytes {
			return nil, errf("invalid record length")
		}
		// Ensure ordinal matches index by validating decoded ordinal? Caller can do.
		_ = i
		out = appendU32(out, uint32(len(r)))
		out = append(out, r...)
	}
	return out, nil
}

func ComputeRoot(records [][]byte) ([]byte, error) {
	enc, err := EncodeMerkleInput(records)
	if err != nil {
		return nil, err
	}
	root := merkle.HashFromByteSlices(enc)
	if len(root) != 32 {
		return nil, errf("unexpected root length")
	}
	return root, nil
}

func VerifyRecordProof(root []byte, record []byte, ordinal int, count int, proof []byte) (bool, error) {
	if len(root) != 32 {
		return false, errf("invalid root length")
	}
	if count < 1 || count > MaxLeafCount {
		return false, errf("invalid count")
	}
	if ordinal < 0 || ordinal >= count {
		return false, errf("invalid ordinal")
	}
	if len(record) == 0 || len(record) > MaxRecordBytes {
		return false, errf("invalid record length")
	}
	if len(proof)%32 != 0 {
		return false, errf("invalid proof length")
	}
	if len(proof) > MaxProofBytes {
		return false, errf("proof too large")
	}
	// Empty proof is valid only for single-leaf tree.
	if count == 1 && len(proof) != 0 {
		return false, errf("singleton proof must be empty")
	}
	expected := expectedProofLen(ordinal, count)
	if len(proof) != expected*32 {
		return false, errf("wrong proof sibling count")
	}
	ok := merkle.VerifySimpleProof(root, record, ordinal, count, proof)
	return ok, nil
}

func expectedProofLen(index, total int) int {
	// mirrors tendermint simple proof path length
	n := 0
	idx := index
	t := total
	for t > 1 {
		// if not last alone at this level, there is a sibling
		// determine subtree split same as tendermint: split point is largest power of 2 < t
		split := largestPowerOfTwoLessThan(t)
		if idx < split {
			// in left subtree, sibling is right subtree root
			n++
			t = split
		} else {
			// in right subtree, sibling is left subtree root
			n++
			idx = idx - split
			t = t - split
		}
	}
	return n
}

func largestPowerOfTwoLessThan(n int) int {
	k := 1
	for k*2 < n {
		k *= 2
	}
	return k
}

func appendU32(out []byte, v uint32) []byte {
	return append(out, byte(v>>24), byte(v>>16), byte(v>>8), byte(v))
}

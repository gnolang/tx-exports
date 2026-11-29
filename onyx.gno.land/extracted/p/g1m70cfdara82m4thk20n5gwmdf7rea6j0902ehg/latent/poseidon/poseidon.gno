// Package poseidon implements the circomlib / iden3 BN254 Poseidon hash
// function (width t=3, RF=8, RP=57, alpha=5) in pure Gno.
//
// It uses the optimized sparse-matrix formulation from iden3/go-iden3-crypto
// with pre-encoded Montgomery constants, producing bit-for-bit identical
// digests to circomlib's Poseidon(2) circuit template.
package poseidon

import "gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/field"

// Hash2 computes Poseidon(a, b) over BN254 Fr (circomlib Poseidon(2)).
func Hash2(a, b field.Element) field.Element {
	state := [width]field.Element{field.Zero(), a, b}

	// Initial AddRoundKey
	state[0] = field.Add(state[0], roundC[0])
	state[1] = field.Add(state[1], roundC[1])
	state[2] = field.Add(state[2], roundC[2])

	// First half of full rounds (RF/2 - 1 = 3 rounds with M)
	for r := 0; r < nRoundsF/2-1; r++ {
		state[0] = field.Pow5(state[0])
		state[1] = field.Pow5(state[1])
		state[2] = field.Pow5(state[2])

		off := (r + 1) * width
		state[0] = field.Add(state[0], roundC[off])
		state[1] = field.Add(state[1], roundC[off+1])
		state[2] = field.Add(state[2], roundC[off+2])

		state = mix(state, &matM)
	}

	// Last round of first half uses transition matrix P
	state[0] = field.Pow5(state[0])
	state[1] = field.Pow5(state[1])
	state[2] = field.Pow5(state[2])

	halfOff := (nRoundsF / 2) * width
	state[0] = field.Add(state[0], roundC[halfOff])
	state[1] = field.Add(state[1], roundC[halfOff+1])
	state[2] = field.Add(state[2], roundC[halfOff+2])
	state = mix(state, &matP)

	// Partial rounds (RP = 57) using sparse matrix S
	const pOffBase = (nRoundsF/2 + 1) * width
	for r := 0; r < nRoundsP; r++ {
		state[0] = field.Pow5(state[0])
		state[0] = field.Add(state[0], roundC[pOffBase+r])

		sBase := (width*2 - 1) * r
		s0 := field.Mul(sparseS[sBase], state[0])
		s0 = field.Add(s0, field.Mul(sparseS[sBase+1], state[1]))
		s0 = field.Add(s0, field.Mul(sparseS[sBase+2], state[2]))

		state[1] = field.Add(state[1], field.Mul(state[0], sparseS[sBase+3]))
		state[2] = field.Add(state[2], field.Mul(state[0], sparseS[sBase+4]))
		state[0] = s0
	}

	// Second half of full rounds (RF/2 - 1 = 3 rounds)
	const tailBase = pOffBase + nRoundsP
	for r := 0; r < nRoundsF/2-1; r++ {
		state[0] = field.Pow5(state[0])
		state[1] = field.Pow5(state[1])
		state[2] = field.Pow5(state[2])

		off := tailBase + r*width
		state[0] = field.Add(state[0], roundC[off])
		state[1] = field.Add(state[1], roundC[off+1])
		state[2] = field.Add(state[2], roundC[off+2])

		state = mix(state, &matM)
	}

	// Final full round (no trailing AddRoundKey)
	state[0] = field.Pow5(state[0])
	state[1] = field.Pow5(state[1])
	state[2] = field.Pow5(state[2])
	state = mix(state, &matM)

	return state[0]
}

// Hash2Bytes hashes two canonical 32-byte big-endian BN254 Fr elements.
// Returns (zero, false) if either input is >= R.
func Hash2Bytes(a, b [32]byte) ([32]byte, bool) {
	fa, ok := field.FromBytes(a)
	if !ok {
		return [32]byte{}, false
	}
	fb, ok := field.FromBytes(b)
	if !ok {
		return [32]byte{}, false
	}
	return Hash2(fa, fb).ToBytes(), true
}

func mix(state [width]field.Element, mat *[3][3]field.Element) [width]field.Element {
	var out [width]field.Element
	for i := 0; i < width; i++ {
		acc := field.Mul(mat[0][i], state[0])
		acc = field.Add(acc, field.Mul(mat[1][i], state[1]))
		acc = field.Add(acc, field.Mul(mat[2][i], state[2]))
		out[i] = acc
	}
	return out
}

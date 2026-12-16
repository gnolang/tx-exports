package bhcrypto

// statement is a set of linear relations publics[j] = Σ_i w_i · bases[j][i].
// A witness with no term in a relation has the identity as its base, which
// the transcript writes as 64 zero bytes, as packages/crypto does.
type statement struct {
	kind    string
	ctx     Context
	index   uint32
	bases   [][]Point
	publics []Point
}

// decodeSigma reads e followed by w responses, all below the group order.
func decodeSigma(b []byte, w int) (Scalar, []Scalar, bool) {
	var e Scalar
	if len(b) != 32*(w+1) {
		return e, nil, false
	}
	e, ok := DecodeScalar(b[:32])
	if !ok {
		return e, nil, false
	}
	z := make([]Scalar, w)
	for i := range z {
		if z[i], ok = DecodeScalar(b[32*(i+1) : 32*(i+2)]); !ok {
			return e, nil, false
		}
	}
	return e, z, true
}

// verifySigma recomputes each commitment as Σ z_i·B_ji − e·P_j and checks the
// challenge hashed from them equals e.
func verifySigma(st statement, proof []byte) bool {
	w := len(st.bases[0])
	e, z, ok := decodeSigma(proof, w)
	if !ok || len(st.bases) != len(st.publics) {
		return false
	}
	t := newTranscript(st.kind).ctx(st.ctx).u32(st.index).u32(uint32(len(st.bases))).u32(uint32(w))
	for j, row := range st.bases {
		if len(row) != w {
			return false
		}
		acc := Neg(Mul(st.publics[j], e))
		for i, b := range row {
			if !b.IsIdentity() {
				acc = Add(acc, Mul(b, z[i]))
			}
			t.point(b)
		}
		t.point(st.publics[j]).point(acc)
	}
	return HashToScalar(t.buf) == e
}

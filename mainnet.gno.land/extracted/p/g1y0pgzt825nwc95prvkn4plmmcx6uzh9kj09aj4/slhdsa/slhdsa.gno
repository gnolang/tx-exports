// Package slhdsa verifies SLH-DSA signatures as specified in FIPS 205
// (Stateless Hash-Based Digital Signature Standard, August 2024).
//
// Only signature verification is provided. Verify and VerifyInternal use
// the parameter set SLH-DSA-SHA2-128s; Verify128f and VerifyInternal128f use
// SLH-DSA-SHA2-128f. Both sets share the SHA2 security-category-1 hash
// instantiation (FIPS 205, Section 11.2.1) and differ only in parameters.
// The package is pure: it keeps no state between calls.
//
// Verify implements slh_verify (FIPS 205, Algorithm 24), the "pure" external
// interface with a context string. VerifyInternal implements
// slh_verify_internal (Algorithm 20), which takes the message exactly as it
// is fed to H_msg; it exists for interoperability with test suites such as
// NIST ACVP and should not normally be used by applications. The pre-hash
// variant (HashSLH-DSA) is not supported.
package slhdsa

const (
	// PublicKeySize is the size in bytes of an SLH-DSA-SHA2-128s public key
	// (PK.seed || PK.root).
	PublicKeySize = 32
	// SignatureSize is the size in bytes of an SLH-DSA-SHA2-128s signature.
	SignatureSize = 7856
	// SignatureSize128f is the size in bytes of an SLH-DSA-SHA2-128f
	// signature. SLH-DSA-SHA2-128f public keys are also PublicKeySize bytes.
	SignatureSize128f = 17088

	// maxContextLen is the largest context string allowed by slh_verify.
	maxContextLen = 255
)

// Verify reports whether sig is a valid SLH-DSA-SHA2-128s signature of msg
// under the public key pk with context string ctx (FIPS 205, Algorithm 24,
// slh_verify). An empty or nil ctx is the empty context string.
//
// Verify never panics: a public key or signature of the wrong length, or a
// context string longer than 255 bytes, yields false.
func Verify(pk, msg, sig, ctx []byte) bool {
	return verifyPure(sha2128s, pk, msg, sig, ctx)
}

// VerifyInternal reports whether sig is a valid SLH-DSA-SHA2-128s signature
// of msg under pk according to slh_verify_internal (FIPS 205, Algorithm 20).
// No domain separator or context string is prepended to msg, so a signature
// produced by the external signing interface does not verify here unless msg
// already contains that encoding. Wrong-length inputs yield false.
func VerifyInternal(pk, msg, sig []byte) bool {
	return verifyInternal(sha2128s, pk, nil, msg, sig)
}

// Verify128f is Verify for the parameter set SLH-DSA-SHA2-128f.
func Verify128f(pk, msg, sig, ctx []byte) bool {
	return verifyPure(sha2128f, pk, msg, sig, ctx)
}

// VerifyInternal128f is VerifyInternal for the parameter set
// SLH-DSA-SHA2-128f.
func VerifyInternal128f(pk, msg, sig []byte) bool {
	return verifyInternal(sha2128f, pk, nil, msg, sig)
}

// verifyPure is slh_verify (Algorithm 24) for parameter set p.
func verifyPure(p *params, pk, msg, sig, ctx []byte) bool {
	if len(ctx) > maxContextLen {
		return false
	}
	// M' = toByte(0, 1) || toByte(|ctx|, 1) || ctx || M. The prefix is kept
	// separate from M so that M is copied only once, into the H_msg input.
	prefix := make([]byte, 2+len(ctx))
	prefix[0] = 0
	prefix[1] = byte(len(ctx))
	copy(prefix[2:], ctx)
	return verifyInternal(p, pk, prefix, msg, sig)
}

// verifyInternal is slh_verify_internal (Algorithm 20) applied to the
// message M = prefix || msg.
func verifyInternal(p *params, pk, prefix, msg, sig []byte) bool {
	if len(pk) != p.pkLen || len(sig) != p.sigLen {
		return false
	}
	n := p.n
	v := newVerifier(p, pk[:n])
	pkRoot := pk[n:]

	r := sig[:n]
	sigFors := sig[n : n+p.forsSigLen]
	sigHT := sig[n+p.forsSigLen:]

	digest := v.hMsg(r, pk[:n], pkRoot, prefix, msg)
	md := digest[:p.mdLen]
	idxTree := toUint64(digest[p.mdLen : p.mdLen+p.treeLen])
	if p.treeBits < 64 {
		idxTree &= (uint64(1) << p.treeBits) - 1
	}
	idxLeaf := uint32(toUint64(digest[p.mdLen+p.treeLen:p.mdLen+p.treeLen+p.leafLen])) &
		((uint32(1) << p.leafBits) - 1)

	var adrs adrsC
	adrs.setTreeAddress(idxTree)
	adrs.setTypeAndClear(addrForsTree)
	adrs.setKeyPairAddress(idxLeaf)
	pkFors := v.forsPkFromSig(sigFors, md, &adrs)

	return v.htVerify(pkFors, sigHT, idxTree, idxLeaf, pkRoot)
}

// toUint64 is toInt (Algorithm 2) for byte strings of at most 8 bytes.
func toUint64(b []byte) uint64 {
	var x uint64
	for i := 0; i < len(b); i++ {
		x = x<<8 | uint64(b[i])
	}
	return x
}

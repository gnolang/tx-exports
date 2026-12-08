// Package dkim verifies DKIM email signatures (RFC 6376) inside GnoVM.
//
// It checks rsa-sha256 signatures with the native crypto/modexp and
// ed25519-sha256 signatures (RFC 8463) with crypto/ed25519. Only the header
// section is verified: the body hash (bh=) is parsed but never checked, and
// nothing from the body is ever returned. Callers should submit the header
// block alone.
//
// Cachet applies a few rules on top of RFC 6376, all of them stricter:
//   - the signature must cover From, and the message must have exactly one
//     From header field (this blocks a prepended, unsigned From);
//   - the From domain must equal d= or be a subdomain of it;
//   - rsa-sha1 and RSA keys under 1024 bits are refused (RFC 8301);
//   - only header values that were signed are exposed by Result.
//
// Typical use:
//
//	res, err := dkim.Verify(headers, func(d, s string) (*dkim.PublicKey, bool) {
//		return registry.Lookup(d, s)
//	})
//	if err != nil { panic(err) }
//	from := res.FromAddress()
//	subject, _ := res.Header("subject")
package dkim

import (
	"crypto/ed25519"
	"crypto/sha256"
	"errors"
)

// MaxAttempts is how many signatures with a known key are tried per call.
const MaxAttempts = 3

var (
	ErrNoSignature      = errors.New("dkim: no DKIM-Signature header")
	ErrNoKey            = errors.New("dkim: no known key for any signature")
	ErrBadSignature     = errors.New("dkim: malformed DKIM-Signature")
	ErrVersion          = errors.New("dkim: unsupported signature version")
	ErrAlgorithm        = errors.New("dkim: unsupported algorithm")
	ErrCanonicalization = errors.New("dkim: unsupported canonicalization")
	ErrFromNotSigned    = errors.New("dkim: From is not signed")
	ErrFromCount        = errors.New("dkim: message must have exactly one From")
	ErrFromAddress      = errors.New("dkim: cannot parse From address")
	ErrAlignment        = errors.New("dkim: From domain not aligned with d=")
	ErrAUID             = errors.New("dkim: i= is not within d=")
	ErrExpired          = errors.New("dkim: x= is before t=")
	ErrKeyMismatch      = errors.New("dkim: key type does not match algorithm")
	ErrVerifyFailed     = errors.New("dkim: signature verification failed")
)

// Signature is a parsed DKIM-Signature header field.
type Signature struct {
	Version       string   // "1"
	Algorithm     string   // "rsa-sha256" or "ed25519-sha256"
	HeaderCanon   string   // "simple" or "relaxed"
	BodyCanon     string   // "simple" or "relaxed"
	Domain        string   // d=, lowercased
	Selector      string   // s=
	SignedHeaders []string // h=, lowercased, in order
	BodyHash      []byte   // bh= (parsed, never verified)
	Sig           []byte   // b=
	AUID          string   // i=, empty if absent
	Timestamp     int64    // t=, 0 if absent
	Expiration    int64    // x=, 0 if absent
	BodyLength    int64    // l=, -1 if absent

	bTag tag // where b= sits in the header value, for removal
}

// KeyLookup returns the public key published for a domain and selector.
type KeyLookup func(domain, selector string) (*PublicKey, bool)

// Result is a successful verification.
type Result struct {
	Sig    *Signature
	Key    *PublicKey
	signed map[string]string // lowercased name -> unfolded value of the signed instance
	from   string            // lowercased addr-spec from the signed From
}

// Header returns the unfolded value of a header field covered by the
// signature. Unsigned header fields are never returned.
func (r *Result) Header(name string) (string, bool) {
	v, ok := r.signed[lowerASCII(name)]
	return v, ok
}

// FromAddress returns the lowercased address from the signed From header.
func (r *Result) FromAddress() string { return r.from }

// FromDomain returns the domain part of FromAddress.
func (r *Result) FromDomain() string {
	for i := len(r.from) - 1; i >= 0; i-- {
		if r.from[i] == '@' {
			return r.from[i+1:]
		}
	}
	return ""
}

// ParseSignature parses a DKIM-Signature header field.
func ParseSignature(h Header) (*Signature, error) {
	tags, err := parseTags(h.Value())
	if err != nil {
		return nil, err
	}
	s := &Signature{HeaderCanon: CanonSimple, BodyCanon: CanonSimple, BodyLength: -1}
	for _, t := range tags {
		v := t.value
		switch t.name {
		case "v":
			s.Version = v
		case "a":
			s.Algorithm = lowerASCII(v)
		case "c":
			hc, bc := v, CanonSimple
			for i := 0; i < len(v); i++ {
				if v[i] == '/' {
					hc, bc = v[:i], v[i+1:]
					break
				}
			}
			s.HeaderCanon, s.BodyCanon = lowerASCII(hc), lowerASCII(bc)
		case "d":
			s.Domain = lowerASCII(v)
		case "s":
			s.Selector = v
		case "h":
			s.SignedHeaders = splitHeaderList(v)
		case "bh":
			if s.BodyHash, err = decodeBase64(v); err != nil {
				return nil, ErrBadSignature
			}
		case "b":
			if s.Sig, err = decodeBase64(v); err != nil {
				return nil, ErrBadSignature
			}
			s.bTag = t
		case "i":
			s.AUID = v
		case "t":
			if s.Timestamp, err = parseDigits(v); err != nil {
				return nil, ErrBadSignature
			}
		case "x":
			if s.Expiration, err = parseDigits(v); err != nil {
				return nil, ErrBadSignature
			}
		case "l":
			if s.BodyLength, err = parseDigits(v); err != nil {
				return nil, ErrBadSignature
			}
		}
	}
	// Required tags: v, a, b, bh, d, h, s.
	if s.Version == "" || s.Algorithm == "" || len(s.Sig) == 0 || len(s.BodyHash) == 0 ||
		s.Domain == "" || len(s.SignedHeaders) == 0 || s.Selector == "" {
		return nil, ErrBadSignature
	}
	if s.Version != "1" {
		return nil, ErrVersion
	}
	return s, nil
}

func splitHeaderList(v string) []string {
	v = stripAllWSP(v)
	var out []string
	start := 0
	for start <= len(v) {
		end := start
		for end < len(v) && v[end] != ':' {
			end++
		}
		if end > start {
			out = append(out, lowerASCII(v[start:end]))
		}
		start = end + 1
	}
	return out
}

func parseDigits(v string) (int64, error) {
	if len(v) == 0 || len(v) > 12 {
		return 0, ErrBadSignature
	}
	var n int64
	for i := 0; i < len(v); i++ {
		c := v[i]
		if c < '0' || c > '9' {
			return 0, ErrBadSignature
		}
		n = n*10 + int64(c-'0')
	}
	return n, nil
}

// Verify checks the DKIM signatures of a message. msg may be a full message
// or only its header section; the body is ignored.
//
// Signatures are tried top to bottom. Those whose key lookup fails are
// skipped; at most MaxAttempts signatures with a known key are checked. The
// first one that passes every check is returned.
func Verify(msg string, lookup KeyLookup) (*Result, error) {
	hs, err := ParseHeaders(msg)
	if err != nil {
		return nil, err
	}
	var lastErr error
	sawSig := false
	attempts := 0
	for i, h := range hs {
		if h.lname != "dkim-signature" {
			continue
		}
		sawSig = true
		sig, err := ParseSignature(h)
		if err != nil {
			lastErr = err
			continue
		}
		key, ok := lookup(sig.Domain, sig.Selector)
		if !ok || key == nil {
			if lastErr == nil {
				lastErr = ErrNoKey
			}
			continue
		}
		attempts++
		res, err := verifyOne(hs, i, sig, key)
		if err == nil {
			return res, nil
		}
		lastErr = err
		if attempts >= MaxAttempts {
			break
		}
	}
	if !sawSig {
		return nil, ErrNoSignature
	}
	if lastErr == nil {
		lastErr = ErrNoKey
	}
	return nil, lastErr
}

// verifyOne checks the signature in hs[sigIdx].
func verifyOne(hs []Header, sigIdx int, sig *Signature, key *PublicKey) (*Result, error) {
	// --- algorithm and key ---
	switch sig.Algorithm {
	case "rsa-sha256":
		if key.KeyType != KeyRSA {
			return nil, ErrKeyMismatch
		}
	case "ed25519-sha256":
		if key.KeyType != KeyEd25519 {
			return nil, ErrKeyMismatch
		}
	default:
		return nil, ErrAlgorithm
	}
	if key.Revoked {
		return nil, ErrKeyRevoked
	}
	if sig.HeaderCanon != CanonSimple && sig.HeaderCanon != CanonRelaxed {
		return nil, ErrCanonicalization
	}
	if sig.BodyCanon != CanonSimple && sig.BodyCanon != CanonRelaxed {
		return nil, ErrCanonicalization
	}

	// --- tag checks ---
	fromSigned := false
	for _, n := range sig.SignedHeaders {
		if n == "from" {
			fromSigned = true
			break
		}
	}
	if !fromSigned {
		return nil, ErrFromNotSigned
	}
	if sig.AUID != "" {
		at := -1
		for i := len(sig.AUID) - 1; i >= 0; i-- {
			if sig.AUID[i] == '@' {
				at = i
				break
			}
		}
		if at < 0 {
			return nil, ErrAUID
		}
		ad := lowerASCII(sig.AUID[at+1:])
		if key.Strict {
			if ad != sig.Domain {
				return nil, ErrAUID
			}
		} else if !domainWithin(ad, sig.Domain) {
			return nil, ErrAUID
		}
	}
	if sig.Expiration != 0 && sig.Timestamp != 0 && sig.Expiration < sig.Timestamp {
		return nil, ErrExpired
	}

	// --- exactly one From ---
	fromCount := 0
	for _, h := range hs {
		if h.lname == "from" {
			fromCount++
		}
	}
	if fromCount != 1 {
		return nil, ErrFromCount
	}

	// --- build the signing input (RFC 6376 §5.4.2) ---
	used := make([]bool, len(hs))
	used[sigIdx] = true // the signature being verified is never picked
	signed := map[string]string{}
	input := ""
	for _, name := range sig.SignedHeaders {
		for j := len(hs) - 1; j >= 0; j-- {
			if used[j] || hs[j].lname != name {
				continue
			}
			used[j] = true
			rv := relaxedValue(hs[j].Value())
			if sig.HeaderCanon == CanonRelaxed {
				input += name + ":" + rv + "\r\n"
			} else {
				input += hs[j].Raw
			}
			if _, seen := signed[name]; !seen {
				signed[name] = rv
			}
			break
		}
		// A listed name with no remaining instance contributes nothing.
	}
	sigHdr := canonHeader(withoutB(hs[sigIdx], sig.bTag), sig.HeaderCanon)
	if len(sigHdr) >= 2 && sigHdr[len(sigHdr)-2] == '\r' && sigHdr[len(sigHdr)-1] == '\n' {
		sigHdr = sigHdr[:len(sigHdr)-2]
	}
	input += sigHdr
	digest := sha256.Sum256([]byte(input))

	// --- crypto ---
	switch sig.Algorithm {
	case "rsa-sha256":
		if !VerifyRSA(key.N, key.E, digest[:], sig.Sig) {
			return nil, ErrVerifyFailed
		}
	case "ed25519-sha256":
		if len(key.Ed25519) != 32 || len(sig.Sig) != 64 || !ed25519.Verify(key.Ed25519, digest[:], sig.Sig) {
			return nil, ErrVerifyFailed
		}
	}

	// --- From alignment (on the signed instance only) ---
	fromVal, ok := signed["from"]
	if !ok {
		return nil, ErrFromNotSigned
	}
	from, err := parseAddress(fromVal)
	if err != nil {
		return nil, err
	}
	r := &Result{Sig: sig, Key: key, signed: signed, from: from}
	if !domainWithin(r.FromDomain(), sig.Domain) {
		return nil, ErrAlignment
	}
	return r, nil
}

// domainWithin reports whether d equals parent or is a subdomain of it.
func domainWithin(d, parent string) bool {
	d, parent = lowerASCII(d), lowerASCII(parent)
	if d == parent {
		return true
	}
	if len(d) <= len(parent)+1 {
		return false
	}
	return d[len(d)-len(parent)-1] == '.' && d[len(d)-len(parent):] == parent
}

// parseAddress extracts a single lowercased addr-spec from a From value such
// as `"Alice" <alice@example.com>` or `alice@example.com`.
func parseAddress(v string) (string, error) {
	addr := v
	lt := -1
	for i := len(v) - 1; i >= 0; i-- {
		if v[i] == '<' {
			lt = i
			break
		}
	}
	if lt >= 0 {
		gt := -1
		for i := lt + 1; i < len(v); i++ {
			if v[i] == '>' {
				gt = i
				break
			}
		}
		if gt < 0 || trimFWS(v[gt+1:]) != "" {
			return "", ErrFromAddress
		}
		addr = v[lt+1 : gt]
	}
	addr = lowerASCII(trimFWS(addr))
	at := -1
	for i := len(addr) - 1; i >= 0; i-- {
		if addr[i] == '@' {
			at = i
			break
		}
	}
	if at <= 0 || at == len(addr)-1 {
		return "", ErrFromAddress
	}
	// One mailbox only: no lists, groups, comments or stray brackets.
	for i := 0; i < len(addr); i++ {
		switch addr[i] {
		case ' ', '\t', ',', ';', '<', '>', '(', ')', '\r', '\n':
			return "", ErrFromAddress
		}
	}
	dom := addr[at+1:]
	if dom[0] == '.' || dom[len(dom)-1] == '.' {
		return "", ErrFromAddress
	}
	for i := 0; i < len(dom); i++ {
		c := dom[i]
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '.') {
			return "", ErrFromAddress
		}
	}
	return addr, nil
}

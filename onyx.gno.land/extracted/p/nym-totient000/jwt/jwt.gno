// Package jwt parses and checks Google ID tokens (RS256 JWTs) for Totient,
// strictly: every rule is numbered as in the Totient build spec, and every
// failure returns a named error. It holds no state; the key registry and the
// used-nonce set live in the Totient realms.
//
// Usage, in a realm:
//
//	tok, err := jwt.Parse(raw)                       // rules 1-4
//	n := keys.Lookup(tok.KeyID)                      // rule 5 (registry)
//	err = tok.VerifySignature(n)                     // rules 6-9
//	err = tok.CheckClaims(clientID, now, wantNonce)  // rules 10-15
package jwt

import (
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"strings"

	"gno.land/p/nym-totient000/rs256"
)

// MaxTokenLen bounds the raw token (rule 1). Google ID tokens are about 1 KB.
const MaxTokenLen = 2048

// Accepted issuers (rule 10). Google uses both spellings.
const (
	IssuerGoogle      = "https://accounts.google.com"
	IssuerGoogleShort = "accounts.google.com"
)

// Time limits (rule 12), in seconds.
const (
	MaxClockSkew = 60
	MaxLifetime  = 3600
)

// MaxSubLen bounds the subject (rule 13).
const MaxSubLen = 255

var (
	ErrTooLong         = errors.New("jwt: token longer than 2048 bytes (rule 1)")
	ErrSegments        = errors.New("jwt: token must have exactly three segments (rule 1)")
	ErrBase64          = errors.New("jwt: segment is not canonical base64url (rule 2)")
	ErrHeaderAlg       = errors.New("jwt: header alg must be RS256 (rule 3)")
	ErrHeaderKid       = errors.New("jwt: header kid must be a non-empty string (rule 3)")
	ErrHeaderTyp       = errors.New("jwt: header typ must be JWT when present (rule 3)")
	ErrHeaderField     = errors.New("jwt: header carries a forbidden field (rule 3)")
	ErrJSON            = errors.New("jwt: malformed JSON (rule 4)")
	ErrJSONDepth       = errors.New("jwt: JSON nested too deeply (rule 4)")
	ErrDuplicateKey    = errors.New("jwt: duplicate JSON key (rule 4)")
	ErrUTF8            = errors.New("jwt: invalid UTF-8 or lone surrogate (rule 4)")
	ErrIssuer          = errors.New("jwt: issuer is not Google (rule 10)")
	ErrAudience        = errors.New("jwt: audience is not this app (rule 11)")
	ErrAuthorizedParty = errors.New("jwt: azp is not this app (rule 11)")
	ErrTimeClaims      = errors.New("jwt: exp and iat must be integers (rule 12)")
	ErrExpired         = errors.New("jwt: token expired (rule 12)")
	ErrIssuedInFuture  = errors.New("jwt: token issued in the future (rule 12)")
	ErrLifetime        = errors.New("jwt: token lifetime over one hour (rule 12)")
	ErrSubject         = errors.New("jwt: sub must be a string of 1 to 255 bytes (rule 13)")
	ErrNonce           = errors.New("jwt: nonce does not bind this session (rule 14)")
)

// Token is a parsed, not yet verified, Google ID token.
type Token struct {
	KeyID        string
	SigningInput []byte // header "." payload, as received
	Signature    []byte
	Claims       map[string]Value
}

// Parse applies rules 1-4. It does not check the signature or the claims.
func Parse(raw string) (*Token, error) {
	if len(raw) > MaxTokenLen {
		return nil, ErrTooLong
	}
	parts := strings.Split(raw, ".")
	if len(parts) != 3 {
		return nil, ErrSegments
	}
	hb, err := decodeSegment(parts[0])
	if err != nil {
		return nil, err
	}
	header, err := parseObject(hb)
	if err != nil {
		return nil, err
	}
	kid, err := checkHeader(header)
	if err != nil {
		return nil, err
	}
	pb, err := decodeSegment(parts[1])
	if err != nil {
		return nil, err
	}
	claims, err := parseObject(pb)
	if err != nil {
		return nil, err
	}
	sig, err := decodeSegment(parts[2])
	if err != nil {
		return nil, err
	}
	return &Token{
		KeyID:        kid,
		SigningInput: []byte(raw[:len(parts[0])+1+len(parts[1])]),
		Signature:    sig,
		Claims:       claims,
	}, nil
}

var forbiddenHeader = []string{"crit", "jku", "jwk", "x5u", "x5c", "x5t", "x5t#S256", "zip", "enc"}

func checkHeader(h map[string]Value) (string, error) {
	for _, f := range forbiddenHeader {
		if _, ok := h[f]; ok {
			return "", ErrHeaderField
		}
	}
	if v, ok := h["alg"]; !ok || v.Kind != KindString || v.Str != "RS256" {
		return "", ErrHeaderAlg
	}
	if v, ok := h["typ"]; ok && (v.Kind != KindString || v.Str != "JWT") {
		return "", ErrHeaderTyp
	}
	v, ok := h["kid"]
	if !ok || v.Kind != KindString || v.Str == "" || len(v.Str) > 128 {
		return "", ErrHeaderKid
	}
	return v.Str, nil
}

// VerifySignature applies rules 6-9 with the registry's modulus for KeyID.
func (t *Token) VerifySignature(modulus []byte) error {
	return rs256.Verify(modulus, t.SigningInput, t.Signature)
}

// CheckClaims applies rules 10-15. now is the block time in Unix seconds and
// wantNonce comes from Nonce for the session being created.
func (t *Token) CheckClaims(clientID string, now int64, wantNonce string) error {
	c := t.Claims
	iss := c["iss"]
	if iss.Kind != KindString || (iss.Str != IssuerGoogle && iss.Str != IssuerGoogleShort) {
		return ErrIssuer
	}
	if aud := c["aud"]; aud.Kind != KindString || aud.Str != clientID || clientID == "" {
		return ErrAudience
	}
	if azp, ok := c["azp"]; ok && (azp.Kind != KindString || azp.Str != clientID) {
		return ErrAuthorizedParty
	}
	exp, iat := c["exp"], c["iat"]
	if exp.Kind != KindInt || iat.Kind != KindInt {
		return ErrTimeClaims
	}
	if now >= exp.Int {
		return ErrExpired
	}
	if iat.Int > now+MaxClockSkew {
		return ErrIssuedInFuture
	}
	if exp.Int-iat.Int > MaxLifetime || exp.Int < iat.Int {
		return ErrLifetime
	}
	if sub := c["sub"]; sub.Kind != KindString || len(sub.Str) == 0 || len(sub.Str) > MaxSubLen {
		return ErrSubject
	}
	if n := c["nonce"]; n.Kind != KindString || n.Str != wantNonce || wantNonce == "" {
		return ErrNonce
	}
	return nil
}

// Expiry returns the token's exp claim; call after CheckClaims.
func (t *Token) Expiry() int64 { return t.Claims["exp"].Int }

// Nonce returns the nonce a session must put in its Google sign-in request
// (rule 14): base64url(SHA-256 of the length-prefixed fields below).
// Length prefixes stop two different field splits from hashing alike.
func Nonce(chainID, realm string, sessionPub []byte, sessionExpiry int64) string {
	var buf []byte
	buf = appendField(buf, []byte("totient/v1/nonce"))
	buf = appendField(buf, []byte(chainID))
	buf = appendField(buf, []byte(realm))
	buf = appendField(buf, sessionPub)
	var e [8]byte
	binary.BigEndian.PutUint64(e[:], uint64(sessionExpiry))
	buf = appendField(buf, e[:])
	sum := sha256.Sum256(buf)
	return encodeSegment(sum[:])
}

// Identity returns the stable Totient identity of a checked token (rule 17):
// SHA-256 over the normalised issuer, audience and subject, length-prefixed.
// Email and every other claim are never read.
func (t *Token) Identity() [32]byte {
	var buf []byte
	buf = appendField(buf, []byte("totient/v1/id"))
	buf = appendField(buf, []byte(IssuerGoogle))
	buf = appendField(buf, []byte(t.Claims["aud"].Str))
	buf = appendField(buf, []byte(t.Claims["sub"].Str))
	return sha256.Sum256(buf)
}

func appendField(buf, f []byte) []byte {
	var l [2]byte
	binary.BigEndian.PutUint16(l[:], uint16(len(f)))
	buf = append(buf, l[:]...)
	return append(buf, f...)
}

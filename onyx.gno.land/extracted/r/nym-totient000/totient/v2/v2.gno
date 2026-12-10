// Package totient (path totient/v2) is Totient's login realm, version 2.
// Login turns a Google ID token into a short session for a browser-held
// ed25519 key, after checking every rule of the Totient spec on chain. Other
// realms call Authorize to learn which Google identity signed an action.
//
//	Login(token, sessionPubHex, sessionExpiry) -> identity    (rules 1-17)
//	Authorize(sessionPubHex, action, seq, sigHex) -> identity  (rule 18)
//	Logout(sessionPubHex, seq, sigHex)                         (ends a session)
//	LinkWallet(token, sessionPubHex, sessionExpiry) -> identity
//	Unlink()                                                   (wallet removes its link)
//	Prune(max) -> count                                        (anyone; frees storage)
//
// Changes from v1:
//   - A wallet link needs a fresh Google sign-in whose nonce names the
//     wallet, sent by that wallet: a stolen session key can no longer link
//     an attacker's wallet. Links expire after LinkLifetime and can be undone.
//   - Sessions can be ended, and expired sessions and nonces are pruned, so
//     state (and the relayer's storage deposit) stays bounded.
//   - Every change emits a chain event for indexers.
//   - nbf is honoured and iat must not be negative.
//   - Identities are the same as in v1 (same p/jwt identity tag), so apps
//     keep their users across versions.
//   - Keys come from the 2-of-3 registry keys/v2.
package totient

import (
	"chain"
	"chain/runtime"
	"crypto/ed25519"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-totient000/jwt"
	keys "gno.land/r/nym-totient000/totient/keys/v2"
)

// ClientID is Totient's Google OAuth client ID: the only accepted audience.
const ClientID = "1079768263101-6tbil6qsmt6rdd6ojrcof2hmqaod6k8d.apps.googleusercontent.com"

const (
	// MaxSession is the longest session a login can open, in seconds (rule 15).
	MaxSession int64 = 3600
	// LinkLifetime is how long a wallet link lasts before it must be renewed.
	LinkLifetime int64 = 90 * 24 * 60 * 60
	// LinkSuffix marks the realm field of a wallet-link nonce:
	// Nonce(chain, realm + LinkSuffix + walletAddress, sessionPub, expiry).
	LinkSuffix = "#link:"
	// pruneBatch bounds how much expired state one login clears.
	pruneBatch = 8
	// maxPrune bounds one Prune call.
	maxPrune = 64
)

// Session is an active login: a browser key bound to a Google identity.
type Session struct {
	Identity string // hex SHA-256 identity (rule 17)
	Expires  int64
	NextSeq  int64
	Created  int64
}

// Link ties a wallet to a Google identity until Expires.
type Link struct {
	Identity string
	Address  address
	Linked   int64
	Expires  int64
}

// Profile is the public record of an identity: never an email or name.
type Profile struct {
	FirstSeen int64
	Logins    int
	Actions   int
}

var (
	sessions   avl.Tree // session public key (hex) -> *Session
	sessionExp avl.Tree // expKey(expires, pub) -> pub
	usedNonces avl.Tree // nonce -> token exp (rule 16)
	nonceExp   avl.Tree // expKey(exp, nonce) -> nonce
	identities avl.Tree // identity -> *Profile
	links      avl.Tree // identity -> *Link
	linkOf     avl.Tree // address -> identity
	logins     int
	pruned     int
)

var (
	ErrSessionWindow = errors.New("totient: session expiry must be within the next hour (rule 15)")
	ErrOutlive       = errors.New("totient: session cannot outlive the token (rule 15)")
	ErrNotBefore     = errors.New("totient: token is not valid yet (nbf, rule 12)")
	ErrIssuedAt      = errors.New("totient: token iat must be a non-negative integer (rule 12)")
)

// Login checks a Google ID token and opens a session for sessionPubHex (32
// bytes, hex) until sessionExpiry (Unix seconds). It returns the identity.
// Any failed rule aborts the transaction and writes nothing.
func Login(cur realm, token, sessionPubHex string, sessionExpiry int64) string {
	pub := mustSessionKey(sessionPubHex)
	now := time.Now().Unix()
	tok, nonce := mustToken(token, cur.PkgPath(), pub, sessionExpiry, now)
	useNonce(nonce, tok.Expiry()) // rule 16
	if sessions.Has(sessionPubHex) {
		panic("totient: session key already in use")
	}
	prune(now, pruneBatch)

	id := identityOf(tok)
	sessions.Set(sessionPubHex, &Session{Identity: id, Expires: sessionExpiry, Created: now})
	sessionExp.Set(expKey(sessionExpiry, sessionPubHex), sessionPubHex)
	p := profile(id, now)
	p.Logins++
	logins++
	chain.Emit("Login", "identity", id, "session", sessionPubHex, "expires", strconv.FormatInt(sessionExpiry, 10))
	return id
}

// Authorize is called by another realm (or a user directly) to check that
// the session key signed action with sequence number seq (rule 18). It
// returns the session's identity and advances the sequence.
//
// The signed message binds the chain, this realm, the calling realm, the
// action and the sequence, so a signature cannot be replayed elsewhere.
func Authorize(cur realm, sessionPubHex, action string, seq int64, sigHex string) string {
	if strings.HasPrefix(action, "totient:") {
		panic("totient: actions starting with \"totient:\" are reserved")
	}
	caller := cur.Previous().PkgPath()
	id := authorize(cur.PkgPath(), caller, sessionPubHex, action, seq, sigHex)
	chain.Emit("Authorize", "identity", id, "session", sessionPubHex, "caller", caller, "seq", strconv.FormatInt(seq, 10))
	return id
}

// Logout ends a session at once. The session key signs "totient:logout"
// with its next sequence number, so only the key holder can end it.
func Logout(cur realm, sessionPubHex string, seq int64, sigHex string) {
	id := authorize(cur.PkgPath(), "", sessionPubHex, "totient:logout", seq, sigHex)
	dropSession(sessionPubHex)
	chain.Emit("Logout", "identity", id, "session", sessionPubHex)
}

// LinkWallet links the calling wallet to a Google identity. It needs a fresh
// ID token whose nonce is Nonce(chain, thisRealm + "#link:" + wallet,
// sessionPub, sessionExpiry), sent by that wallet itself: so a link takes
// both the wallet's key and a Google sign-in made for this wallet. A session
// key alone, stolen or not, cannot link anything. The link replaces the
// identity's and the wallet's old links and lasts LinkLifetime.
func LinkWallet(cur realm, token, sessionPubHex string, sessionExpiry int64) string {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("totient: only a wallet can link itself, by calling LinkWallet directly")
	}
	wallet := prev.Address()
	pub := mustSessionKey(sessionPubHex)
	now := time.Now().Unix()
	tok, nonce := mustToken(token, cur.PkgPath()+LinkSuffix+wallet.String(), pub, sessionExpiry, now)
	useNonce(nonce, tok.Expiry())
	prune(now, pruneBatch)

	id := identityOf(tok)
	removeLink(id)
	if old := linkOf.Get(wallet.String()); old != nil {
		removeLink(old.(string))
	}
	l := &Link{Identity: id, Address: wallet, Linked: now, Expires: now + LinkLifetime}
	links.Set(id, l)
	linkOf.Set(wallet.String(), id)
	profile(id, now)
	chain.Emit("WalletLinked", "identity", id, "wallet", wallet.String(), "expires", strconv.FormatInt(l.Expires, 10))
	return id
}

// Unlink removes the calling wallet's link.
func Unlink(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("totient: only a wallet can unlink itself")
	}
	v := linkOf.Get(prev.Address().String())
	if v == nil {
		panic("totient: this wallet is not linked")
	}
	removeLink(v.(string))
}

// Prune deletes up to max expired sessions and used nonces whose tokens have
// expired. Anyone can call it; the storage deposit it frees goes to them.
func Prune(cur realm, max int) int {
	if max < 1 || max > maxPrune {
		panic("totient: max must be 1 to 64")
	}
	return prune(time.Now().Unix(), max)
}

// AddressOf returns the wallet linked to identity, if the link is current.
func AddressOf(identity string) (address, bool) {
	v := links.Get(identity)
	if v == nil {
		return "", false
	}
	l := v.(*Link)
	if time.Now().Unix() >= l.Expires {
		return "", false
	}
	return l.Address, true
}

// IdentityOf returns the Google identity linked to addr, if the link is
// current.
func IdentityOf(addr address) (string, bool) {
	v := linkOf.Get(addr.String())
	if v == nil {
		return "", false
	}
	if _, ok := AddressOf(v.(string)); !ok {
		return "", false
	}
	return v.(string), true
}

// LinkOf returns the link of identity (expired or not) for display.
func LinkOf(identity string) (wallet address, linked, expires int64, ok bool) {
	v := links.Get(identity)
	if v == nil {
		return "", 0, 0, false
	}
	l := v.(*Link)
	return l.Address, l.Linked, l.Expires, true
}

// SessionOf returns a session's identity, expiry and next sequence number.
func SessionOf(sessionPubHex string) (identity string, expires, nextSeq int64, ok bool) {
	s := getSession(sessionPubHex)
	if s == nil {
		return "", 0, 0, false
	}
	return s.Identity, s.Expires, s.NextSeq, true
}

// VerifyWithModulus runs every stateless login rule exactly as Login does,
// but with the given modulus, chain, realm and time, and returns why a token
// fails (nil if it passes). It changes no state and trusts the modulus it is
// given: it is for demos and tests (the Attack Lab), NOT an authentication
// API. Realms that need to know who acts must use Authorize.
func VerifyWithModulus(token string, modulus []byte, chainID, loginRealm string, sessionPub []byte, sessionExpiry, now int64) error {
	if len(sessionPub) != 32 {
		return errors.New("totient: session key must be 32 bytes")
	}
	if err := checkWindow(sessionExpiry, now); err != nil {
		return err
	}
	tok, err := jwt.Parse(token)
	if err != nil {
		return err
	}
	_, err = checkToken(tok, modulus, chainID, loginRealm, sessionPub, sessionExpiry, now)
	return err
}

// ActionMessage is the exact byte string a session key signs for Authorize.
// Every field is length-prefixed; seq is 8 bytes big-endian.
func ActionMessage(chainID, loginRealm, callerRealm, action string, seq int64) []byte {
	var buf []byte
	buf = appendField(buf, []byte("totient/v2/action"))
	buf = appendField(buf, []byte(chainID))
	buf = appendField(buf, []byte(loginRealm))
	buf = appendField(buf, []byte(callerRealm))
	buf = appendField(buf, []byte(action))
	var b [8]byte
	binary.BigEndian.PutUint64(b[:], uint64(seq))
	return appendField(buf, b[:])
}

// mustToken runs rules 1-15 for a login whose nonce binds nonceRealm, and
// returns the parsed token and its nonce.
func mustToken(token, nonceRealm string, pub []byte, sessionExpiry, now int64) (*jwt.Token, string) {
	check(checkWindow(sessionExpiry, now))
	tok, err := jwt.Parse(token) // rules 1-4
	check(err)
	n, err := keys.Lookup(tok.KeyID) // rule 5
	check(err)
	nonce, err := checkToken(tok, n, runtime.ChainID(), nonceRealm, pub, sessionExpiry, now) // rules 6-15
	check(err)
	return tok, nonce
}

// checkWindow is rule 15 (part): the session is short and in the future.
func checkWindow(sessionExpiry, now int64) error {
	if sessionExpiry <= now || sessionExpiry > now+MaxSession {
		return ErrSessionWindow
	}
	return nil
}

// checkToken is rules 6-15 for a parsed token; it returns the bound nonce.
func checkToken(tok *jwt.Token, n []byte, chainID, loginRealm string, pub []byte, sessionExpiry, now int64) (string, error) {
	// Rules 6-9.
	if err := tok.VerifySignature(n); err != nil {
		return "", err
	}
	// Rules 10-14: the nonce must bind this chain, this realm, this key and expiry.
	want := jwt.Nonce(chainID, loginRealm, pub, sessionExpiry)
	if err := tok.CheckClaims(ClientID, now, want); err != nil {
		return "", err
	}
	// Rule 12 (rest): iat is not negative (so exp-iat cannot overflow), and
	// nbf, when present, has passed.
	if iat := tok.Claims["iat"]; iat.Kind != jwt.KindInt || iat.Int < 0 {
		return "", ErrIssuedAt
	}
	if nbf, ok := tok.Claims["nbf"]; ok && (nbf.Kind != jwt.KindInt || nbf.Int > now+jwt.MaxClockSkew) {
		return "", ErrNotBefore
	}
	// Rule 15 (rest): the session cannot outlive the token.
	if sessionExpiry > tok.Expiry() {
		return "", ErrOutlive
	}
	return want, nil
}

func authorize(loginRealm, callerRealm, sessionPubHex, action string, seq int64, sigHex string) string {
	pub := mustSessionKey(sessionPubHex)
	s := getSession(sessionPubHex)
	if s == nil {
		panic("totient: unknown session")
	}
	now := time.Now().Unix()
	if now >= s.Expires {
		panic("totient: session expired (rule 18)")
	}
	if seq != s.NextSeq {
		panic("totient: wrong sequence number (rule 18)")
	}
	if len(action) == 0 || len(action) > 512 {
		panic("totient: action must be 1 to 512 bytes")
	}
	sig, err := hex.DecodeString(sigHex)
	if err != nil || len(sig) != 64 {
		panic("totient: signature must be 64 bytes of hex")
	}
	msg := ActionMessage(runtime.ChainID(), loginRealm, callerRealm, action, seq)
	if !ed25519.Verify(pub, msg, sig) {
		panic("totient: bad session signature (rule 18)")
	}
	s.NextSeq++
	profile(s.Identity, now).Actions++
	return s.Identity
}

// useNonce enforces rule 16: each token nonce works once, until the token
// expires (after which rule 12 refuses it anyway).
func useNonce(nonce string, exp int64) {
	if usedNonces.Has(nonce) {
		panic("totient: token already used (rule 16)")
	}
	usedNonces.Set(nonce, exp)
	nonceExp.Set(expKey(exp, nonce), nonce)
}

// prune deletes up to max expired sessions and nonces, oldest first.
func prune(now int64, max int) int {
	n := 0
	for n < max {
		k, v, ok := first(&sessionExp)
		if !ok || expOf(k) > now {
			break
		}
		dropSession(v)
		n++
	}
	for n < max {
		k, v, ok := first(&nonceExp)
		if !ok || expOf(k) > now {
			break
		}
		usedNonces.Remove(v)
		nonceExp.Remove(k)
		n++
	}
	pruned += n
	return n
}

func first(t *avl.Tree) (string, string, bool) {
	var key, val string
	found := false
	t.Iterate("", "", func(k string, v any) bool {
		key, val, found = k, v.(string), true
		return true
	})
	return key, val, found
}

func dropSession(pub string) {
	s := getSession(pub)
	if s == nil {
		return
	}
	sessions.Remove(pub)
	sessionExp.Remove(expKey(s.Expires, pub))
}

func removeLink(id string) {
	v := links.Get(id)
	if v == nil {
		return
	}
	l := v.(*Link)
	links.Remove(id)
	linkOf.Remove(l.Address.String())
	chain.Emit("WalletUnlinked", "identity", id, "wallet", l.Address.String())
}

// expKey orders entries by expiry: 20-digit zero-padded seconds, then id.
func expKey(exp int64, id string) string {
	s := strconv.FormatInt(exp, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s + ":" + id
}

func expOf(k string) int64 {
	n, _ := strconv.ParseInt(k[:20], 10, 64)
	return n
}

func identityOf(tok *jwt.Token) string {
	idb := tok.Identity() // rule 17; same tag as v1, so identities carry over
	return hex.EncodeToString(idb[:])
}

func getSession(k string) *Session {
	v := sessions.Get(k)
	if v == nil {
		return nil
	}
	return v.(*Session)
}

func profile(id string, now int64) *Profile {
	if v := identities.Get(id); v != nil {
		return v.(*Profile)
	}
	p := &Profile{FirstSeen: now}
	identities.Set(id, p)
	return p
}

func mustSessionKey(h string) []byte {
	b, err := hex.DecodeString(h)
	if err != nil || len(b) != 32 || len(h) != 64 || hex.EncodeToString(b) != h {
		panic("totient: session key must be 32 bytes of lowercase hex")
	}
	return b
}

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func appendField(buf, f []byte) []byte {
	var l [2]byte
	binary.BigEndian.PutUint16(l[:], uint16(len(f)))
	buf = append(buf, l[:]...)
	return append(buf, f...)
}

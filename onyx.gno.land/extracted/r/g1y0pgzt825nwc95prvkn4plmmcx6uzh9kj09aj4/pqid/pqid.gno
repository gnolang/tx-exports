// Package pqid is a registry of post-quantum SLH-DSA (FIPS 205) identities
// that other realms can ask "did this identity authorise this action?".
//
// An identity has a string ID and one current key. It is either
//
//   - address-bound: the ID is a bech32 address, bound once by a direct call
//     from that address (Bind). After that the account key has no power here.
//   - standalone: the ID is derived from the first public key (Register), and
//     anyone may submit the registration, so the holder needs no account.
//
// From then on only the current post-quantum key can rotate or revoke the
// identity or authorise anything. Every signed message is domain-separated
// by chain ID, this realm's path, the action, the calling realm, the ID, the
// identity's epoch (rotation counter) and current key, a nonce and a deadline
// (block height); see encodeMessage. Nonces are kept per (identity, calling
// realm), plus one counter for the registry's own actions, so activity in one
// realm never invalidates a signature prepared for another. A rotation
// invalidates every signature made before it, because the epoch is signed
// and only ever grows. Deadlines may be at most MaxDeadlineWindow blocks
// ahead. Failure always panics, so the transaction reverts and nonces move
// only on success.
package pqid

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"
)

// pastKey is a key the identity held before a rotation: the key of one
// epoch. With it, anyone holding a signature from that epoch (from the
// transaction in its block) can rebuild the signed bytes and re-verify it
// after the identity has rotated (see AuthorizedMessage).
type pastKey struct {
	paramSet string
	pk       []byte
	since    int64 // height at which it became active
}

// record is the state kept for one identity.
type record struct {
	kind      string
	paramSet  string
	pk        []byte
	nonce     uint64    // registry counter: next nonce for rotate and revoke
	epoch     uint64    // number of rotations; signed in every message, never decreases
	realms    *avl.Tree // caller realm path -> uint64, next Authorize nonce
	keys      *avl.Tree // epochKey(e) -> *pastKey, every key before the current one; nil until the first rotation
	keySince  int64     // height at which the current key became active
	createdAt int64
	updatedAt int64
	uses      uint64 // successful Authorize calls
	revoked   bool   // permanent tombstone
}

var (
	selfPath string    // this realm's package path, set in init
	records  *avl.Tree // ID -> *record

	nAddress, nStandalone, nActive, nRotations, nRevocations int
	nAuthorizations                                          uint64
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	records = avl.NewTree()
	// Made here, so the deployer pays its storage (about 40 KB), not the
	// first caller, whose deposit cap (a relayer's) it would exceed.
	lastEvent = newRing(maxEvents)
}

// Bind creates the address-bound identity of the calling address. It must be
// a direct user call (MsgCall) signed by the account's master key, so the ID
// is the transaction signer. sig is a signature by the new key over the bind
// message for that address: proof of possession, which also stops anyone
// binding a key whose holder did not agree to this address. An address can
// be bound once; a revoked address can never be bound again.
func Bind(cur realm, paramSet string, pk []byte, deadline int64, sig []byte) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("pqid: Bind must be a direct user call (maketx call)")
	}
	if _, _, _, isSession := runtime.GetSessionInfo(); isSession {
		// A session key is a delegated, possibly short-lived and widely
		// held credential; binding is the one step that must come from the
		// account's own key.
		panic("pqid: Bind must be signed by the account's master key, not a session key")
	}
	create(KindAddress, string(caller.Address()), ActionBind, paramSet, pk, deadline, sig)
}

// Register creates a standalone identity whose ID is derived from pk (see
// StandaloneID) and returns the ID. sig is a signature by pk over the
// register message: proof of possession. Anyone may submit it, for example a
// relayer paying the gas for someone without an account. The ID stays the
// same across rotations, and a revoked ID can never be registered again.
func Register(cur realm, paramSet string, pk []byte, deadline int64, sig []byte) string {
	checkKey(paramSet, pk)
	id := standaloneID(paramSet, pk)
	create(KindStandalone, id, ActionRegister, paramSet, pk, deadline, sig)
	return id
}

func create(kind, id, action, paramSet string, pk []byte, deadline int64, sig []byte) {
	checkKey(paramSet, pk)
	checkSigLen(paramSet, sig)
	checkDeadline(deadline)
	if v, ok := records.Get(id).(*record); ok {
		if v.revoked {
			panic("pqid: " + id + " was revoked and cannot be created again")
		}
		panic("pqid: " + id + " already has a key; use Rotate")
	}
	msg := encodeMessage(action, "", id, 0, keyHash(pk), 0, deadline, keyPayload(paramSet, pk))
	if !verify(paramSet, pk, msg, sig) {
		panic("pqid: invalid proof-of-possession signature")
	}

	h := runtime.ChainHeight()
	records.Set(id, &record{
		kind:      kind,
		paramSet:  paramSet,
		pk:        clone(pk),
		realms:    avl.NewTree(),
		keySince:  h,
		createdAt: h,
		updatedAt: h,
	})
	if kind == KindAddress {
		nAddress++
	} else {
		nStandalone++
	}
	nActive++
	logEvent(action, id, "", 0, KeyID(pk))
	chain.Emit("PQCreate", "id", id, "kind", kind, "key", KeyID(pk), "param", paramSet)
}

// Rotate replaces the key of identity id with newPk and increments the
// identity's epoch. It needs two signatures over the same fields (epoch,
// current key, registry counter, deadline, new parameter set and key): sig
// by the current key (action "rotate"), and newSig by the new key (action
// "rotate-new"), which proves the new key is held, so an identity cannot be
// rotated to a key nobody controls by mistake. Anyone may submit it; the
// account key is neither needed nor sufficient. Every signature made before
// the rotation stops verifying, because it names the old epoch.
func Rotate(cur realm, id string, newParamSet string, newPk []byte, deadline int64, sig []byte, newSig []byte) {
	rec := mustActive(id)
	checkKey(newParamSet, newPk)
	if newParamSet == rec.paramSet && bytesEqual(newPk, rec.pk) {
		panic("pqid: new key equals the current key")
	}
	checkSigLen(rec.paramSet, sig)
	checkSigLen(newParamSet, newSig)
	checkDeadline(deadline)
	payload := keyPayload(newParamSet, newPk)
	curKey := keyHash(rec.pk)
	if !verify(rec.paramSet, rec.pk, encodeMessage(ActionRotate, "", id, rec.epoch, curKey, rec.nonce, deadline, payload), sig) {
		panic("pqid: invalid signature by the current key")
	}
	if !verify(newParamSet, newPk, encodeMessage(ActionRotateNew, "", id, rec.epoch, curKey, rec.nonce, deadline, payload), newSig) {
		panic("pqid: invalid proof-of-possession signature by the new key")
	}

	used := rec.nonce
	old := KeyID(rec.pk)
	h := runtime.ChainHeight()
	if rec.keys == nil {
		rec.keys = avl.NewTree()
	}
	rec.keys.Set(epochKey(rec.epoch), &pastKey{paramSet: rec.paramSet, pk: rec.pk, since: rec.keySince})
	rec.nonce++
	rec.epoch++
	rec.paramSet = newParamSet
	rec.pk = clone(newPk)
	rec.keySince = h
	rec.updatedAt = h
	nRotations++
	logEvent(ActionRotate, id, "", used, KeyID(newPk))
	chain.Emit("PQRotate", "id", id, "old_key", old, "new_key", KeyID(newPk),
		"nonce", strconv.FormatUint(used, 10), "epoch", strconv.FormatUint(rec.epoch, 10))
}

// Revoke permanently disables identity id. sig must be by the current key
// over the revoke message. The ID stays a tombstone: it can never be bound,
// registered or used again, so an attacker who later breaks an account key
// cannot bind a key of their own to that address.
func Revoke(cur realm, id string, deadline int64, sig []byte) {
	rec := mustActive(id)
	checkSigLen(rec.paramSet, sig)
	checkDeadline(deadline)
	if !verify(rec.paramSet, rec.pk, encodeMessage(ActionRevoke, "", id, rec.epoch, keyHash(rec.pk), rec.nonce, deadline, nil), sig) {
		panic("pqid: invalid signature by the current key")
	}

	used := rec.nonce
	rec.nonce++
	rec.revoked = true
	rec.updatedAt = runtime.ChainHeight()
	nActive--
	nRevocations++
	logEvent(ActionRevoke, id, "", used, KeyID(rec.pk))
	chain.Emit("PQRevoke", "id", id, "key", KeyID(rec.pk), "nonce", strconv.FormatUint(used, 10))
}

// Authorize is the primitive for other realms. It checks that the current
// key of identity id signed payload for the calling realm, in the identity's
// current epoch, at that realm's next nonce for id, with a deadline not yet
// passed and at most MaxDeadlineWindow blocks ahead, and then increments that
// nonce. The calling realm's package path (cur.Previous().PkgPath()) is part
// of the signed message and selects the nonce, so a signature made for one
// realm is useless in any other and activity in one realm does not move
// another realm's nonce. Only non-ephemeral realms may call it.
//
// It returns the nonce that was consumed, the epoch the signature named and
// the ID of the key that signed, and emits them in its event. A realm that
// stores these with the deadline and payload lets anyone rebuild the signed
// bytes later with AuthorizedMessage and re-verify the signature from the
// transaction, even after the identity has rotated. On any failure it
// panics, which aborts the caller's transaction.
func Authorize(cur realm, id string, deadline int64, payload string, sig []byte) (nonce uint64, epoch uint64, keyID string) {
	caller := cur.Previous()
	if !caller.IsCode() || caller.IsEphemeral() {
		panic("pqid: Authorize must be called by a realm")
	}
	callerPath := caller.PkgPath()
	if len(payload) > MaxPayload {
		panic("pqid: payload longer than " + strconv.Itoa(MaxPayload) + " bytes")
	}
	rec := mustActive(id)
	checkSigLen(rec.paramSet, sig)
	checkDeadline(deadline)
	nonce = realmNonce(rec, callerPath)
	msg := encodeMessage(ActionAuthorize, callerPath, id, rec.epoch, keyHash(rec.pk), nonce, deadline, []byte(payload))
	if !verify(rec.paramSet, rec.pk, msg, sig) {
		panic("pqid: invalid signature for " + callerPath)
	}

	rec.realms.Set(callerPath, nonce+1)
	rec.uses++
	rec.updatedAt = runtime.ChainHeight()
	nAuthorizations++
	keyID = KeyID(rec.pk)
	logEvent(ActionAuthorize, id, callerPath, nonce, keyID)
	chain.Emit("PQAuthorize", "id", id, "realm", callerPath, "key", keyID,
		"nonce", strconv.FormatUint(nonce, 10), "epoch", strconv.FormatUint(rec.epoch, 10),
		"deadline", strconv.FormatInt(deadline, 10))
	return nonce, rec.epoch, keyID
}

// Read-only helpers. They are plain functions, callable from other realms
// and with `gnokey query vm/qeval`. They do not panic on a malformed ID.

// RealmPath returns this realm's package path, the registry path in every
// signed message.
func RealmPath() string { return selfPath }

// Status returns "none", "active" or "revoked".
func Status(id string) string {
	rec, ok := records.Get(id).(*record)
	switch {
	case !ok:
		return "none"
	case rec.revoked:
		return "revoked"
	}
	return "active"
}

// IsActive reports whether id has a usable post-quantum key.
func IsActive(id string) bool { return Status(id) == "active" }

// KindOf returns "address", "standalone", or "" if id does not exist.
func KindOf(id string) string {
	if rec, ok := records.Get(id).(*record); ok {
		return rec.kind
	}
	return ""
}

// KeyOf returns the parameter set and base64 public key of id, or two empty
// strings if it does not exist. A revoked identity still reports its last
// key.
func KeyOf(id string) (string, string) {
	rec, ok := records.Get(id).(*record)
	if !ok {
		return "", ""
	}
	return rec.paramSet, encodeB64(rec.pk)
}

// KeyStateOf returns whether id is active, its epoch and the ID of its
// current key (KeyID). Realms pass it to p/pqadmin, which uses it to tell
// whether the identity that made an offer still holds the key it signed
// with.
func KeyStateOf(id string) (active bool, epoch uint64, keyID string) {
	rec, ok := records.Get(id).(*record)
	if !ok {
		return false, 0, ""
	}
	return !rec.revoked, rec.epoch, KeyID(rec.pk)
}

// KeyAt returns the parameter set and base64 public key that id held at
// epoch, and the height at which that key became active. Every key an
// identity has held is kept, so a signature made at any past epoch can be
// re-verified. Unknown identities and future epochs give "", "", 0.
func KeyAt(id string, epoch uint64) (paramSet string, pkB64 string, since int64) {
	param, pk, since := keyAt(id, epoch)
	if pk == nil {
		return "", "", 0
	}
	return param, encodeB64(pk), since
}

func keyAt(id string, epoch uint64) (string, []byte, int64) {
	rec, ok := records.Get(id).(*record)
	switch {
	case !ok || epoch > rec.epoch:
		return "", nil, 0
	case epoch == rec.epoch:
		return rec.paramSet, rec.pk, rec.keySince
	}
	k := rec.keys.Get(epochKey(epoch)).(*pastKey)
	return k.paramSet, k.pk, k.since
}

// AuthorizedMessage returns, base64-encoded, the message that the key of id
// at epoch signed for an Authorize by callerRealm with this nonce, deadline
// and payload: the fields a realm stores from Authorize's return values. It
// is a pure rebuild for re-verification. It does not check that such an
// authorisation happened, nor the deadline (which has usually passed). The
// chain ID is the current one. It panics if id has no key at epoch.
func AuthorizedMessage(callerRealm string, id string, epoch uint64, nonce uint64, deadline int64, payload string) string {
	if callerRealm == "" {
		panic("pqid: caller realm path is required")
	}
	kindOf(id)
	_, pk, _ := keyAt(id, epoch)
	if pk == nil {
		panic("pqid: " + id + " has no key at epoch " + strconv.FormatUint(epoch, 10))
	}
	return encodeB64(encodeMessage(ActionAuthorize, callerRealm, id, epoch, keyHash(pk), nonce, deadline, []byte(payload)))
}

// NonceOf returns the registry counter of id: the nonce the next Rotate or
// Revoke signature must carry.
func NonceOf(id string) uint64 {
	if rec, ok := records.Get(id).(*record); ok {
		return rec.nonce
	}
	return 0
}

// EpochOf returns the epoch of id: the number of rotations so far, which
// every signature for id must carry.
func EpochOf(id string) uint64 {
	if rec, ok := records.Get(id).(*record); ok {
		return rec.epoch
	}
	return 0
}

// DeadlineWindow returns MaxDeadlineWindow: a signature's deadline may be at
// most this many blocks after the height at which it is used.
func DeadlineWindow() int64 { return MaxDeadlineWindow }

// RealmNonceOf returns the nonce the next Authorize signature of id for the
// realm at callerRealm must carry.
func RealmNonceOf(id string, callerRealm string) uint64 {
	if rec, ok := records.Get(id).(*record); ok {
		return realmNonce(rec, callerRealm)
	}
	return 0
}

// StandaloneID returns the ID that Register would give to this key.
func StandaloneID(paramSet string, pkB64 string) string {
	pk := decodeB64("public key", pkB64)
	checkKey(paramSet, pk)
	return standaloneID(paramSet, pk)
}

// The Digest helpers return, base64-encoded, the exact message a client must
// sign (with context string Context). They use the current chain ID and
// nonce, and refuse a deadline that has already passed, so the client never
// rebuilds the format itself.

// DigestBind returns the message the new key signs for Bind by addr.
func DigestBind(addr address, paramSet string, pkB64 string, deadline int64) string {
	id := string(addr)
	if kindOf(id) != KindAddress {
		panic("pqid: Bind needs an address")
	}
	return digestCreate(ActionBind, id, paramSet, decodeB64("public key", pkB64), deadline)
}

// DigestRegister returns the message the new key signs for Register.
func DigestRegister(paramSet string, pkB64 string, deadline int64) string {
	pk := decodeB64("public key", pkB64)
	checkKey(paramSet, pk)
	return digestCreate(ActionRegister, standaloneID(paramSet, pk), paramSet, pk, deadline)
}

func digestCreate(action, id, paramSet string, pk []byte, deadline int64) string {
	checkKey(paramSet, pk)
	checkDeadline(deadline)
	if records.Has(id) {
		panic("pqid: " + id + " already exists or was revoked")
	}
	return encodeB64(encodeMessage(action, "", id, 0, keyHash(pk), 0, deadline, keyPayload(paramSet, pk)))
}

// DigestRotate returns the message the CURRENT key of id signs to rotate to
// (newParamSet, newPk).
func DigestRotate(id string, newParamSet string, newPkB64 string, deadline int64) string {
	return digestRotate(ActionRotate, id, newParamSet, newPkB64, deadline)
}

// DigestRotateNew returns the message the NEW key signs for the same
// rotation (its proof of possession).
func DigestRotateNew(id string, newParamSet string, newPkB64 string, deadline int64) string {
	return digestRotate(ActionRotateNew, id, newParamSet, newPkB64, deadline)
}

func digestRotate(action, id, newParamSet, newPkB64 string, deadline int64) string {
	pk := decodeB64("public key", newPkB64)
	checkKey(newParamSet, pk)
	rec := mustActive(id)
	checkDeadline(deadline)
	return encodeB64(encodeMessage(action, "", id, rec.epoch, keyHash(rec.pk), rec.nonce, deadline, keyPayload(newParamSet, pk)))
}

// DigestRevoke returns the message the current key of id signs to revoke it.
func DigestRevoke(id string, deadline int64) string {
	rec := mustActive(id)
	checkDeadline(deadline)
	return encodeB64(encodeMessage(ActionRevoke, "", id, rec.epoch, keyHash(rec.pk), rec.nonce, deadline, nil))
}

// DigestAuthorize returns the message the current key of id signs so that
// the realm at callerRealm can call Authorize(id, deadline, payload, sig).
// Realms built on pqid normally wrap it so clients do not assemble payloads
// either.
func DigestAuthorize(callerRealm string, id string, deadline int64, payload string) string {
	if callerRealm == "" {
		panic("pqid: caller realm path is required")
	}
	if len(payload) > MaxPayload {
		panic("pqid: payload longer than " + strconv.Itoa(MaxPayload) + " bytes")
	}
	rec := mustActive(id)
	checkDeadline(deadline)
	nonce := realmNonce(rec, callerRealm)
	return encodeB64(encodeMessage(ActionAuthorize, callerRealm, id, rec.epoch, keyHash(rec.pk), nonce, deadline, []byte(payload)))
}

func realmNonce(rec *record, callerRealm string) uint64 {
	if v, ok := rec.realms.Get(callerRealm).(uint64); ok {
		return v
	}
	return 0
}

func mustActive(id string) *record {
	kindOf(id)
	rec, ok := records.Get(id).(*record)
	if !ok {
		panic("pqid: no identity " + id)
	}
	if rec.revoked {
		panic("pqid: identity " + id + " was revoked")
	}
	return rec
}

// epochKey is the history key of an epoch: 20 decimal digits, so the tree
// iterates in epoch order.
func epochKey(e uint64) string {
	s := strconv.FormatUint(e, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func clone(b []byte) []byte {
	c := make([]byte, len(b))
	copy(c, b)
	return c
}

func bytesEqual(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

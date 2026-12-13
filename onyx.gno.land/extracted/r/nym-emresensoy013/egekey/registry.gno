package egekey

// EgeKey device registry.
//
// What a registration proves: the device's secp256k1 key signed a native Gno.land transaction
// (a direct MsgCall, so the caller address is the device key's address), and the public key
// it published hashes to that address. That is proof of KEY OWNERSHIP only. It is not
// hardware attestation: nothing here shows that the key lives in a secure element, or in an
// EgeKey at all.
//
// Lifecycle: the device calls Register naming an owner -> "pending"; that owner calls Accept
// -> "active"; the device or the owner calls Revoke -> "revoked". Every step goes one way. A
// device address is registered at most once, and a revoked device cannot come back.
// Replaying a transaction is stopped by the chain (account sequence); replaying an action
// is stopped by these one-way states.

import (
	"chain"
	"chain/runtime"
	"crypto/bech32"
	"crypto/sha256"
	"encoding/hex"
	"strconv"

	"gno.land/p/nt/avl/v0"
)

const (
	StatusPending = "pending"
	StatusActive  = "active"
	StatusRevoked = "revoked"

	maxLabel = 32

	// Register, Accept and Revoke take the signer of the transaction as the actor, and only for
	// a direct MsgCall: code realms and MsgRun scripts cannot act for a device or an owner.
	errNotUserCall = "must be called directly by a user transaction (MsgCall)"
)

type device struct {
	addr       address
	pubKey     string // compressed SEC1, lower-case hex
	owner      address
	label      string
	status     string
	seq        int   // registration number, from 1
	registered int64 // block heights
	activated  int64
	revoked    int64
	revokedBy  address
}

var (
	devices  avl.Tree // device address -> *device
	bySeq    avl.Tree // zero-padded registration number -> device address
	nActive  int
	nPending int
	nRevoked int
)

// Register records the caller as a device owned by owner. The caller must be the device
// itself, signing a direct MsgCall; pubKeyHex is its compressed secp256k1 public key.
func Register(cur realm, pubKeyHex, owner, label string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(errNotUserCall)
	}
	caller := prev.Address()
	if devices.Has(caller.String()) {
		panic("device already registered")
	}
	if err := checkPubKey(pubKeyHex, caller); err != "" {
		panic(err)
	}
	ownerAddr := address(owner)
	if !ownerAddr.IsValid() {
		panic("invalid owner address")
	}
	if ownerAddr == caller {
		panic("a device cannot own itself")
	}
	if err := checkLabel(label); err != "" {
		panic(err)
	}

	d := &device{
		addr:       caller,
		pubKey:     pubKeyHex,
		owner:      ownerAddr,
		label:      label,
		status:     StatusPending,
		seq:        devices.Size() + 1,
		registered: runtime.ChainHeight(),
	}
	devices.Set(caller.String(), d)
	bySeq.Set(seqKey(d.seq), caller.String())
	nPending++
	chain.Emit("DeviceRegistered", "device", caller.String(), "owner", ownerAddr.String())
}

// Accept activates a pending device. Only the owner the device named may accept it.
func Accept(cur realm, deviceAddr string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(errNotUserCall)
	}
	caller := prev.Address()
	d := mustDevice(deviceAddr)
	if caller != d.owner {
		panic("only the device owner can accept it")
	}
	if d.status != StatusPending {
		panic("device is not pending")
	}
	d.status = StatusActive
	d.activated = runtime.ChainHeight()
	nPending--
	nActive++
	chain.Emit("DeviceActivated", "device", d.addr.String(), "owner", d.owner.String())
}

// Revoke ends a device for good. The device itself or its owner may revoke it.
func Revoke(cur realm, deviceAddr string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(errNotUserCall)
	}
	caller := prev.Address()
	d := mustDevice(deviceAddr)
	if caller != d.owner && caller != d.addr {
		panic("only the device or its owner can revoke it")
	}
	switch d.status {
	case StatusPending:
		nPending--
	case StatusActive:
		nActive--
	default:
		panic("device is already revoked")
	}
	d.status = StatusRevoked
	d.revoked = runtime.ChainHeight()
	d.revokedBy = caller
	nRevoked++
	chain.Emit("DeviceRevoked", "device", d.addr.String(), "by", caller.String())
}

// Status returns "pending", "active", "revoked", or "" for an unknown device.
func Status(deviceAddr string) string {
	v := devices.Get(deviceAddr)
	if v == nil {
		return ""
	}
	return v.(*device).status
}

// OwnerOf returns the owner a device named, or "" for an unknown device.
func OwnerOf(deviceAddr string) address {
	v := devices.Get(deviceAddr)
	if v == nil {
		return ""
	}
	return v.(*device).owner
}

// PubKeyOf returns the device's compressed public key (hex), or "".
func PubKeyOf(deviceAddr string) string {
	v := devices.Get(deviceAddr)
	if v == nil {
		return ""
	}
	return v.(*device).pubKey
}

// Counts returns the number of registered, active, pending and revoked devices.
func Counts() (total, active, pending, revoked int) {
	return devices.Size(), nActive, nPending, nRevoked
}

func mustDevice(deviceAddr string) *device {
	v := devices.Get(deviceAddr)
	if v == nil {
		panic("unknown device")
	}
	return v.(*device)
}

// checkPubKey requires a 33-byte compressed secp256k1 key whose tm2 address,
// bech32("g", RIPEMD160(SHA256(key))), is addr. Returns "" if it is.
func checkPubKey(pubKeyHex string, addr address) string {
	if len(pubKeyHex) != 66 {
		return "public key must be 33 bytes (66 hex characters)"
	}
	for _, c := range pubKeyHex {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return "public key must be lower-case hex"
		}
	}
	pub, err := hex.DecodeString(pubKeyHex)
	if err != nil || (pub[0] != 0x02 && pub[0] != 0x03) {
		return "public key must be compressed SEC1 (02/03 prefix)"
	}
	sum := sha256.Sum256(pub)
	h := ripemd160(sum[:])
	derived, err := bech32.EncodeFromBase256("g", h[:])
	if err != nil {
		return "address encoding failed"
	}
	if address(derived) != addr {
		return "public key does not belong to the caller address"
	}
	return ""
}

func checkLabel(label string) string {
	if len(label) == 0 || len(label) > maxLabel {
		return "label must be 1 to 32 characters"
	}
	for _, c := range label {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == ' ' || c == '-' ||
			c == '_' || c == '.') {
			return "label may only use letters, digits, space, - _ ."
		}
	}
	return ""
}

func seqKey(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

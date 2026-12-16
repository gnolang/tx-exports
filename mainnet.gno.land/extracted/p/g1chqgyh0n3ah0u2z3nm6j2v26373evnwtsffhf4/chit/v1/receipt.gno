// Package chit defines Chit payment receipts: the message an agent signs for
// each paid call, and the checks a realm or a provider runs before trusting it.
//
// A receipt carries the cumulative amount paid on one channel, so the latest
// receipt covers every earlier one. The signed message is:
//
//	"CHIT_V1/receipt"
//	u16 big-endian len(chainID) || chainID
//	u16 big-endian len(realmPath) || realmPath
//	u64 big-endian channelID
//	u64 big-endian cumulative (ugnot)
//
// It binds the chain ID and the settling realm, so a receipt signed for one
// network never verifies on a network with another chain ID, and a receipt for
// one realm never verifies in another. Within one realm, channelID must never
// be reused, even after a channel closes: the realm assigns it from a counter
// that only grows, which keeps an old receipt from paying out of a new channel.
package chit

import (
	"crypto/ed25519"
	"encoding/binary"
	"errors"
)

// ReceiptDomain prefixes every receipt message and keeps it distinct from any
// other message type Chit signs.
const ReceiptDomain = "CHIT_V1/receipt"

const (
	// PubKeySize is the length of an Ed25519 public key.
	PubKeySize = 32
	// SignatureSize is the length of an Ed25519 signature.
	SignatureSize = 64

	maxFieldLen = 1<<16 - 1
)

var (
	ErrEmptyChainID     = errors.New("chit: empty chain ID")
	ErrEmptyRealm       = errors.New("chit: empty realm path")
	ErrFieldTooLong     = errors.New("chit: field longer than 65535 bytes")
	ErrBadPubKey        = errors.New("chit: public key must be 32 bytes")
	ErrSmallOrderPubKey = errors.New("chit: public key has small order")
	ErrBadSignature     = errors.New("chit: signature must be 64 bytes")
	ErrInvalidSignature = errors.New("chit: invalid receipt signature")
)

// EncodeReceipt returns the exact bytes an agent signs for a receipt.
func EncodeReceipt(chainID, realmPath string, channelID uint64, cumulative int64) ([]byte, error) {
	if chainID == "" {
		return nil, ErrEmptyChainID
	}
	if realmPath == "" {
		return nil, ErrEmptyRealm
	}
	if len(chainID) > maxFieldLen || len(realmPath) > maxFieldLen {
		return nil, ErrFieldTooLong
	}
	if cumulative < 0 {
		return nil, ErrNegativeAmount
	}

	msg := make([]byte, 0, len(ReceiptDomain)+2+len(chainID)+2+len(realmPath)+8+8)
	msg = append(msg, ReceiptDomain...)
	msg = binary.BigEndian.AppendUint16(msg, uint16(len(chainID)))
	msg = append(msg, chainID...)
	msg = binary.BigEndian.AppendUint16(msg, uint16(len(realmPath)))
	msg = append(msg, realmPath...)
	msg = binary.BigEndian.AppendUint64(msg, channelID)
	msg = binary.BigEndian.AppendUint64(msg, uint64(cumulative))
	return msg, nil
}

// VerifyReceipt checks that sig is the channel key's signature over the
// receipt for channelID and cumulative, on chainID and settled by realmPath.
func VerifyReceipt(pubKey []byte, chainID, realmPath string, channelID uint64, cumulative int64, sig []byte) error {
	if err := ValidatePubKey(pubKey); err != nil {
		return err
	}
	if len(sig) != SignatureSize {
		return ErrBadSignature
	}
	msg, err := EncodeReceipt(chainID, realmPath, channelID, cumulative)
	if err != nil {
		return err
	}
	if !ed25519.Verify(pubKey, msg, sig) {
		return ErrInvalidSignature
	}
	return nil
}

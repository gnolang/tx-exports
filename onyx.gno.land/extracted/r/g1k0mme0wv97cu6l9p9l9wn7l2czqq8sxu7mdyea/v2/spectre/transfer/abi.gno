package transfer

import (
	"bytes"
	"errors"
	"math"
)

// PacketData is ICS20's FungibleTokenPacketData. On the wire it is Solidity's
// abi.encode of Spectre's IICS20TransferMsgs.FungibleTokenPacketData
// (string denom, string sender, string receiver, uint256 amount, string memo),
// the application/x-solidity-abi encoding ibc-go v10 also speaks. Amount is
// int64 because gno coins and GRC20 balances are.
type PacketData struct {
	Denom    string
	Sender   string
	Receiver string
	Amount   int64
	Memo     string
}

func word(v uint64) []byte {
	w := make([]byte, 32)
	for i := 31; v > 0; i-- {
		w[i] = byte(v)
		v >>= 8
	}
	return w
}

func encString(s string) []byte {
	out := append(word(uint64(len(s))), s...)
	if pad := len(s) % 32; pad != 0 {
		out = append(out, make([]byte, 32-pad)...)
	}
	return out
}

// Encode returns abi.encode(data), byte-identical to Solidity's.
func (d PacketData) Encode() []byte {
	var head, tail []byte
	off := uint64(5 * 32)
	str := func(s string) {
		head = append(head, word(off)...)
		t := encString(s)
		tail = append(tail, t...)
		off += uint64(len(t))
	}
	str(d.Denom)
	str(d.Sender)
	str(d.Receiver)
	head = append(head, word(uint64(d.Amount))...)
	str(d.Memo)
	return append(append(word(32), head...), tail...)
}

var errABI = errors.New("invalid ABI FungibleTokenPacketData")

// readUint reads the 32-byte word at off as a uint64; ok is false if the word
// is out of bounds or does not fit.
func readUint(bz []byte, off uint64) (uint64, bool) {
	if off > uint64(len(bz)) || uint64(len(bz))-off < 32 {
		return 0, false
	}
	for _, b := range bz[off : off+24] {
		if b != 0 {
			return 0, false
		}
	}
	var v uint64
	for _, b := range bz[off+24 : off+32] {
		v = v<<8 | uint64(b)
	}
	return v, true
}

// readString reads the string whose offset (relative to the tuple at byte 32)
// is the head word at index i.
func readString(bz []byte, i uint64) (string, error) {
	rel, ok := readUint(bz, 32+32*i)
	if !ok || rel > uint64(len(bz)) {
		return "", errABI
	}
	n, ok := readUint(bz, 32+rel)
	if !ok || n > uint64(len(bz)) || 64+rel+n > uint64(len(bz)) {
		return "", errABI
	}
	return string(bz[64+rel : 64+rel+n]), nil
}

// DecodePacketData decodes abi.encode(FungibleTokenPacketData). It never
// panics, and it accepts only the canonical encoding (what Solidity's
// abi.encode and ibc-go produce): anything else, including trailing bytes,
// dirty padding and amounts above math.MaxInt64, is an error.
func DecodePacketData(bz []byte) (PacketData, error) {
	var d PacketData
	if first, ok := readUint(bz, 0); !ok || first != 32 {
		return d, errABI
	}
	var err error
	if d.Denom, err = readString(bz, 0); err != nil {
		return d, err
	}
	if d.Sender, err = readString(bz, 1); err != nil {
		return d, err
	}
	if d.Receiver, err = readString(bz, 2); err != nil {
		return d, err
	}
	amount, ok := readUint(bz, 32+32*3)
	if !ok || amount > math.MaxInt64 {
		return d, errors.New("amount does not fit int64")
	}
	d.Amount = int64(amount)
	if d.Memo, err = readString(bz, 4); err != nil {
		return d, err
	}
	if !bytes.Equal(d.Encode(), bz) {
		return d, errors.New("non-canonical ABI encoding")
	}
	return d, nil
}

package btcspv

import (
	"encoding/binary"
	"errors"
)

var (
	ErrTxTruncated = errors.New("btcspv: transaction is truncated")
	ErrTxTrailing  = errors.New("btcspv: transaction has trailing bytes")
	ErrTxEmpty     = errors.New("btcspv: transaction has no inputs or no outputs")
	ErrTxTooLarge  = errors.New("btcspv: transaction field is too large")
	// A 64-byte transaction can be confused with an inner Merkle node
	// (CVE-2017-12842), so it is never accepted as a payment proof.
	ErrTx64 = errors.New("btcspv: 64-byte transactions are rejected")
)

// maxTxSize bounds what ParseTx accepts (Bitcoin's standard limit is 400k weight).
const maxTxSize = 400_000

// TxOutput is one output: an amount in satoshis and its locking script.
type TxOutput struct {
	Value  uint64
	Script []byte
}

// Tx is a parsed Bitcoin transaction.
type Tx struct {
	TxID     Hash // hash of the serialization without witness data, internal order
	Version  int32
	Inputs   int
	Outputs  []TxOutput
	LockTime uint32
	Segwit   bool
	Coinbase bool
}

type reader struct {
	b   []byte
	pos int
	err error
}

func (r *reader) take(n int) []byte {
	if r.err != nil {
		return nil
	}
	if n < 0 || r.pos+n > len(r.b) {
		r.err = ErrTxTruncated
		return nil
	}
	s := r.b[r.pos : r.pos+n]
	r.pos += n
	return s
}

func (r *reader) u32() uint32 {
	s := r.take(4)
	if s == nil {
		return 0
	}
	return binary.LittleEndian.Uint32(s)
}

func (r *reader) u64() uint64 {
	s := r.take(8)
	if s == nil {
		return 0
	}
	return binary.LittleEndian.Uint64(s)
}

// varint reads Bitcoin's CompactSize integer and bounds it by the bytes left,
// so a hostile count cannot make the parser allocate or loop without end.
func (r *reader) varint() int {
	s := r.take(1)
	if s == nil {
		return 0
	}
	var v uint64
	switch s[0] {
	case 0xfd:
		if t := r.take(2); t != nil {
			v = uint64(binary.LittleEndian.Uint16(t))
		}
	case 0xfe:
		v = uint64(r.u32())
	case 0xff:
		v = r.u64()
	default:
		v = uint64(s[0])
	}
	if r.err == nil && v > uint64(len(r.b)-r.pos) {
		r.err = ErrTxTooLarge
		return 0
	}
	return int(v)
}

// ParseTx decodes a raw transaction (with or without witness data) and
// computes its txid.
func ParseTx(raw []byte) (Tx, error) {
	var tx Tx
	if len(raw) > maxTxSize {
		return tx, ErrTxTooLarge
	}
	r := &reader{b: raw}
	tx.Version = int32(r.u32())

	// Segwit serialization: marker 0x00, flag 0x01, then inputs.
	if len(raw) > 6 && raw[4] == 0x00 && raw[5] == 0x01 {
		tx.Segwit = true
		r.take(2)
	}
	ioStart := r.pos

	tx.Inputs = r.varint()
	if r.err == nil && tx.Inputs == 0 {
		return tx, ErrTxEmpty
	}
	for i := 0; i < tx.Inputs && r.err == nil; i++ {
		prev := r.take(36)
		r.take(r.varint()) // scriptSig
		r.u32()            // sequence
		if i == 0 && tx.Inputs == 1 && prev != nil && isNullOutpoint(prev) {
			tx.Coinbase = true
		}
	}

	n := r.varint()
	if r.err == nil && n == 0 {
		return tx, ErrTxEmpty
	}
	for i := 0; i < n && r.err == nil; i++ {
		value := r.u64()
		script := r.take(r.varint())
		if r.err == nil {
			tx.Outputs = append(tx.Outputs, TxOutput{Value: value, Script: append([]byte{}, script...)})
		}
	}
	ioEnd := r.pos

	if tx.Segwit {
		for i := 0; i < tx.Inputs && r.err == nil; i++ {
			items := r.varint()
			for j := 0; j < items && r.err == nil; j++ {
				r.take(r.varint())
			}
		}
	}
	tx.LockTime = r.u32()
	if r.err != nil {
		return tx, r.err
	}
	if r.pos != len(raw) {
		return tx, ErrTxTrailing
	}

	stripped := make([]byte, 0, 8+ioEnd-ioStart)
	stripped = append(stripped, raw[0:4]...)
	stripped = append(stripped, raw[ioStart:ioEnd]...)
	stripped = append(stripped, raw[len(raw)-4:]...)
	if len(stripped) == 64 {
		return tx, ErrTx64
	}
	tx.TxID = DoubleSHA256(stripped)
	return tx, nil
}

func isNullOutpoint(b []byte) bool {
	for i := 0; i < 32; i++ {
		if b[i] != 0 {
			return false
		}
	}
	return b[32] == 0xff && b[33] == 0xff && b[34] == 0xff && b[35] == 0xff
}

// PaidTo returns the total value of the outputs whose script equals script.
func (tx Tx) PaidTo(script []byte) uint64 {
	var total uint64
	for _, o := range tx.Outputs {
		if string(o.Script) == string(script) {
			total += o.Value
		}
	}
	return total
}

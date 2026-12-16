package ibc

import "errors"

// Minimal proto3 codec for Packet, Payload and Acknowledgement only. Encoding
// matches gogoproto's Marshal byte for byte (fields in number order, zero
// scalars omitted, non-nullable repeated messages always emitted). Decoding
// fails closed on unknown fields, wrong wire types and truncated input.

const (
	wireVarint = 0
	wireBytes  = 2
)

func appendVarint(b []byte, v uint64) []byte {
	for v >= 0x80 {
		b = append(b, byte(v)|0x80)
		v >>= 7
	}
	return append(b, byte(v))
}

func appendUint(b []byte, field int, v uint64) []byte {
	if v == 0 {
		return b
	}
	return appendVarint(appendVarint(b, uint64(field)<<3|wireVarint), v)
}

func appendField(b []byte, field int, v []byte) []byte {
	b = appendVarint(b, uint64(field)<<3|wireBytes)
	b = appendVarint(b, uint64(len(v)))
	return append(b, v...)
}

func appendNonEmpty(b []byte, field int, v []byte) []byte {
	if len(v) == 0 {
		return b
	}
	return appendField(b, field, v)
}

// Marshal returns the protobuf encoding of the payload.
func (p Payload) Marshal() []byte {
	var b []byte
	b = appendNonEmpty(b, 1, []byte(p.SourcePort))
	b = appendNonEmpty(b, 2, []byte(p.DestinationPort))
	b = appendNonEmpty(b, 3, []byte(p.Version))
	b = appendNonEmpty(b, 4, []byte(p.Encoding))
	b = appendNonEmpty(b, 5, p.Value)
	return b
}

// Marshal returns the protobuf encoding of the packet, as ibc-go emits it in
// encoded_packet_hex.
func (p Packet) Marshal() []byte {
	var b []byte
	b = appendUint(b, 1, p.Sequence)
	b = appendNonEmpty(b, 2, []byte(p.SourceClient))
	b = appendNonEmpty(b, 3, []byte(p.DestinationClient))
	b = appendUint(b, 4, p.TimeoutTimestamp)
	for _, pd := range p.Payloads {
		b = appendField(b, 5, pd.Marshal())
	}
	return b
}

// Marshal returns the protobuf encoding of the acknowledgement.
func (a Acknowledgement) Marshal() []byte {
	return marshalRepeatedBytes(a.AppAcknowledgements)
}

func marshalRepeatedBytes(list [][]byte) []byte {
	var b []byte
	for _, v := range list {
		b = appendField(b, 1, v)
	}
	return b
}

type protoReader struct {
	b []byte
	i int
}

func (r *protoReader) done() bool { return r.i >= len(r.b) }

func (r *protoReader) varint() (uint64, error) {
	var v uint64
	for shift := uint(0); shift < 64; shift += 7 {
		if r.i >= len(r.b) {
			return 0, errors.New("proto: truncated varint")
		}
		c := r.b[r.i]
		r.i++
		if shift == 63 && c > 1 {
			return 0, errors.New("proto: varint overflow")
		}
		v |= uint64(c&0x7f) << shift
		if c < 0x80 {
			return v, nil
		}
	}
	return 0, errors.New("proto: varint overflow")
}

// tag reads a field tag and checks the wire type the schema expects.
func (r *protoReader) tag(wireOf func(field uint64) int) (uint64, error) {
	t, err := r.varint()
	if err != nil {
		return 0, err
	}
	field, wt := t>>3, int(t&7)
	want := wireOf(field)
	if want < 0 {
		return 0, errors.New("proto: unknown field")
	}
	if wt != want {
		return 0, errors.New("proto: wrong wire type")
	}
	return field, nil
}

func (r *protoReader) bytes() ([]byte, error) {
	n, err := r.varint()
	if err != nil {
		return nil, err
	}
	if n > uint64(len(r.b)-r.i) {
		return nil, errors.New("proto: truncated length-delimited field")
	}
	v := make([]byte, int(n))
	copy(v, r.b[r.i:r.i+int(n)])
	r.i += int(n)
	return v, nil
}

func packetWire(field uint64) int {
	switch field {
	case 1, 4:
		return wireVarint
	case 2, 3, 5:
		return wireBytes
	}
	return -1
}

func bytesWire(field uint64) int {
	if field >= 1 && field <= 5 {
		return wireBytes
	}
	return -1
}

func repeatedWire(field uint64) int {
	if field == 1 {
		return wireBytes
	}
	return -1
}

// UnmarshalPacket decodes ibc-go v10 protobuf Packet bytes.
func UnmarshalPacket(bz []byte) (Packet, error) {
	var p Packet
	r := &protoReader{b: bz}
	for !r.done() {
		field, err := r.tag(packetWire)
		if err != nil {
			return Packet{}, err
		}
		switch field {
		case 1:
			p.Sequence, err = r.varint()
		case 4:
			p.TimeoutTimestamp, err = r.varint()
		default:
			var v []byte
			v, err = r.bytes()
			if err != nil {
				break
			}
			switch field {
			case 2:
				p.SourceClient = string(v)
			case 3:
				p.DestinationClient = string(v)
			case 5:
				var pd Payload
				pd, err = unmarshalPayload(v)
				p.Payloads = append(p.Payloads, pd)
			}
		}
		if err != nil {
			return Packet{}, err
		}
	}
	return p, nil
}

func unmarshalPayload(bz []byte) (Payload, error) {
	var p Payload
	r := &protoReader{b: bz}
	for !r.done() {
		field, err := r.tag(bytesWire)
		if err != nil {
			return Payload{}, err
		}
		v, err := r.bytes()
		if err != nil {
			return Payload{}, err
		}
		switch field {
		case 1:
			p.SourcePort = string(v)
		case 2:
			p.DestinationPort = string(v)
		case 3:
			p.Version = string(v)
		case 4:
			p.Encoding = string(v)
		case 5:
			p.Value = v
		}
	}
	return p, nil
}

// UnmarshalRepeatedBytes decodes a message whose only field is
// `repeated bytes = 1`: an Acknowledgement, or a merkle prefix as passed to
// RegisterCounterparty.
func UnmarshalRepeatedBytes(bz []byte) ([][]byte, error) {
	var list [][]byte
	r := &protoReader{b: bz}
	for !r.done() {
		if _, err := r.tag(repeatedWire); err != nil {
			return nil, err
		}
		v, err := r.bytes()
		if err != nil {
			return nil, err
		}
		list = append(list, v)
	}
	return list, nil
}

// UnmarshalAcknowledgement decodes ibc-go v10 protobuf Acknowledgement bytes.
func UnmarshalAcknowledgement(bz []byte) (Acknowledgement, error) {
	list, err := UnmarshalRepeatedBytes(bz)
	if err != nil {
		return Acknowledgement{}, err
	}
	return Acknowledgement{AppAcknowledgements: list}, nil
}

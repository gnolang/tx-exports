package bhcrypto

import (
	"crypto/sha256"
	"encoding/binary"
)

// The realm keeps the hat as bytes and reads only the parts an action needs,
// because decoding a whole hat costs one curve check per point. A malformed
// point it never reads is left to a flag.

const (
	hatHead    = 1 + 2*64 + 4
	cardBytes  = 3 * 64
	sigma1     = 2 * 32
	keyProofs  = 3 * 32
	lockBytes  = 64 + sigma1
	pieceBytes = 2*64 + 3*32
	ownBytes   = 4 + sigma1
)

func u32At(b []byte, at int) int {
	return int(binary.BigEndian.Uint32(b[at : at+4]))
}

// HatSize checks an encoded hat's version and exact length, reading no point,
// and returns its number of cards.
func HatSize(b []byte) (int, bool) {
	if len(b) < hatHead || b[0] != FormatVersion {
		return 0, false
	}
	n := u32At(b, hatHead-4)
	if n < 0 || n > (len(b)-hatHead)/cardBytes || len(b) != hatHead+cardBytes*n {
		return 0, false
	}
	return n, true
}

// HatBase decodes only the tag base B of a hat that passed HatSize.
func HatBase(b []byte) (Point, bool) {
	return DecodePoint(b[1:65], false)
}

// HatLockSum decodes only the lock sum Y of a hat that passed HatSize.
func HatLockSum(b []byte) (Point, bool) {
	return DecodePoint(b[65:129], u32At(b, hatHead-4) == 0)
}

// HatCard decodes only card k of a hat that passed HatSize.
func HatCard(b []byte, k int) (Card, bool) {
	n := u32At(b, hatHead-4)
	if k < 0 || k >= n {
		return Card{}, false
	}
	at := hatHead + cardBytes*k
	var c Card
	var ok1, ok2, ok3 bool
	c.C1, ok1 = DecodePoint(b[at:at+64], true)
	c.C2, ok2 = DecodePoint(b[at+64:at+128], false)
	c.Tag, ok3 = DecodePoint(b[at+128:at+192], false)
	return c, ok1 && ok2 && ok3
}

// HatHashBytes is HatHash of the decoded hat, hashed straight from the bytes
// of a hat that passed HatSize, with no curve checks.
func HatHashBytes(ref RoundRef, b []byte) [32]byte {
	n := u32At(b, hatHead-4)
	t := newTranscript("hat").ref(ref).bytes(b[1:65]).bytes(b[65:129]).bytes(b[hatHead-4 : hatHead])
	for at := hatHead; at < hatHead+cardBytes*n; at += 64 {
		t.bytes(b[at : at+64])
	}
	return sha256.Sum256(t.buf)
}

// JoinParts is a Join proof split into its parts. Only X, Y and the tag are
// decoded; the locks and the mix proof stay as bytes until a flag needs them.
type JoinParts struct {
	X, Y, Tag Point
	KeyProof  []byte
	locks     []byte
	mix       MixParts
}

// DecodeJoin reads version | X | Y | tag | key proof | n | n × (c2 | e | z) |
// mix proof, checking every length and the shape of the mix proof.
func DecodeJoin(b []byte) (JoinParts, bool) {
	const head = 1 + 3*64 + keyProofs + 4
	if len(b) < head || b[0] != FormatVersion {
		return JoinParts{}, false
	}
	n := u32At(b, head-4)
	if n < 0 || n > (len(b)-head)/lockBytes {
		return JoinParts{}, false
	}
	mix, ok := DecodeMix(b[head+lockBytes*n:], n+1)
	if !ok {
		return JoinParts{}, false
	}
	var p JoinParts
	var okX, okY, okT bool
	p.X, okX = DecodePoint(b[1:65], false)
	p.Y, okY = DecodePoint(b[65:129], false)
	p.Tag, okT = DecodePoint(b[129:193], false)
	if !okX || !okY || !okT {
		return JoinParts{}, false
	}
	p.KeyProof = b[193 : 193+keyProofs]
	p.locks = b[head : head+lockBytes*n]
	p.mix = mix
	return p, true
}

// Locks is the number of locks, which must equal the cards in the hat joined.
func (p JoinParts) Locks() int { return len(p.locks) / lockBytes }

// Lock is lock k as c2 | e | z, the form VerifyLock takes.
func (p JoinParts) Lock(k int) []byte { return p.locks[lockBytes*k : lockBytes*(k+1)] }

// Mix is the joiner's mix proof.
func (p JoinParts) Mix() MixParts { return p.mix }

// JoinMixInput is the hat the joiner mixed: every card of prev with its locked
// c2, then the joiner's card (identity, name point, tag). It fails if a locked
// c2 is not a point.
func JoinMixInput(ref RoundRef, prev Hat, address string, p JoinParts) (Hat, bool) {
	n := len(prev.Cards)
	if p.Locks() != n {
		return Hat{}, false
	}
	cards := make([]Card, n+1)
	for k, c := range prev.Cards {
		c2, ok := DecodePoint(p.locks[lockBytes*k:lockBytes*k+64], false)
		if !ok {
			return Hat{}, false
		}
		cards[k] = Card{C1: c.C1, C2: c2, Tag: c.Tag}
	}
	cards[n] = Card{C2: NamePoint(ref, address), Tag: p.Tag}
	return Hat{Base: prev.Base, LockSum: Add(prev.LockSum, p.Y), Cards: cards}, true
}

// MixParts is a mix proof split into its commitments and round openings.
type MixParts struct {
	Commits  [][32]byte
	openings [][]byte
}

// Opening is round r's opening, the form VerifyMixRound takes.
func (m MixParts) Opening(r int) []byte { return m.openings[r] }

// DecodeMix reads rounds | n | rounds × commit | rounds × opening for a hat of
// n cards, checking every length. It decodes no scalar.
func DecodeMix(b []byte, n int) (MixParts, bool) {
	head := 8 + 32*MixRounds
	if len(b) < head || u32At(b, 0) != MixRounds || u32At(b, 4) != n {
		return MixParts{}, false
	}
	m := MixParts{Commits: make([][32]byte, MixRounds), openings: make([][]byte, MixRounds)}
	for r := range m.Commits {
		copy(m.Commits[r][:], b[8+32*r:8+32*(r+1)])
	}
	at := head
	for r := range m.openings {
		if at >= len(b) {
			return MixParts{}, false
		}
		size := 1 + 32
		if b[at] == 1 {
			size = 1 + 36*n + 32
		} else if b[at] != 0 {
			return MixParts{}, false
		}
		if at+size > len(b) {
			return MixParts{}, false
		}
		m.openings[r] = b[at : at+size]
		at += size
	}
	if at != len(b) {
		return MixParts{}, false
	}
	return m, true
}

// DecodeMixCall reads the argument of a Mix call: version | mix proof.
func DecodeMixCall(b []byte, n int) (MixParts, bool) {
	if len(b) < 1 || b[0] != FormatVersion {
		return MixParts{}, false
	}
	return DecodeMix(b[1:], n)
}

// LeaveParts is a Leave proof split into its parts.
type LeaveParts struct {
	Index   int
	Own     []byte
	unlocks []byte
}

// DecodeLeave reads version | index | e | z | n | n × (U | e | z), checking
// every length. Own is index | e | z, the form VerifyOwnCardAt takes.
func DecodeLeave(b []byte) (LeaveParts, bool) {
	const head = 1 + ownBytes + 4
	if len(b) < head || b[0] != FormatVersion {
		return LeaveParts{}, false
	}
	n := u32At(b, head-4)
	if n < 0 || n > (len(b)-head)/lockBytes || len(b) != head+lockBytes*n {
		return LeaveParts{}, false
	}
	return LeaveParts{Index: u32At(b, 1), Own: b[1 : 1+ownBytes], unlocks: b[head:]}, true
}

// Unlocks is the number of unlocks, which must equal the cards in the hat left.
func (p LeaveParts) Unlocks() int { return len(p.unlocks) / lockBytes }

// Unlock is unlock k as U | e | z, the form VerifyUnlock takes.
func (p LeaveParts) Unlock(k int) []byte { return p.unlocks[lockBytes*k : lockBytes*(k+1)] }

// PiecesSize checks an Open argument, version | n | n × piece, and returns n.
func PiecesSize(b []byte) (int, bool) {
	if len(b) < 5 || b[0] != FormatVersion {
		return 0, false
	}
	n := u32At(b, 1)
	if n < 0 || n > (len(b)-5)/pieceBytes || len(b) != 5+pieceBytes*n {
		return 0, false
	}
	return n, true
}

// PieceAt is piece k of an Open argument that passed PiecesSize, the form
// VerifyPieceAt takes.
func PieceAt(b []byte, k int) []byte {
	return b[5+pieceBytes*k : 5+pieceBytes*(k+1)]
}

// OwnershipIndex reads the card index from index | e | z.
func OwnershipIndex(proof []byte) (int, bool) {
	if len(proof) != ownBytes {
		return 0, false
	}
	return u32At(proof, 0), true
}

// RequestMessage is the bytes a link key signs for a request, as
// packages/crypto builds them. The realm checks it with crypto/ed25519.
func RequestMessage(ref RoundRef, address, name string) []byte {
	return newTranscript("request").ref(ref).str(address).str(name).buf
}

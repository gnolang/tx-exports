package dungnome

// Seed (AC-SEED-*): input uji diturunkan dari sha256(height | owner | floorID),
// sehingga berbeda untuk tiap pemain, tiap lantai, dan tiap blok. Jawaban yang
// di-hardcode tidak akan cocok.

import (
	"chain/runtime"
	"crypto/sha256"
	"strconv"
)

// Kosakata untuk membuat nama/kata uji yang mudah dibaca di pesan error.
var words = []string{
	"ada", "brim", "cask", "dusk", "ember", "fern", "gale", "hearth",
	"iron", "jade", "kiln", "lantern", "moss", "nook", "oak", "pike",
	"quill", "rune", "sage", "torch", "umber", "vale", "wick", "yarrow",
}

type seed struct {
	buf [32]byte
	pos int
}

func newSeed(owner, floorID string) *seed {
	msg := strconv.FormatInt(runtime.ChainHeight(), 10) + "|" + owner + "|" + floorID
	return &seed{buf: sha256.Sum256([]byte(msg))}
}

// next mengambil satu byte; setiap 32 byte, buffer di-hash ulang.
func (s *seed) next() byte {
	if s.pos == len(s.buf) {
		s.buf = sha256.Sum256(s.buf[:])
		s.pos = 0
	}
	b := s.buf[s.pos]
	s.pos++
	return b
}

func (s *seed) intn(n int) int { return int(s.next()) % n }
func (s *seed) word() string   { return words[s.intn(len(words))] }
func (s *seed) name() string   { return s.word() + strconv.Itoa(s.intn(100)) }

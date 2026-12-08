package seasoncodec

const (
	DomainPrefix = "SLGR"
	Version      = byte(0x01)

	OutcomePlayerAWin = uint8(1)
	OutcomePlayerBWin = uint8(2)
	OutcomeDraw       = uint8(3)

	MaxChainIDLen  = 64
	MaxProducerLen = 128
	MaxMatchIDLen  = 32
	MaxAddressLen  = 64
	MaxRecordBytes = 372
	MaxProofBytes  = 160 // 5 siblings * 32
	MaxLeafCount   = 32
	MaxEpoch       = uint64(1<<63 - 1)
)

type Record struct {
	ChainID  string
	Producer string
	Epoch    uint64
	Ordinal  uint8
	MatchID  string
	PlayerA  address
	PlayerB  address
	Outcome  uint8
}

func EncodeRecord(r Record) ([]byte, error) {
	if err := ValidateRecord(r); err != nil {
		return nil, err
	}
	out := make([]byte, 0, MaxRecordBytes)
	out = append(out, []byte(DomainPrefix)...)
	out = append(out, Version)
	out = appendStringU8(out, r.ChainID)
	out = appendStringU8(out, r.Producer)
	out = appendU64(out, r.Epoch)
	out = append(out, r.Ordinal)
	out = appendStringU8(out, r.MatchID)
	out = appendStringU8(out, string(r.PlayerA))
	out = appendStringU8(out, string(r.PlayerB))
	out = append(out, r.Outcome)
	if len(out) > MaxRecordBytes {
		return nil, errf("record too large")
	}
	return out, nil
}

func DecodeRecord(b []byte) (Record, error) {
	var r Record
	if len(b) > MaxRecordBytes {
		return r, errf("record too large")
	}
	off := 0
	if len(b) < 5 {
		return r, errf("record too short")
	}
	if string(b[0:4]) != DomainPrefix {
		return r, errf("invalid domain prefix")
	}
	if b[4] != Version {
		return r, errf("invalid version")
	}
	off = 5

	chainID, n, err := readStringU8(b, off, 1, MaxChainIDLen, "chain_id")
	if err != nil {
		return r, err
	}
	off += n
	producer, n, err := readStringU8(b, off, 1, MaxProducerLen, "producer")
	if err != nil {
		return r, err
	}
	off += n
	if len(b) < off+8 {
		return r, errf("truncated epoch")
	}
	epoch := readU64(b[off:])
	off += 8
	if len(b) < off+1 {
		return r, errf("truncated ordinal")
	}
	ordinal := b[off]
	off++
	matchID, n, err := readStringU8(b, off, 1, MaxMatchIDLen, "match_id")
	if err != nil {
		return r, err
	}
	off += n
	playerA, n, err := readStringU8(b, off, 1, MaxAddressLen, "player_a")
	if err != nil {
		return r, err
	}
	off += n
	playerB, n, err := readStringU8(b, off, 1, MaxAddressLen, "player_b")
	if err != nil {
		return r, err
	}
	off += n
	if len(b) < off+1 {
		return r, errf("truncated outcome")
	}
	outcome := b[off]
	off++
	if off != len(b) {
		return r, errf("trailing bytes")
	}

	r = Record{
		ChainID:  chainID,
		Producer: producer,
		Epoch:    epoch,
		Ordinal:  ordinal,
		MatchID:  matchID,
		PlayerA:  address(playerA),
		PlayerB:  address(playerB),
		Outcome:  outcome,
	}
	if err := ValidateRecord(r); err != nil {
		return Record{}, err
	}
	return r, nil
}

func DecodeRecordHex(hex string) (Record, error) {
	b, err := DecodeHexMax(hex, MaxRecordBytes, "record_hex")
	if err != nil {
		return Record{}, err
	}
	return DecodeRecord(b)
}

func ValidateRecord(r Record) error {
	if err := validateChainID(r.ChainID); err != nil {
		return err
	}
	if err := validateProducer(r.Producer); err != nil {
		return err
	}
	if r.Epoch == 0 || r.Epoch > MaxEpoch {
		return errf("epoch out of range")
	}
	if r.Ordinal > MaxLeafCount-1 {
		return errf("ordinal out of range")
	}
	if err := validateMatchID(r.MatchID); err != nil {
		return err
	}
	if err := validateAddress(r.PlayerA, "player_a"); err != nil {
		return err
	}
	if err := validateAddress(r.PlayerB, "player_b"); err != nil {
		return err
	}
	if r.PlayerA == r.PlayerB {
		return errf("player addresses must differ")
	}
	if r.Outcome != OutcomePlayerAWin && r.Outcome != OutcomePlayerBWin && r.Outcome != OutcomeDraw {
		return errf("invalid outcome")
	}
	return nil
}

func ValidateRecordDomain(r Record, chainID, producer string, epoch uint64, ordinal uint8) error {
	if r.ChainID != chainID {
		return errf("chain_id mismatch")
	}
	if r.Producer != producer {
		return errf("producer mismatch")
	}
	if r.Epoch != epoch {
		return errf("epoch mismatch")
	}
	if r.Ordinal != ordinal {
		return errf("ordinal mismatch")
	}
	return nil
}

func validateChainID(s string) error {
	if len(s) < 1 || len(s) > MaxChainIDLen {
		return errf("invalid chain_id length")
	}
	if !isASCII(s) {
		return errf("chain_id must be ASCII")
	}
	return nil
}

func validateProducer(s string) error {
	if len(s) < 1 || len(s) > MaxProducerLen {
		return errf("invalid producer length")
	}
	if !isASCII(s) {
		return errf("producer must be ASCII")
	}
	return nil
}

func validateMatchID(s string) error {
	if len(s) < 1 || len(s) > MaxMatchIDLen {
		return errf("invalid match_id length")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		if i == 0 {
			if !isLower && !isDigit {
				return errf("invalid match_id")
			}
			continue
		}
		if !isLower && !isDigit && c != '_' && c != '-' {
			return errf("invalid match_id")
		}
	}
	return nil
}

func validateAddress(a address, name string) error {
	s := string(a)
	if len(s) < 1 || len(s) > MaxAddressLen {
		return errf("invalid " + name + " length")
	}
	if !isASCII(s) {
		return errf(name + " must be ASCII")
	}
	if !isCanonicalBech32(s) {
		return errf(name + " must be canonical lowercase bech32")
	}
	// Gno user addresses are bech32 HRP "g" with 20-byte payload.
	if len(s) != 40 || s[0] != 'g' || s[1] != '1' {
		return errf(name + " is not a valid address")
	}
	if !a.IsValid() {
		return errf(name + " is not a valid address")
	}
	return nil
}

func isCanonicalBech32(s string) bool {
	// Gno bech32 addresses are lowercase; reject any uppercase.
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c >= 'A' && c <= 'Z' {
			return false
		}
		// bech32 charset is lowercase alphanum + '1' separator; also disallow spaces/non-ascii.
		if c > 127 {
			return false
		}
	}
	// minimal structural check: must contain '1' separator and be lowercase/digits only.
	sep := -1
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '1' {
			sep = i
		}
	}
	if sep < 1 || sep+1+6 > len(s) { // hrp>=1, sep, data>=6
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c >= 'a' && c <= 'z' {
			continue
		}
		if c >= '0' && c <= '9' {
			continue
		}
		return false
	}
	return true
}

func isASCII(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] > 127 {
			return false
		}
	}
	return true
}

func appendStringU8(out []byte, s string) []byte {
	out = append(out, byte(len(s)))
	out = append(out, []byte(s)...)
	return out
}

func appendU64(out []byte, v uint64) []byte {
	return append(out,
		byte(v>>56),
		byte(v>>48),
		byte(v>>40),
		byte(v>>32),
		byte(v>>24),
		byte(v>>16),
		byte(v>>8),
		byte(v),
	)
}

func readU64(b []byte) uint64 {
	return uint64(b[0])<<56 | uint64(b[1])<<48 | uint64(b[2])<<40 | uint64(b[3])<<32 |
		uint64(b[4])<<24 | uint64(b[5])<<16 | uint64(b[6])<<8 | uint64(b[7])
}

func readStringU8(b []byte, off int, minLen, maxLen int, name string) (string, int, error) {
	if len(b) < off+1 {
		return "", 0, errf("truncated " + name + " length")
	}
	n := int(b[off])
	if n < minLen || n > maxLen {
		return "", 0, errf("invalid " + name + " length")
	}
	if len(b) < off+1+n {
		return "", 0, errf("truncated " + name)
	}
	s := string(b[off+1 : off+1+n])
	return s, 1 + n, nil
}

func errf(msg string) error {
	return &codecError{msg: msg}
}

type codecError struct {
	msg string
}

func (e *codecError) Error() string {
	return e.msg
}

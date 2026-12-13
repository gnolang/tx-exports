package btcspv

import (
	"crypto/bech32"
	"errors"
	"strings"
)

var (
	ErrAddress        = errors.New("btcspv: not a valid segwit address")
	ErrAddressNetwork = errors.New("btcspv: address is for another network")
)

// AddressScript returns the output script (scriptPubKey) that pays a native
// segwit address: P2WPKH and P2WSH (bc1q…, bech32) or P2TR and later
// witness versions (bc1p…, bech32m), per BIP-173 and BIP-350.
// Legacy base58 addresses (1…, 3…) are not supported.
func AddressScript(addr string, p Params) ([]byte, error) {
	if addr != strings.ToLower(addr) && addr != strings.ToUpper(addr) {
		return nil, ErrAddress // mixed case is invalid bech32
	}
	hrp, data, version, err := bech32.DecodeGeneric(strings.ToLower(addr))
	if err != nil || len(data) < 1 {
		return nil, ErrAddress
	}
	if hrp != p.Bech32HRP {
		return nil, ErrAddressNetwork
	}
	witVer := data[0]
	if witVer > 16 {
		return nil, ErrAddress
	}
	prog, err := bech32.ConvertBits(data[1:], 5, 8, false)
	if err != nil || len(prog) < 2 || len(prog) > 40 {
		return nil, ErrAddress
	}
	if witVer == 0 {
		if version != bech32.Version0 || (len(prog) != 20 && len(prog) != 32) {
			return nil, ErrAddress
		}
	} else if version != bech32.VersionM {
		return nil, ErrAddress
	}
	op := byte(0x00)
	if witVer > 0 {
		op = 0x50 + witVer // OP_1 .. OP_16
	}
	script := make([]byte, 0, 2+len(prog))
	script = append(script, op, byte(len(prog)))
	return append(script, prog...), nil
}

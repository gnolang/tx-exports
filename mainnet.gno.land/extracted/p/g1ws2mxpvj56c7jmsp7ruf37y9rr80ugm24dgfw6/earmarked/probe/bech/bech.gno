package bech

import "crypto/bech32"

func Probe() string {
	_, _, _, err := bech32.DecodeGeneric("x"); if err != nil { return err.Error() }; return string(rune(bech32.Version0))
}

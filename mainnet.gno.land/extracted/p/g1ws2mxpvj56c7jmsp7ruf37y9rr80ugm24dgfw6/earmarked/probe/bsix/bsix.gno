package bsix

import "encoding/base64"

func Probe() string {
	return base64.StdEncoding.EncodeToString([]byte("x"))
}

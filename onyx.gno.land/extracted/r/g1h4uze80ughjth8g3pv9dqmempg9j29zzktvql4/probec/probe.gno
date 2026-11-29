package probec

import "crypto/ed25519"

func Check(pub []byte, msg []byte, sig []byte) bool {
	return ed25519.Verify(pub, msg, sig)
}

func Render(path string) string {
	return "probe c: crypto/ed25519"
}

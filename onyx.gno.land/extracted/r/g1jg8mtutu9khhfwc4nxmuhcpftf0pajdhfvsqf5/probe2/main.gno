package probe2

import "chain"

var Counter int

// Bump is crossing so MsgCall can invoke it; it mutates persisted realm state.
func Bump(cur realm, delta int) int {
	Counter += delta
	return Counter
}

// WhoAmI exposes the caller identity and the realm balance as seen by the VM.
func WhoAmI(cur realm) (string, int64) {
	caller := cur.Previous().Address().String()
	bal := chain.GetBalance(cur.Previous().Address(), "ugnot")
	return caller, bal
}

func Render(path string) string { return "probe2 counter" }

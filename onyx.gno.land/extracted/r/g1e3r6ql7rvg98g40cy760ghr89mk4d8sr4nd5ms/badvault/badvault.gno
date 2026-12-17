// Package badvault is an INTENTIONALLY VULNERABLE demo fixture used to show
// an "unsafe" verdict in RealmProof. It holds no funds. Do not copy it.
//
// Bug: SetOwner has no authorization check, so anyone can take ownership
// and then pass SetMessage's owner check.
package badvault

var (
	owner   address = "g1e3r6ql7rvg98g40cy760ghr89mk4d8sr4nd5ms"
	message         = "Only the owner can change this message."
)

// SetOwner changes the owner. BUG: missing `cur.Previous().Address() == owner` check.
func SetOwner(cur realm, newOwner address) {
	owner = newOwner
}

// SetMessage is owner-only (correctly checked, but see SetOwner).
func SetMessage(cur realm, msg string) {
	if cur.Previous().Address() != owner {
		panic("unauthorized")
	}
	message = msg
}

func Render(_ string) string {
	return "# badvault (intentionally vulnerable demo)\n\n" +
		"> " + message + "\n\nOwner: `" + owner.String() + "`\n\n" +
		"This realm exists to demonstrate an **unsafe** attestation on RealmProof. " +
		"Anyone can call SetOwner.\n"
}

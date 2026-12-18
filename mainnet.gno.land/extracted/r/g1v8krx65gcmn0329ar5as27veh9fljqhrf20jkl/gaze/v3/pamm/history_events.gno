package pamm

import "chain"

// Keep the original economic event attributes while naming the owner/caller
// and actual recipient separately. Nested custody calls retain their caller
// realm; the outer action and share events establish the user's ownership.
func emitPammEvent(name string, recipient address, attributes ...string) {
	fields := []string{"schemaVersion", "1", "caller", callerAddr().String(), "recipient", recipient.String()}
	fields = append(fields, attributes...)
	chain.Emit(name, fields...)
}

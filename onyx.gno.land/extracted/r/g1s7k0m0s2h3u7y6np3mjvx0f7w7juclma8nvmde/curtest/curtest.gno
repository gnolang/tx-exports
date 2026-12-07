package curtest

// Write takes the realm explicitly, which is what makes a call crossing rather
// than a plain function read; the site can then emit an event for it.
func Write(cur realm, body string) string { return body }

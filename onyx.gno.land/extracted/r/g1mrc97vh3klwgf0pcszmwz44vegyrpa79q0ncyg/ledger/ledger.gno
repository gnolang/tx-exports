package ledger

// Configure this address before publishing. The empty default disables writes.
const publisher = "g1mrc97vh3klwgf0pcszmwz44vegyrpa79q0ncyg"

var signer address
var events = make(map[string]string)
var heads = make(map[string]string)
var recordTypes = make(map[string]string)

func SetSigner(cur realm, next address) {
	if publisher == "" || !cur.Previous().IsUserCall() || string(cur.Previous().Address()) != publisher || !next.IsValid() {
		panic("unauthorized")
	}
	signer = next
}

func isHex(value string, size int) bool {
	if len(value) != size {
		return false
	}
	for _, char := range value {
		if !(char >= '0' && char <= '9' || char >= 'a' && char <= 'f') {
			return false
		}
	}
	return true
}

func Append(cur realm, id, record, previous, kind, digest string) {
	if !cur.Previous().IsUserCall() || signer == "" || cur.Previous().Address() != signer {
		panic("unauthorized")
	}
	appendEvent(id, record, previous, kind, digest)
}

func appendEvent(id, record, previous, kind, digest string) {
	if !isHex(id, 32) || !isHex(record, 32) || !isHex(digest, 64) || (previous != "" && !isHex(previous, 32)) {
		panic("invalid event")
	}
	value := digest + "|" + record + "|" + previous + "|" + kind
	if old := events[id]; old != "" {
		if old != value {
			panic("event conflict")
		}
		return
	}
	if heads[record] != previous {
		panic("wrong predecessor")
	}
	switch recordTypes[record] {
	case "":
		if kind != "issue" && kind != "lot" {
			panic("missing opening event")
		}
		recordTypes[record] = kind
	case "issue":
		if kind != "correct" && kind != "due" && kind != "paid" {
			panic("invalid receipt event")
		}
	case "lot":
		if kind != "milestone" {
			panic("invalid lot event")
		}
	}
	events[id] = value
	heads[record] = id
}

func Read(id string) string { return events[id] }
func Head(record string) string { return heads[record] }

func Render(path string) string {
	if path == "" {
		return "# Ikawa Ledger\n\nAppend-only coffee receipt and lot commitments. Supply an event ID to read its commitment."
	}
	return Read(path)
}

package dkim

// Header canonicalization, RFC 6376 §3.4.1 and §3.4.2.

const (
	CanonSimple  = "simple"
	CanonRelaxed = "relaxed"
)

// canonHeader returns the canonical form of a header field, including the
// trailing CRLF.
func canonHeader(h Header, canon string) string {
	if canon == CanonSimple {
		return h.Raw
	}
	return h.lname + ":" + relaxedValue(h.Value()) + "\r\n"
}

// withoutB returns the raw DKIM-Signature header with the value of its b=
// tag deleted, including the whitespace around it (RFC 6376 §3.5, "b=").
// bt is the b= tag as parsed from h.Value(), so only that tag is touched,
// never bh=.
func withoutB(h Header, bt tag) Header {
	v := h.Value()
	nv := v[:bt.vstart] + v[bt.vend:]
	if bt.vend == len(v) {
		// b= was the last tag: its value ran into the final CRLF. Keep the CRLF.
		nv = v[:bt.vstart] + "\r\n"
	}
	raw := h.Raw[:h.vpos] + nv
	return Header{Name: h.Name, Raw: raw, lname: h.lname, vpos: h.vpos}
}

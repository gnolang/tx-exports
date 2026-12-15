package escrowkit

import (
	"net/url"
	"strings"
)

// TxLink generates a GnoWeb interactive transaction link for a crossing function
// using GnoWeb's ?help&__func=... query convention.
// kvPairs must be alternating key, value strings.
func TxLink(realmURLPath string, fnName string, kvPairs ...string) string {
	var b strings.Builder
	b.WriteString(realmURLPath)
	b.WriteString("?help&__func=")
	b.WriteString(url.QueryEscape(fnName))
	for i := 0; i+1 < len(kvPairs); i += 2 {
		b.WriteByte('&')
		b.WriteString(url.QueryEscape(kvPairs[i]))
		b.WriteByte('=')
		b.WriteString(url.QueryEscape(kvPairs[i+1]))
	}
	return b.String()
}

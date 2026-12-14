package kitty

import (
	"chain/runtime"
	"net/url"
	"strconv"
	"strings"
)

func realmPath() string { return selfPath }

// settlePath derives the settle package path from this realm's path:
// gno.land/r/<ns>/kitty -> gno.land/p/<ns>/settle.
func settlePath() string {
	p := strings.Replace(realmPath(), "/r/", "/p/", 1)
	if i := strings.LastIndex(p, "/"); i >= 0 {
		p = p[:i] + "/settle"
	}
	return p
}

// settleWebPath is the settle package's page on gnoweb: "/p/<ns>/settle".
func settleWebPath() string {
	return strings.TrimPrefix(settlePath(), runtime.ChainDomain())
}

// webPath is the realm path as gnoweb serves it: "/r/<ns>/kitty".
func webPath() string {
	return strings.TrimPrefix(realmPath(), runtime.ChainDomain())
}

// realmLink returns a gnoweb link to one of this realm's pages.
func realmLink(sub string) string {
	if sub == "" {
		return webPath()
	}
	return webPath() + ":" + sub
}

// helpLink returns a gnoweb link to a function's call form, prefilled.
func helpLink(fn string, kv ...string) string {
	return helpLinkSend(fn, 0, kv...)
}

// helpLinkSend is helpLink with GNOT attached to the call.
func helpLinkSend(fn string, send int64, kv ...string) string {
	s := webPath() + "$help&func=" + fn
	for i := 0; i+1 < len(kv); i += 2 {
		s += "&" + url.QueryEscape(kv[i]) + "=" + url.QueryEscape(kv[i+1])
	}
	if send > 0 {
		s += "&.send=" + strconv.FormatInt(send, 10) + "ugnot"
	}
	return s
}

// button renders a gnoweb call-to-action button (one line, attributes only).
func button(href, label, variant string) string {
	s := `<gno-button href="` + attr(href) + `" label="` + attr(label) + `"`
	if variant != "" {
		s += ` variant="` + variant + `"`
	}
	return s + " />\n"
}

// attr makes a string safe inside a double-quoted tag attribute.
func attr(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, `"`, "&quot;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, "\n", " ")
	return s
}

// gnokeyCmd returns a copy-paste gnokey command for this chain.
func gnokeyCmd(fn, send string, args ...string) string {
	var b strings.Builder
	b.WriteString("gnokey maketx call -pkgpath " + realmPath() + " -func " + fn)
	for _, a := range args {
		b.WriteString(" -args " + strconv.Quote(a))
	}
	if send != "" {
		b.WriteString(" -send " + send)
	}
	b.WriteString(" -gas-fee 50000ugnot -gas-wanted 50000000 -broadcast -chainid " + runtime.ChainID() +
		" -remote " + rpcFor(runtime.ChainID()) + " YOUR_KEY")
	return b.String()
}

// rpcFor returns the public RPC endpoint for chainID.
func rpcFor(chainID string) string {
	switch chainID {
	case "gnoland-1":
		return "https://rpc.gno.land:443"
	case "onyx-1":
		return "https://rpc.onyx.testnets.gno.land:443"
	case "dev":
		return "127.0.0.1:26657"
	}
	return "<rpc>" // unknown chain: a visible placeholder beats a wrong node
}

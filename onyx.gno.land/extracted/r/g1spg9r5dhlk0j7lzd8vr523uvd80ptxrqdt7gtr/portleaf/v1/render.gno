package portleaf

import (
	"chain/banker"
	"chain/markdown"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

type page struct {
	lang         int
	root, prefix string
}

var codes = [5]string{"en", "ko", "fr", "de", "es"}

func (v page) t(key string) string { return words[key][v.lang] }
func (v page) link(text, path string) string {
	return "[" + text + "](" + v.root + ":" + v.prefix + path + ")"
}
func (v page) action(label, fn string) string {
	return "[" + v.t(label) + "](" + v.root + "$help&func=" + fn + ")"
}
func validOwner(s string) bool {
	return len(s) == 40 && strings.HasPrefix(s, "g1") && address(s).IsValid()
}
func num(s string) int {
	if len(s) == 0 || len(s) > 19 {
		return -1
	}
	n, e := strconv.Atoi(s)
	if e != nil || n < 0 || strconv.Itoa(n) != s {
		return -1
	}
	return n
}
func dt(n int64) string { return time.Unix(n, 0).UTC().Format("2006-01-02 15:04 UTC") }
func coins(ugnot int64) string {
	s := decimal(ugnot%1000000 + 1000000)[1:]
	return strings.TrimRight(strings.TrimRight(decimal(ugnot/1000000)+"."+s, "0"), ".") + " GNOT"
}
func inline(s string) string {
	return "`" + strings.ReplaceAll(markdown.StripBidiAndZeroWidth(s), "`", "'") + "`"
}
func (v page) owner(a address) string {
	return v.link(a.String(), "wallet/"+a.String())
}
func (v page) line(p *invoice) string {
	return "- " + v.link("#"+strconv.Itoa(p.id)+" · "+coins(p.amount), "request/"+strconv.Itoa(p.id)) + " · " + v.t(p.state()) + "\n"
}
func (v page) item(id string, rev int) string {
	d := publishedFile(id, rev)
	return "- " + v.link("v"+strconv.Itoa(d.revision), "file/"+id+"/"+strconv.Itoa(d.revision)) + " " + inline(d.name) + " · " + strconv.Itoa(d.size) + " B\n"
}
func (v page) home() string {
	var b strings.Builder
	b.WriteString(v.t("welcome") + "\n\n" + v.action("create", "Request&minutes=1440&version=0") + " · " + v.action("note", "Note") + " · " + v.action("save", "Save&expected=0") + "\n\n")
	b.WriteString(v.t("units") + " 1 GNOT = 1000000 ugnot.\n\n" + v.t("how") + " `:wallet/g1…`\n\n")
	b.WriteString("## " + v.t("requests") + "\n\n")
	if serial == 0 {
		b.WriteString(v.t("empty") + "\n")
	}
	for i := serial; i > 0 && serial-i < 8; i-- {
		b.WriteString(v.line(invoices[i]))
	}
	b.WriteString("\n## " + v.t("recent") + "\n\n")
	if len(recentFiles) == 0 {
		b.WriteString(v.t("empty") + "\n")
	}
	for i, id := range recentFiles {
		if i >= 8 {
			break
		}
		b.WriteString(v.item(id, 0))
	}
	return b.String()
}

func (v page) wallet(who address, n int) string {
	var b strings.Builder
	base := "wallet/" + who.String() + "/"
	b.WriteString("## " + v.t("wallet") + "\n\n" + inline(who.String()) + "\n\n**" + coins(banker.NewReadonlyBanker().GetCoin(who, "ugnot")) + "**\n\n")
	more := false
	for _, kind := range []string{"received", "sent"} {
		h := incoming[who]
		if kind == "sent" {
			h = outgoing[who]
		}
		ids, extra := historyAt(h, n)
		more = more || extra
		b.WriteString("### " + v.t(kind) + "\n\n")
		if len(ids) == 0 {
			b.WriteString(v.t("empty") + "\n")
		}
		for _, id := range ids {
			b.WriteString(v.line(invoices[id]))
		}
		b.WriteString("\n")
	}
	b.WriteString("### " + v.t("files") + "\n\n")
	c := ownerCatalogs[who]
	if c != nil && c.count > 0 && n <= (c.count-1)/pageSize {
		end := c.count - n*pageSize
		more = more || end > pageSize
		for j := end - 1; j >= 0 && j >= end-pageSize; j-- {
			b.WriteString(v.item(c.blocks[j/recentFileLimit][j%recentFileLimit], 0))
		}
	} else {
		b.WriteString(v.t("empty") + "\n")
	}
	if more {
		b.WriteString("\n" + v.link(v.t("page"), base+strconv.Itoa(n+1)) + "\n")
	}
	if n > 0 {
		b.WriteString("\n" + v.link(v.t("wallet"), base+"0") + "\n")
	}
	return b.String()
}

func (v page) detail(p *invoice) string {
	state := p.state()
	heading := v.t("request")
	if state == "paid" {
		heading = v.t("receipt")
	}
	id := strconv.Itoa(p.id)
	body := "## " + heading + " #" + id + "\n\n**" + coins(p.amount) + " · " + v.t(state) + "**\n\n"
	body += v.t("owner") + " · " + v.owner(p.owner) + "\n\n"
	if state == "paid" {
		body += v.t("sender") + " · " + v.owner(p.payer) + "\n\n" + v.t("when") + " · " + dt(p.paid) + " · " + v.t("block") + " #" + decimal(p.block) + "\n\n"
	} else {
		body += v.t("until") + " · " + dt(p.expires) + "\n\n"
	}
	if p.file != "" {
		body += v.link(v.t("doc")+" · v"+strconv.Itoa(p.version), "file/"+p.file+"/"+strconv.Itoa(p.version)) + "\n\nSHA-256 · " + inline(p.digest) + "\n\n"
	}
	body += v.t("ref") + " · " + inline(p.fingerprint) + "\n\n"
	if state == "open" {
		body += v.t("units") + "\n\n" + v.t("attach") + " **" + decimal(p.amount) + "ugnot**\n\n"
		body += v.action("pay", "Pay&id="+id+"&recipient="+p.owner.String()+"&ugnot="+decimal(p.amount)+"&fingerprint="+p.fingerprint) + " · " +
			v.action("withdraw", "WithdrawRequest&id="+id) + "\n\n"
	}
	return body
}
func (v page) document(id string, d *fileVersion) string {
	f := fileRecords[id]
	rev := strconv.Itoa(d.revision)
	body := "## " + v.t("doc") + " · v" + rev + "\n\n" + inline(d.name) + " · " + inline(d.mime) + " · " + strconv.Itoa(d.size) + " B\n\n"
	body += v.t("by") + " · " + v.owner(f.owner) + "\n\n" + v.t("published") + " · " + dt(d.created) + "\n\nID · " + inline(id) + "\n\nSHA-256 · " + inline(d.digest) + "\n\n"
	if d.revision > 1 {
		body += v.link(v.t("older"), "file/"+id+"/"+strconv.Itoa(d.revision-1)) + " · "
	}
	if d.revision != f.latest {
		body += v.link(v.t("latest"), "file/"+id+"/0") + " · "
	}
	body += v.action("create", "Request&minutes=1440&file="+id+"&version="+rev) + "\n\n"
	// Only show short UTF-8 data in an indented literal block. Never execute
	// user HTML, Markdown or embedded media, including purported image types.
	if d.mime == "text/plain" && d.size <= 4096 {
		s := ""
		for _, chunk := range d.parts {
			s += string(chunk)
		}
		if utf8.ValidString(s) && !strings.Contains(s, "\x00") {
			plain := markdown.StripBidiAndZeroWidth(markdown.NormalizeBreaks(s))
			body += "### " + v.t("preview") + "\n\n    " + strings.ReplaceAll(plain, "\n", "\n    ") + "\n\n"
		}
	}
	return body
}

// Restrict JSON field punctuation in raw qrender output. Escaped characters
// decode to the original names in JSON and cannot turn into Markdown links.
func jsonSafe(s string) string {
	for _, r := range []string{"<", ">", "[", "]", "`", "&", "*", "!", "~"} {
		s = strings.ReplaceAll(s, r, "\\u00"+strconv.FormatInt(int64(r[0]), 16))
	}
	return s
}
func api(p []string) string {
	switch p[0] {
	case "info":
		return `{"version":1,"chain":` + strconv.Quote(runtime.ChainID()) + `,"height":` + decimal(runtime.ChainHeight()) + `,"requests":` + strconv.Itoa(serial) + `,"files":` + Files() + "}"
	case "balance":
		if len(p) == 2 && validOwner(p[1]) {
			return decimal(banker.NewReadonlyBanker().GetCoin(address(p[1]), "ugnot"))
		}
	case "mine":
		if len(p) == 3 && validOwner(p[1]) && num(p[2]) >= 0 {
			return ownerFiles(address(p[1]), num(p[2]))
		}
	case "payments":
		if len(p) == 4 && validOwner(p[1]) && (p[2] == "sent" || p[2] == "received") && num(p[3]) >= 0 {
			return Payments(address(p[1]), p[2] == "sent", num(p[3]))
		}
	case "invoice":
		if len(p) == 2 {
			return Invoice(num(p[1]))
		}
	case "manifest":
		if len(p) == 3 && storageHex(p[1], 32) {
			return Manifest(p[1], num(p[2]))
		}
	case "chunk":
		if len(p) == 4 && storageHex(p[1], 32) {
			return Chunk(p[1], num(p[2]), num(p[3]))
		}
	case "progress":
		if len(p) == 2 && storageHex(p[1], 32) {
			return Draft(p[1])
		}
	default:
		return ""
	}
	return "null"
}

// Render produces the native gnoweb site directly from consensus state.
// Human paths are [:ko/...] wallet/ADDRESS, file/ID/REV and request/ID.
// Machine paths are info, mine/ADDRESS/PAGE, manifest/ID/REV, chunk/ID/REV/N,
// invoice/ID, payments/ADDRESS/sent|received/PAGE and balance/ADDRESS.
func Render(path string) string {
	if len(path) > 256 {
		return "null"
	}
	route := strings.Trim(path, "/")
	p := strings.SplitN(route, "/", 6)
	if reply := api(p); reply != "" || p[0] == "chunk" {
		return reply
	}
	v := page{root: strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")}
	for i, code := range codes {
		if p[0] == code {
			v.lang = i
			v.prefix = code + "/"
			p = p[1:]
			route = strings.Join(p, "/")
			break
		}
	}
	body := ""
	if route == "" {
		body = v.home()
	} else if route == "functions" {
		body = "## " + v.t("menu") + "\n\n" + v.t("units") + "\n\n"
		body += v.action("create", "Request&minutes=1440&version=0") + " · " + inline("Request(ugnot, minutes, file, version)") + "\n\n"
		body += v.action("note", "Note") + " · " + inline("Note(name, text)") + "\n\n"
		body += v.action("save", "Save&expected=0") + " · " + inline("Save(id, expected, name, mime, data)") + "\n\n"
		body += "### " + v.t("requests") + "\n\n" + inline("Pay(id, recipient, ugnot, fingerprint)") + "\n\n" + inline("WithdrawRequest(id)") + "\n\n"
		body += "### " + v.t("receipt") + "\n\n" + inline(":request/ID") + " · " + inline(":invoice/ID") + "\n\n" + inline(":wallet/ADDRESS") + " · " + inline(":file/ID/REV") + "\n\n"
	} else if len(p) == 2 && p[0] == "request" {
		if bill := invoices[num(p[1])]; bill != nil {
			body = v.detail(bill)
		}
	} else if (len(p) == 2 || len(p) == 3) && p[0] == "wallet" && validOwner(p[1]) {
		n := 0
		if len(p) == 3 {
			n = num(p[2])
		}
		if n >= 0 {
			body = v.wallet(address(p[1]), n)
		}
	} else if len(p) == 3 && p[0] == "file" && storageHex(p[1], 32) {
		if d := publishedFile(p[1], num(p[2])); d != nil {
			body = v.document(p[1], d)
		}
	}
	if body == "" {
		body = v.t("none") + "\n"
		route = ""
	}
	head := "# Portleaf\n\n" + v.link(v.t("home"), "") + " · [" + v.t("menu") + "](" + v.root + "$help) · " + inline(runtime.ChainID()) + " · " + v.t("block") + " #" + decimal(runtime.ChainHeight()) + "\n\n"
	for _, code := range codes {
		head += "[" + strings.ToUpper(code) + "](" + v.root + ":" + code + "/" + route + ") "
	}
	head += "\n\n"
	if runtime.ChainID() != "gnoland-1" {
		head += "**" + v.t("test") + "** "
	}
	return head + v.t("public") + "\n\n" + body
}

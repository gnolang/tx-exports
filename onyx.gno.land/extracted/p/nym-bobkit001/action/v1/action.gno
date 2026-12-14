// Package action turns realm function calls into things a visitor can
// click: a sign button, a link to gnoweb's own function page, a gnokey
// command, and the forms that collect a call's arguments.
//
// A sign button links to the function's $help page with the arguments
// filled in. Adena's Gno Connect opens such a link itself on gno.land and
// the testnets: the visitor sees the call in Adena and approves it there.
// Without Adena the link opens gnoweb's function page, which shows the
// gnokey command. A Call that names a Signer links to that signing page
// instead.
//
//	c := action.Call{Pkg: "gno.land/r/nym-bobkit001/bricks/v1", Func: "Claim"}
//	out += action.SignButton("Claim 100 BRICK", c)
package action

import (
	"chain/runtime"
	"errors"
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/nym-bobkit001/ui/v1"
)

// HostedSigner is Bob's static signing page, for a Call that sets Signer
// to it: links that must work outside gnoweb, or a fixed gas amount. The
// call travels in the link and the visitor's wallet signs it.
const HostedSigner = "https://sign.gnopulse.xyz/"

// DefaultGas is the gas wanted when a Call does not set one, for the
// gnokey command and the hosted signing page: enough for a typical realm
// call, including loading a realm with several imports (about 6M on its
// own). Adena estimates gas itself, so a $help link carries none.
const DefaultGas = 30_000_000

const (
	maxArgs     = 16
	maxArgLen   = 1024
	maxGas      = 1_000_000_000
	maxPkgLen   = 256
	maxFuncName = 64
)

// Arg is one argument of a call. Name is the function's parameter name; it
// names the value in Adena and prefills gnoweb's function page.
type Arg struct {
	Name  string
	Value string
}

// Call describes one realm function call.
type Call struct {
	Pkg   string // realm path, e.g. "gno.land/r/nym-bobkit001/bricks/v1"
	Func  string // exported function name
	Args  []Arg  // in the function's parameter order
	Send  string // coins sent with the call, e.g. "1000000ugnot"; optional
	Gas   int64  // gas wanted; DefaultGas when 0
	Chain string // chain ID; the current chain when empty

	// MaxDeposit caps the storage deposit the call may take, e.g.
	// "1000000ugnot"; optional.
	MaxDeposit string

	// Signer is a signing page URL (HostedSigner, or your own). Empty
	// signs through Adena on the function's $help page.
	Signer string
}

// A is shorthand for an Arg.
func A(name, value string) Arg { return Arg{Name: name, Value: value} }

var (
	ErrPkg   = errors.New("action: package path must be a gno.land/r/ realm path")
	ErrFunc  = errors.New("action: function must be an exported Go identifier")
	ErrArgs  = errors.New("action: too many arguments or an argument too long")
	ErrSend  = errors.New("action: send must be coins like 1000ugnot")
	ErrGas   = errors.New("action: gas must be between 1 and 1,000,000,000")
	ErrChain = errors.New("action: unknown chain")
)

// chain returns the call's chain ID, defaulting to the current chain.
func (c Call) chain() string {
	if c.Chain != "" {
		return c.Chain
	}
	return runtime.ChainID()
}

func (c Call) gas() int64 {
	if c.Gas == 0 {
		return DefaultGas
	}
	return c.Gas
}

// Validate reports why a call could not be signed, or nil.
func (c Call) Validate() error {
	if !validPkg(c.Pkg) {
		return ErrPkg
	}
	if !validFunc(c.Func) {
		return ErrFunc
	}
	if len(c.Args) > maxArgs {
		return ErrArgs
	}
	for _, a := range c.Args {
		if len(a.Value) > maxArgLen || len(a.Name) > maxFuncName {
			return ErrArgs
		}
	}
	if c.Send != "" && !validCoins(c.Send) {
		return ErrSend
	}
	if c.MaxDeposit != "" && !validCoins(c.MaxDeposit) {
		return ErrSend
	}
	if g := c.gas(); g < 1 || g > maxGas {
		return ErrGas
	}
	if _, ok := LookupNetwork(c.chain()); !ok {
		return ErrChain
	}
	return nil
}

// ValidSigner reports whether u can be a signing page: an https URL, or
// http on this machine (127.0.0.1 or localhost) for local testing, with no
// query or fragment.
func ValidSigner(u string) bool {
	if strings.ContainsAny(u, "?# ") {
		return false
	}
	if strings.HasPrefix(u, "https://") {
		rest := u[len("https://"):]
		return rest != "" && rest[0] != '/'
	}
	for _, host := range []string{"http://127.0.0.1", "http://localhost"} {
		if strings.HasPrefix(u, host) {
			rest := u[len(host):]
			return rest == "" || rest[0] == ':' || rest[0] == '/'
		}
	}
	return false
}

// SignURL is the link to the signing page with this call filled in, or ""
// when the call is not valid.
func (c Call) SignURL() string {
	if c.Validate() != nil {
		return ""
	}
	base := c.Signer
	if base == "" {
		base = HostedSigner
	}
	if !ValidSigner(base) {
		return ""
	}
	q := []string{
		"chain=" + url.QueryEscape(c.chain()),
		"pkg=" + url.QueryEscape(c.Pkg),
		"func=" + url.QueryEscape(c.Func),
	}
	for _, a := range c.Args {
		q = append(q, "arg="+url.QueryEscape(a.Value))
		q = append(q, "name="+url.QueryEscape(argName(a.Name)))
	}
	if c.Send != "" {
		q = append(q, "send="+url.QueryEscape(c.Send))
	}
	q = append(q, "gas="+strconv.FormatInt(c.gas(), 10))
	return base + "?" + strings.Join(q, "&")
}

// HelpURL is the link to gnoweb's page for the function, with the
// arguments and any coins prefilled. Adena opens it as a transaction; in
// a browser without Adena it shows the function and its gnokey command.
// It links within the current site.
func (c Call) HelpURL() string {
	if !validPkg(c.Pkg) || !validFunc(c.Func) {
		return ""
	}
	u := strings.TrimPrefix(c.Pkg, "gno.land") + "$help&func=" + c.Func
	for _, a := range c.Args {
		if validParam(a.Name) {
			u += "&" + a.Name + "=" + escape(a.Value)
		}
	}
	// Coins are written as they are: Adena does not decode them, and
	// validCoins allows only characters a URL keeps.
	if c.Send != "" && validCoins(c.Send) {
		u += "&.send=" + c.Send
	}
	if c.MaxDeposit != "" && validCoins(c.MaxDeposit) {
		u += "&.max_deposit=" + c.MaxDeposit
	}
	return u
}

// escape encodes a query value so gnoweb and Adena both read it back as
// it was: a space is %20, since Adena does not turn '+' into a space.
func escape(v string) string {
	return strings.ReplaceAll(url.QueryEscape(v), "+", "%20")
}

// Command is the gnokey command that makes the call from a terminal, for
// the key or address named by key.
func (c Call) Command(key string) string {
	if c.Validate() != nil {
		return ""
	}
	n, _ := LookupNetwork(c.chain())
	if key == "" {
		key = "KEYNAME"
	}
	parts := []string{"gnokey maketx call", "-pkgpath " + shellQuote(c.Pkg), "-func " + shellQuote(c.Func)}
	for _, a := range c.Args {
		parts = append(parts, "-args "+shellQuote(a.Value))
	}
	if c.Send != "" {
		parts = append(parts, "-send "+shellQuote(c.Send))
	}
	if c.MaxDeposit != "" {
		parts = append(parts, "-max-deposit "+shellQuote(c.MaxDeposit))
	}
	parts = append(parts,
		"-gas-fee 1000000ugnot",
		"-gas-wanted "+strconv.FormatInt(c.gas(), 10),
		"-broadcast",
		"-chainid "+shellQuote(n.ChainID),
		"-remote "+shellQuote(n.RPC),
		shellQuote(key),
	)
	return strings.Join(parts, " \\\n  ")
}

// SignButton is a button that signs the call: through Adena on the
// function's $help page, or on c.Signer when it is set. An invalid call
// shows a warning in its place, so a mistake is visible on the page
// instead of producing a link that cannot work.
func SignButton(label string, c Call, variants ...ui.Variant) string {
	if err := c.Validate(); err != nil {
		return invalid(err)
	}
	u := c.HelpURL()
	if c.Signer != "" {
		u = c.SignURL()
	}
	if u == "" {
		return invalid(errors.New("action: signer must be an https URL without a query"))
	}
	return ui.Button(label, u, variants...)
}

// HelpLink is a text link to gnoweb's function page for the call.
func HelpLink(label string, c Call) string {
	u := c.HelpURL()
	if u == "" {
		return ""
	}
	return ui.Link(label, u)
}

// Review shows a call before it is signed: the network, realm, function,
// each argument and any coins sent, then the sign button, with the gnokey
// command folded underneath. Use it on the page a form leads to, so the
// visitor checks the call in the realm's own page first.
func Review(title string, c Call) string {
	if err := c.Validate(); err != nil {
		return invalid(err)
	}
	n, _ := LookupNetwork(c.chain())
	pairs := []string{
		"Network", ui.Text(n.Name) + " " + ui.Code(n.ChainID),
		"Realm", ui.Code(c.Pkg),
		"Function", ui.Code(c.Func),
	}
	for i, a := range c.Args {
		label := a.Name
		if label == "" {
			label = "Argument " + strconv.Itoa(i+1)
		}
		val := ui.Code(a.Value)
		if a.Value == "" {
			val = ui.Italic("empty")
		}
		pairs = append(pairs, label, val)
	}
	if c.Send != "" {
		pairs = append(pairs, "Sends", ui.Code(c.Send))
	}
	out := ""
	if t := strings.TrimSpace(title); t != "" {
		out += ui.Heading(3, t)
	}
	out += ui.KeyValue(pairs...)
	out += SignButton("Sign with Adena", c) + "\n\n"
	out += ui.Details("Use gnokey instead", ui.CodeBlock("bash", c.Command("KEYNAME")), false)
	return out
}

func invalid(err error) string {
	return ui.Alert(ui.Warning, "This action cannot be signed", ui.Text(err.Error()))
}

func argName(n string) string {
	if validParam(n) {
		return n
	}
	return ""
}

func validPkg(p string) bool {
	if len(p) > maxPkgLen || !strings.HasPrefix(p, "gno.land/r/") || strings.HasSuffix(p, "/") {
		return false
	}
	for _, seg := range strings.Split(p[len("gno.land/"):], "/") {
		if seg == "" || seg[0] < 'a' || seg[0] > 'z' {
			return false
		}
		for i := 0; i < len(seg); i++ {
			ch := seg[i]
			if !(ch >= 'a' && ch <= 'z') && !(ch >= '0' && ch <= '9') && ch != '_' && ch != '-' {
				return false
			}
		}
	}
	return true
}

func validFunc(f string) bool {
	if f == "" || len(f) > maxFuncName || f[0] < 'A' || f[0] > 'Z' {
		return false
	}
	return validIdent(f)
}

func validParam(n string) bool {
	if n == "" || len(n) > maxFuncName || n == "func" {
		return false
	}
	return validIdent(n)
}

func validIdent(s string) bool {
	for i := 0; i < len(s); i++ {
		ch := s[i]
		if !(ch >= 'a' && ch <= 'z') && !(ch >= 'A' && ch <= 'Z') && ch != '_' && !(i > 0 && ch >= '0' && ch <= '9') {
			return false
		}
	}
	return true
}

// validCoins accepts a comma-separated list of amount+denom, the format
// the chain parses: 1000ugnot or 5ugnot,10/gno.land/r/demo/foo:bar.
func validCoins(s string) bool {
	if len(s) > 256 {
		return false
	}
	for _, c := range strings.Split(s, ",") {
		i := 0
		for i < len(c) && c[i] >= '0' && c[i] <= '9' {
			i++
		}
		if i == 0 || i == len(c) || i > 30 {
			return false
		}
		d := c[i:]
		if !(d[0] >= 'a' && d[0] <= 'z') && d[0] != '/' {
			return false
		}
		for j := 0; j < len(d); j++ {
			ch := d[j]
			if !(ch >= 'a' && ch <= 'z') && !(ch >= '0' && ch <= '9') && !strings.ContainsRune("/:._-", rune(ch)) {
				return false
			}
		}
	}
	return true
}

// shellQuote quotes s for a POSIX shell.
func shellQuote(s string) string {
	safe := s != ""
	for i := 0; i < len(s) && safe; i++ {
		ch := s[i]
		safe = (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || strings.ContainsRune("/._-:", rune(ch))
	}
	if safe {
		return s
	}
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

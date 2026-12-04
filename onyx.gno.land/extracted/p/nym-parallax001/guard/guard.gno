package guard

import (
	"chain/banker"
	"chain/runtime"
	"errors"
	"strings"
	"time"

	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
)

var (
	ErrSpoofedRealm           = errors.New("parallax/guard: realm token is not current (Class-2 forgery)")
	ErrSubRealmUnauthorized   = errors.New("parallax/guard: caller pkgPath does not match anchored host#subpath")
	ErrSolvencyViolated       = errors.New("parallax/guard: post-call bank solvency invariant violated")
	ErrSessionExpired         = errors.New("parallax/guard: session key expired")
	ErrSessionRecipientDenied = errors.New("parallax/guard: recipient denied by session policy")
	ErrSessionCapExceeded     = errors.New("parallax/guard: rolling session spend cap exceeded")
)

// VerifyLiveCaller enforces gno-security.md Class-2 defense: rlm.IsCurrent() MUST be true
// before deriving caller identity from rlm.Previous().Address().
func VerifyLiveCaller(_ int, rlm realm) (address, error) {
	if rlm == nil || !rlm.IsCurrent() {
		return "", ErrSpoofedRealm
	}
	return rlm.Previous().Address(), nil
}

// IsHostOrSubRealm implements the exact anchored sub-realm authorization idiom
// from gno-interrealm-v2.md section 5.5. A bare strings.HasPrefix(pkgPath, host)
// is vulnerable to sibling package collisions (e.g. host="gno.land/r/a/foo" matching
// "gno.land/r/a/foobar" or "gno.land/r/a/foo/evil"). Anchoring on "#" prevents this.
func IsHostOrSubRealm(pkgPath, host string) bool {
	if host == "" || pkgPath == "" {
		return false
	}
	return pkgPath == host || strings.HasPrefix(pkgPath, host+"#")
}

// EscapeXML escapes characters unsafe inside XML and SVG text nodes or attributes.
func EscapeXML(s string) string {
	return strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&#39;").Replace(s)
}

// SanitizeCell strips Markdown table delimiters and control newlines from untrusted strings.
func SanitizeCell(s string) string {
	return strings.NewReplacer("|", "/", "\n", " ", "\r", " ").Replace(s)
}

// BankSnapshot captures an address's exact coin balance before an operation
// to verify runtime conservation / solvency post-conditions.
type BankSnapshot struct {
	Addr   address
	Denom  string
	Before int64
}

func NewBankSnapshot(addr address, denom string) BankSnapshot {
	ro := banker.NewReadonlyBanker()
	return BankSnapshot{
		Addr:   addr,
		Denom:  denom,
		Before: ro.GetCoin(addr, denom),
	}
}

// AssertMinDelta verifies that currentBalance - Before >= minDelta.
func (s BankSnapshot) AssertMinDelta(minDelta int64) (int64, error) {
	ro := banker.NewReadonlyBanker()
	after := ro.GetCoin(s.Addr, s.Denom)
	delta := after - s.Before
	if delta < minDelta {
		return delta, ErrSolvencyViolated
	}
	return delta, nil
}

// SessionWindow enforces rolling block-window spend caps, expiry checks, and recipient allowlists
// on top of Gno v1.8 protocol session keys (runtime.GetSessionInfo()).
type SessionWindow struct {
	MaxSpend     int64
	WindowBlocks int64
	Allowed      map[address]bool
	WindowStart  int64
	Spent        int64
}

func NewSessionWindow(maxSpend, windowBlocks int64, allowed []address) *SessionWindow {
	m := make(map[address]bool, len(allowed))
	for _, a := range allowed {
		if a.IsValid() {
			m[a] = true
		}
	}
	return &SessionWindow{
		MaxSpend:     maxSpend,
		WindowBlocks: windowBlocks,
		Allowed:      m,
		WindowStart:  runtime.ChainHeight(),
	}
}

func (sw *SessionWindow) Check(recipient address, spend int64) error {
	_, expiresAt, _, isSession := runtime.GetSessionInfo()
	if !isSession {
		return nil
	}
	return sw.checkSession(recipient, spend, runtime.ChainHeight(), time.Now().Unix(), expiresAt)
}

func (sw *SessionWindow) checkSession(recipient address, spend, h, nowUnix, expiresAt int64) error {
	if sw == nil {
		return nil
	}
	if expiresAt > 0 {
		if expiresAt >= 1_000_000_000 {
			if nowUnix >= expiresAt {
				return ErrSessionExpired
			}
		} else if h > expiresAt {
			return ErrSessionExpired
		}
	}
	if len(sw.Allowed) > 0 && !sw.Allowed[recipient] {
		return ErrSessionRecipientDenied
	}
	if spend <= 0 {
		return nil
	}
	if sw.WindowBlocks > 0 && h >= sw.WindowStart && h-sw.WindowStart >= sw.WindowBlocks {
		sw.WindowStart = h
		sw.Spent = 0
	}
	if sw.MaxSpend <= 0 || sw.Spent >= sw.MaxSpend || spend > sw.MaxSpend-sw.Spent {
		return ErrSessionCapExceeded
	}
	sw.Spent += spend
	return nil
}

// Hop records a single cross-realm execution step for causal call-DAG X-Ray rendering.
type Hop struct {
	From      string
	To        string
	Action    string
	CoinDelta int64
	Status    string // "PASS" or "BLOCKED"
}

// RenderCallDAGSVG renders a Base64 SVG call-graph X-Ray compatible with gnoweb (XML-escaped).
func RenderCallDAGSVG(title string, hops []Hop) string {
	w := 760
	rowH := 44
	h := 68 + len(hops)*rowH
	if h < 140 {
		h = 140
	}
	c := svg.NewCanvas(w, h).WithViewBox(0, 0, w, h)

	bg := svg.NewRectangle(0, 0, w, h, "#0a0e14")
	bg.RX, bg.RY = 10, 10
	bg.Attr.Stroke = "#1e293b"
	bg.Attr.StrokeWidth = "1"
	c.Append(bg)

	hdr := svg.NewText(20, 28, EscapeXML(title), "#e2e8f0")
	hdr.Attr.Style = "font-family:monospace;font-size:12px;font-weight:bold"
	c.Append(hdr)

	for i, hop := range hops {
		y := 46 + i*rowH
		accent := "#10b981"
		if hop.Status == "BLOCKED" {
			accent = "#f43f5e"
		}
		box := svg.NewRectangle(20, y, w-40, 34, "#111827")
		box.RX, box.RY = 6, 6
		box.Attr.Stroke = accent
		box.Attr.StrokeWidth = "1.2"
		c.Append(box)

		badge := svg.NewRectangle(28, y+7, 66, 20, accent)
		badge.RX, badge.RY = 4, 4
		c.Append(badge)

		btxt := svg.NewText(36, y+21, EscapeXML(hop.Status), "#0a0e14")
		btxt.Attr.Style = "font-family:monospace;font-size:10px;font-weight:bold"
		c.Append(btxt)

		line := ufmt.Sprintf("%s -> %s | %s (delta: %d ugnot)", hop.From, hop.To, hop.Action, hop.CoinDelta)
		if len(line) > 88 {
			line = line[:88] + "..."
		}
		txt := svg.NewText(106, y+21, EscapeXML(line), "#cbd5e1")
		txt.Attr.Style = "font-family:monospace;font-size:11px"
		c.Append(txt)
	}
	return c.Render(EscapeXML(title))
}

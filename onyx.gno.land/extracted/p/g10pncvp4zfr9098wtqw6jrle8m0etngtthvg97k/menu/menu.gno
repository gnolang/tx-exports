// Package menu lets a realm declare its effects, so anyone can compare what a
// call actually did against what the realm promised.
//
// A realm publishes its menu once:
//
//	var myMenu = menu.New("gno.land/r/me/bar", "1").
//		Dish("Pour").Spends("gno.land/r/me/pantry", 1).Calls("gno.land/r/me/pantry").
//		Note("Takes one TAVERN and pours one drink.").Done().
//		Build()
//
//	func Menu() string { return myMenu.String() }
//
// Tools read it with vm/qeval, parse it with Parse, and check an observed call
// with Compare. The TypeScript port in engine/src/menu.ts runs the same parity
// cases (parity_test.gno), so the two cannot drift.
package menu

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Header is the first line of every canonical menu. It versions the format.
const Header = "menu v1"

// Mismatch kinds returned by Compare.
const (
	Overspend      = "OVERSPEND"       // a dish took more of an asset than declared
	UndeclaredCall = "UNDECLARED_CALL" // a dish crossed into a realm it didn't list
	UnknownDish    = "UNKNOWN_DISH"    // the called function isn't on the menu
)

// Bounds keep menus small enough to store, render and compare cheaply.
const (
	MaxDishes  = 24
	MaxLimits  = 4
	MaxCalls   = 6
	MaxNoteLen = 160
	MaxTextLen = 16384
	maxField   = 256
)

// Limit is the most of one asset a dish may take from the caller. Asset is
// "ugnot" or a GRC20 realm path.
type Limit struct {
	Asset string
	Max   int64
}

// Dish declares the effects of one exported function.
type Dish struct {
	Func     string
	MaxSpend []Limit  // the most this function can take from the caller
	Calls    []string // realms it may cross into
	Note     string   // one plain sentence
}

// Menu is a realm's full declaration.
type Menu struct {
	Realm   string
	Version string
	Dishes  []Dish
}

// Observed is what a call actually did: per-asset totals taken from the
// caller and the realms it crossed into.
type Observed struct {
	Func   string
	Spent  []Limit
	Called []string
}

// Mismatch is one way the plate differs from the menu.
type Mismatch struct {
	Kind   string
	Detail string
}

// String renders a mismatch as KIND|detail.
func (mm Mismatch) String() string {
	return mm.Kind + "|" + mm.Detail
}

// Dish returns the dish for fn, or nil.
func (m *Menu) Dish(fn string) *Dish {
	if m == nil {
		return nil
	}
	for i := range m.Dishes {
		if m.Dishes[i].Func == fn {
			return &m.Dishes[i]
		}
	}
	return nil
}

// Max returns the declared limit for asset, and whether one was declared.
func (d *Dish) Max(asset string) (int64, bool) {
	for _, l := range d.MaxSpend {
		if l.Asset == asset {
			return l.Max, true
		}
	}
	return 0, false
}

// MayCall reports whether the dish lists path among its calls.
func (d *Dish) MayCall(path string) bool {
	for _, c := range d.Calls {
		if c == path {
			return true
		}
	}
	return false
}

// Compare checks an observed call against the menu. It is deterministic:
// UNKNOWN_DISH alone if the function isn't declared; otherwise every
// OVERSPEND in Spent order, then every UNDECLARED_CALL in Called order.
// Calls back into the menu's own realm are never undeclared.
func Compare(m *Menu, o Observed) []Mismatch {
	d := m.Dish(o.Func)
	if d == nil {
		return []Mismatch{{UnknownDish, ufmt.Sprintf("%s is not on the menu", o.Func)}}
	}
	var out []Mismatch
	for _, s := range o.Spent {
		if s.Max <= 0 {
			continue
		}
		max, ok := d.Max(s.Asset)
		if s.Max > max {
			if !ok {
				out = append(out, Mismatch{Overspend, ufmt.Sprintf("%s takes %d %s; the menu declares none", o.Func, s.Max, s.Asset)})
			} else {
				out = append(out, Mismatch{Overspend, ufmt.Sprintf("%s takes %d %s; the menu allows %d", o.Func, s.Max, s.Asset, max)})
			}
		}
	}
	for _, c := range o.Called {
		if c == m.Realm || d.MayCall(c) {
			continue
		}
		out = append(out, Mismatch{UndeclaredCall, ufmt.Sprintf("%s calls %s, which is not on the menu", o.Func, c)})
	}
	return out
}

// String returns the canonical text form. Parse(m.String()) round-trips, and
// equal menus always produce equal text.
//
//	menu v1
//	realm gno.land/r/me/bar
//	version 1
//	dish Pour
//	  spend gno.land/r/me/pantry 1
//	  call gno.land/r/me/pantry
//	  note Takes one TAVERN and pours one drink.
func (m *Menu) String() string {
	var b strings.Builder
	b.WriteString(Header + "\n")
	b.WriteString("realm " + m.Realm + "\n")
	b.WriteString("version " + m.Version + "\n")
	for _, d := range m.Dishes {
		b.WriteString("dish " + d.Func + "\n")
		for _, l := range d.MaxSpend {
			b.WriteString("  spend " + l.Asset + " " + strconv.FormatInt(l.Max, 10) + "\n")
		}
		for _, c := range d.Calls {
			b.WriteString("  call " + c + "\n")
		}
		if d.Note != "" {
			b.WriteString("  note " + d.Note + "\n")
		}
	}
	return b.String()
}

// Parse reads the canonical text form and validates it against the bounds.
func Parse(s string) (*Menu, error) {
	if len(s) > MaxTextLen {
		return nil, ufmt.Errorf("menu is %d bytes; the limit is %d", len(s), MaxTextLen)
	}
	lines := strings.Split(strings.TrimRight(s, "\n"), "\n")
	if len(lines) < 3 || lines[0] != Header {
		return nil, ufmt.Errorf("menu must start with %q", Header)
	}
	m := &Menu{}
	var d *Dish
	for i, line := range lines[1:] {
		n := i + 2
		indented := strings.HasPrefix(line, "  ")
		key, val, ok := strings.Cut(strings.TrimPrefix(line, "  "), " ")
		if !ok || val == "" {
			return nil, ufmt.Errorf("line %d: expected \"<key> <value>\"", n)
		}
		if indented != (key == "spend" || key == "call" || key == "note") {
			return nil, ufmt.Errorf("line %d: %q has the wrong indentation", n, key)
		}
		if indented && d == nil {
			return nil, ufmt.Errorf("line %d: %q before any dish", n, key)
		}
		switch key {
		case "realm":
			if m.Realm != "" || n != 2 {
				return nil, ufmt.Errorf("line %d: realm must be line 2, once", n)
			}
			m.Realm = val
		case "version":
			if m.Version != "" || n != 3 {
				return nil, ufmt.Errorf("line %d: version must be line 3, once", n)
			}
			m.Version = val
		case "dish":
			if len(m.Dishes) == MaxDishes {
				return nil, ufmt.Errorf("line %d: more than %d dishes", n, MaxDishes)
			}
			if m.Dish(val) != nil {
				return nil, ufmt.Errorf("line %d: dish %s declared twice", n, val)
			}
			m.Dishes = append(m.Dishes, Dish{Func: val})
			d = &m.Dishes[len(m.Dishes)-1]
		case "spend":
			asset, amt, ok := strings.Cut(val, " ")
			max, err := strconv.ParseInt(amt, 10, 64)
			if !ok || err != nil || max < 0 {
				return nil, ufmt.Errorf("line %d: spend needs an asset and a non-negative amount", n)
			}
			if _, dup := d.Max(asset); dup {
				return nil, ufmt.Errorf("line %d: %s spends %s twice", n, d.Func, asset)
			}
			if len(d.MaxSpend) == MaxLimits {
				return nil, ufmt.Errorf("line %d: more than %d limits", n, MaxLimits)
			}
			d.MaxSpend = append(d.MaxSpend, Limit{asset, max})
		case "call":
			if len(d.Calls) == MaxCalls {
				return nil, ufmt.Errorf("line %d: more than %d calls", n, MaxCalls)
			}
			if d.MayCall(val) {
				return nil, ufmt.Errorf("line %d: %s calls %s twice", n, d.Func, val)
			}
			d.Calls = append(d.Calls, val)
		case "note":
			if d.Note != "" {
				return nil, ufmt.Errorf("line %d: %s has two notes", n, d.Func)
			}
			d.Note = val
		default:
			return nil, ufmt.Errorf("line %d: unknown key %q", n, key)
		}
	}
	if err := m.Validate(); err != nil {
		return nil, err
	}
	return m, nil
}

// Validate checks field shapes and bounds. Builders and Parse both use it.
func (m *Menu) Validate() error {
	if !isToken(m.Realm) || !strings.Contains(m.Realm, "/r/") {
		return ufmt.Errorf("realm %q must be a realm path", m.Realm)
	}
	if !isToken(m.Version) {
		return ufmt.Errorf("version %q must be one word", m.Version)
	}
	if len(m.Dishes) > MaxDishes {
		return ufmt.Errorf("more than %d dishes", MaxDishes)
	}
	for _, d := range m.Dishes {
		if !isToken(d.Func) {
			return ufmt.Errorf("dish %q must be a function name", d.Func)
		}
		if len(d.MaxSpend) > MaxLimits || len(d.Calls) > MaxCalls {
			return ufmt.Errorf("dish %s has too many limits or calls", d.Func)
		}
		for _, l := range d.MaxSpend {
			if !isToken(l.Asset) || l.Max < 0 {
				return ufmt.Errorf("dish %s: bad limit %s %d", d.Func, l.Asset, l.Max)
			}
		}
		for _, c := range d.Calls {
			if !isToken(c) {
				return ufmt.Errorf("dish %s: bad call %q", d.Func, c)
			}
		}
		if len(d.Note) > MaxNoteLen || strings.Contains(d.Note, "\n") {
			return ufmt.Errorf("dish %s: note must be one line of at most %d bytes", d.Func, MaxNoteLen)
		}
	}
	return nil
}

// isToken reports whether s is a non-empty single word of printable ASCII.
func isToken(s string) bool {
	if s == "" || len(s) > maxField {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] <= ' ' || s[i] > '~' {
			return false
		}
	}
	return true
}

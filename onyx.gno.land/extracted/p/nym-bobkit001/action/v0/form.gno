package action

import (
	"strconv"
	"strings"
)

// Form builds a gnoweb form. Without Exec, submitting it reloads the
// realm's page with the fields in the query (read them with ui.Request):
// that is how a page takes input, for filters, searches or the arguments
// of a call to review and sign. With Exec, gnoweb shows the gnokey command
// for that function instead, filled in as the visitor types.
type Form struct {
	Path   string  // render path the form submits to, e.g. "send"; optional
	Exec   string  // exported function name; optional
	Fields []Field // in display order
}

// Field is one form control: Input, TextArea, Select, Checkbox or Radio.
type Field interface {
	markup() string
	name() string
}

// Input is a one-line field. Label is shown above it and inside it while
// empty. Type is text (default), number, email, tel or password.
type Input struct {
	Name, Label, Type, Value, Description string
	Required, Readonly                    bool
}

// TextArea is a multi-line field of 2 to 10 rows (default 4).
type TextArea struct {
	Name, Label, Value, Description string
	Rows                            int
	Required, Readonly              bool
}

// Select is a dropdown. gnoweb labels it with its name, title-cased, and
// shows each option's value.
type Select struct {
	Name, Description string
	Options           []string
	Selected          string
	Required          bool
}

// Checkbox is one box; a checked box submits Name=Value. With no Value it
// submits its Label.
type Checkbox struct {
	Name, Value, Label, Description string
	Checked                         bool
}

// Radio is a group of choices of which one is submitted.
type Radio struct {
	Name, Description string
	Options           []string
	Selected          string
	Required          bool
}

func (f Input) name() string    { return f.Name }
func (f TextArea) name() string { return f.Name }
func (f Select) name() string   { return f.Name }
func (f Checkbox) name() string { return f.Name }
func (f Radio) name() string    { return f.Name }

func (f Input) markup() string {
	t := f.Type
	switch t {
	case "", "text", "number", "email", "tel", "password":
	default:
		t = "text"
	}
	if t == "" {
		t = "text"
	}
	s := `<gno-input name="` + attr(f.Name) + `" type="` + t + `"`
	s += optAttr("placeholder", f.Label) + optAttr("value", f.Value) + optAttr("description", f.Description)
	return s + flags(f.Required, f.Readonly) + " />\n"
}

func (f TextArea) markup() string {
	s := `<gno-textarea name="` + attr(f.Name) + `"`
	s += optAttr("placeholder", f.Label) + optAttr("value", f.Value) + optAttr("description", f.Description)
	if f.Rows > 0 {
		r := f.Rows
		if r < 2 {
			r = 2
		}
		if r > 10 {
			r = 10
		}
		s += ` rows="` + strconv.Itoa(r) + `"`
	}
	return s + flags(f.Required, f.Readonly) + " />\n"
}

func (f Select) markup() string {
	var b strings.Builder
	for i, o := range f.Options {
		b.WriteString(`<gno-select name="` + attr(f.Name) + `" value="` + attr(o) + `"`)
		if i == 0 {
			b.WriteString(optAttr("description", f.Description))
			if f.Required {
				b.WriteString(` required="true"`)
			}
		}
		if o == f.Selected {
			b.WriteString(` selected="true"`)
		}
		b.WriteString(" />\n")
	}
	return b.String()
}

func (f Checkbox) markup() string {
	// gnoweb labels a box "value - placeholder", so with no Value the
	// label itself is the value: the box reads as its label and submits it.
	v, label := f.Value, f.Label
	if v == "" {
		v, label = label, ""
	}
	if v == "" {
		v = "true"
	}
	s := `<gno-input name="` + attr(f.Name) + `" type="checkbox" value="` + attr(v) + `"`
	s += optAttr("placeholder", label) + optAttr("description", f.Description)
	if f.Checked {
		s += ` checked="true"`
	}
	return s + " />\n"
}

func (f Radio) markup() string {
	var b strings.Builder
	for i, o := range f.Options {
		b.WriteString(`<gno-input name="` + attr(f.Name) + `" type="radio" value="` + attr(o) + `"`)
		if i == 0 {
			b.WriteString(optAttr("description", f.Description))
			if f.Required {
				b.WriteString(` required="true"`)
			}
		}
		if o == f.Selected {
			b.WriteString(` checked="true"`)
		}
		b.WriteString(" />\n")
	}
	return b.String()
}

// String renders the form. Fields without a usable name, and repeats of a
// name already used, are left out (gnoweb would reject them), as is a form
// with nothing left to fill in.
func (f Form) String() string {
	open := "<gno-form"
	if p := strings.TrimSpace(f.Path); p != "" {
		open += ` path="` + attr(p) + `"`
	}
	if f.Exec != "" {
		if !validFunc(f.Exec) {
			return ""
		}
		open += ` exec="` + f.Exec + `"`
	}
	var body strings.Builder
	seen := map[string]bool{}
	for _, fld := range f.Fields {
		if fld == nil {
			continue
		}
		n := fld.name()
		if !validFieldName(n) || seen[n] {
			continue
		}
		seen[n] = true
		body.WriteString(fld.markup())
	}
	if body.Len() == 0 {
		return ""
	}
	return "\n" + open + ">\n" + body.String() + "</gno-form>\n\n"
}

// validFieldName keeps names to what reads back cleanly from the query:
// letters, digits, _ and -, and not gnoweb's own __gno_path.
func validFieldName(n string) bool {
	if n == "" || len(n) > 64 || strings.HasPrefix(n, "__") {
		return false
	}
	for i := 0; i < len(n); i++ {
		ch := n[i]
		if !(ch >= 'a' && ch <= 'z') && !(ch >= 'A' && ch <= 'Z') && !(ch >= '0' && ch <= '9') && ch != '_' && ch != '-' {
			return false
		}
	}
	return true
}

func optAttr(k, v string) string {
	if v == "" {
		return ""
	}
	return " " + k + `="` + attr(v) + `"`
}

func flags(required, readonly bool) string {
	s := ""
	if required {
		s += ` required="true"`
	}
	if readonly {
		s += ` readonly="true"`
	}
	return s
}

// attr escapes text for a double-quoted attribute on one line.
func attr(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '&':
			b.WriteString("&amp;")
		case '"':
			b.WriteString("&quot;")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '\'':
			b.WriteString("&#39;")
		case '\n', '\r', '\t':
			b.WriteByte(' ')
		default:
			if r < 0x20 || r == 0x7f || (r >= 0x200b && r <= 0x200f) || (r >= 0x202a && r <= 0x202e) || (r >= 0x2066 && r <= 0x2069) {
				continue
			}
			b.WriteRune(r)
		}
	}
	return b.String()
}

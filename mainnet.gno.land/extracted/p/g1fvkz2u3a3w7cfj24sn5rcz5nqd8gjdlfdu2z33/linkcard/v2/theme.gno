package linkcard

// Theme is a color palette used to draw cards and buttons.
type Theme struct {
	Name     string // identifier used on chain, e.g. "tavern"
	Title    string // human label, e.g. "Tavern"
	BgFrom   string // background gradient start
	BgTo     string // background gradient end
	Text     string // main text color
	Muted    string // secondary text color
	Accent   string // highlights (handle, borders)
	ButtonBg string // link button fill
	ButtonFg string // link button label
	Font     string // CSS font-family list for body text
	Display  string // CSS font-family list for the painted name and link labels
}

const (
	fontSans  = "ui-sans-serif,system-ui,-apple-system,Segoe UI,Helvetica,Arial,sans-serif"
	fontSerif = "ui-serif,Georgia,Cambria,Times New Roman,serif"
	fontMono  = "ui-monospace,SFMono-Regular,Menlo,Consolas,monospace"
)

// themes is ordered: the first entry is the default.
var themes = []Theme{
	{
		Name: "tavern", Title: "Tavern",
		BgFrom: "#3b2414", BgTo: "#7a4a22",
		Text: "#fff4e0", Muted: "#e8c99b", Accent: "#ffb547",
		ButtonBg: "#ffb547", ButtonFg: "#2b1a0e", Font: fontSerif, Display: `'Iowan Old Style','Palatino Linotype',Palatino,Georgia,serif`,
	},
	{
		Name: "midnight", Title: "Midnight",
		BgFrom: "#0b1026", BgTo: "#28306b",
		Text: "#eef1ff", Muted: "#aab3e6", Accent: "#8ea2ff",
		ButtonBg: "#3a4790", ButtonFg: "#eef1ff", Font: fontSans, Display: `Didot,'Bodoni 72','Bodoni MT',Georgia,serif`,
	},
	{
		Name: "meadow", Title: "Meadow",
		BgFrom: "#e9f7df", BgTo: "#b9e3a4",
		Text: "#1d3b17", Muted: "#3f6b34", Accent: "#2f7d32",
		ButtonBg: "#2f7d32", ButtonFg: "#f4fff0", Font: fontSans, Display: `'Hoefler Text','Book Antiqua',Palatino,Georgia,serif`,
	},
	{
		Name: "neon", Title: "Neon",
		BgFrom: "#0a0a0a", BgTo: "#1f0937",
		Text: "#f5f5f5", Muted: "#c7a6ff", Accent: "#39ff9f",
		ButtonBg: "#39ff9f", ButtonFg: "#0a0a0a", Font: fontMono, Display: fontMono,
	},
	{
		Name: "paper", Title: "Paper",
		BgFrom: "#fbf8f1", BgTo: "#efe8d8",
		Text: "#24201a", Muted: "#6b6253", Accent: "#b4532a",
		ButtonBg: "#24201a", ButtonFg: "#fbf8f1", Font: fontSerif, Display: `Baskerville,'Baskerville Old Face','Libre Baskerville',Georgia,serif`,
	},
	{
		Name: "ocean", Title: "Ocean",
		BgFrom: "#023047", BgTo: "#0a7ea4",
		Text: "#f1fbff", Muted: "#b5e6f7", Accent: "#ffd166",
		ButtonBg: "#ffd166", ButtonFg: "#023047", Font: fontSans, Display: `'Gill Sans','Gill Sans MT',Optima,Candara,sans-serif`,
	},
	{
		Name: "rose", Title: "Rose",
		BgFrom: "#fff0f3", BgTo: "#ffc4d1",
		Text: "#4a1022", Muted: "#8a3a52", Accent: "#d6336c",
		ButtonBg: "#d6336c", ButtonFg: "#fff0f3", Font: fontSans, Display: `'Snell Roundhand','Apple Chancery','Segoe Script',cursive`,
	},
}

// DefaultTheme is the theme used when none (or an unknown one) is chosen.
func DefaultTheme() Theme {
	return themes[0]
}

// ThemeNames lists every available theme identifier, default first.
func ThemeNames() []string {
	names := make([]string, len(themes))
	for i, t := range themes {
		names[i] = t.Name
	}
	return names
}

// Themes returns a copy of every available theme.
func Themes() []Theme {
	out := make([]Theme, len(themes))
	copy(out, themes)
	return out
}

// HasTheme reports whether name is a known theme identifier.
func HasTheme(name string) bool {
	for _, t := range themes {
		if t.Name == name {
			return true
		}
	}
	return false
}

// GetTheme returns the theme called name, or the default theme.
func GetTheme(name string) Theme {
	for _, t := range themes {
		if t.Name == name {
			return t
		}
	}
	return DefaultTheme()
}

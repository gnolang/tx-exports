package croftkit

const DefaultTheme = "ember"

// IsValidTheme reports whether name is one of Croft's supported themes.
func IsValidTheme(name string) bool {
	switch name {
	case "ember", "oak", "moss":
		return true
	default:
		return false
	}
}

// ThemeIcon returns the header icon for a theme (defaults to ember).
func ThemeIcon(name string) string {
	switch name {
	case "oak":
		return "🌳"
	case "moss":
		return "🌿"
	default:
		return "🔥"
	}
}

// ThemeLabel returns the display label for a theme.
func ThemeLabel(name string) string {
	switch name {
	case "oak":
		return "🌳 Oak"
	case "moss":
		return "🌿 Moss"
	default:
		return "🔥 Ember"
	}
}

// AllThemes returns the ordered list of supported theme names.
func AllThemes() []string {
	return []string{"ember", "oak", "moss"}
}

package crossremix

// Label is a tiny public read for the cross-address proof.
func Label() string { return "independent-author-parent" }

func Render(path string) string {
	return "# Sample parent realm\n\nA deployed realm owned by the author key.\n"
}

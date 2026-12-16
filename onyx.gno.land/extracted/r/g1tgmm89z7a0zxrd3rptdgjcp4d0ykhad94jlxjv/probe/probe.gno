package probe

// Render shows a fixed line so the deploy pipeline can be checked end to end.
func Render(_ string) string {
	return "# pipeline probe\nThis realm only checks how long the package approver takes on onyx-1."
}

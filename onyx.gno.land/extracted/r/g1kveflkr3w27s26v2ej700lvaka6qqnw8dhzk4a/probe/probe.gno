// Package probe proves one thing: Adena can upload a package to Onyx
// (MsgAddPackage, /vm.m_addpkg) and the chain enables it.
package probe

// Render returns the realm's page.
func Render(path string) string {
	if path != "" {
		return "Not found.\n"
	}
	return "# Upload check\n\nThis realm was uploaded through Adena.\n"
}

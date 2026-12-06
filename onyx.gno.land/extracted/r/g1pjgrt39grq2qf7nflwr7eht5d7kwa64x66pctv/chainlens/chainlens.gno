package chainlens

const version = "0.1.0"

// Version returns the release recorded by this realm.
func Version() string {
	return version
}

// Render publishes the initial ChainLens release on Gno.land.
func Render(path string) string {
	if path == "version" {
		return version
	}
	return "# ChainLens\n\nMultichain explorer for Gno.land, Ethereum, and Polygon.\n\nRealm version: " + version
}

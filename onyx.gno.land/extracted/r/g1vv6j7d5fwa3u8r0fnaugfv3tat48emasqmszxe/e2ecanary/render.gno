package e2ecanary

// Render returns a fixed line: the v1.8.1-rc.1 rehearsal canary of gno-core infra.
func Render(_ string) string {
	return "e2ecanary v1.8.1-rc.1 ok"
}

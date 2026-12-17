package demo

import "gno.land/p/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/xrealm"

const registryPath = xrealm.RealmPath("gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/registry")

func Render(path string) string {
	if path != "" {
		return "# Composer\n\nUnknown path: `" + path + "`"
	}
	last := "none"
	if lastReceipt != "" {
		last = string(lastReceipt)
	}
	return "# Cross-Realm Composer\n\n" +
		"Composes `echov2` and `vault` through the registry, verifies both snapshots, then records a receipt.\n\n" +
		"- Consumer: `" + string(realmPath) + "` v" + ConsumerManifest().Version.String() + "\n" +
		"- Last receipt: `" + last + "`\n" +
		"- Registry: `" + string(registryPath) + "`\n"
}

func LastReceipt() xrealm.CompositionID {
	return lastReceipt
}

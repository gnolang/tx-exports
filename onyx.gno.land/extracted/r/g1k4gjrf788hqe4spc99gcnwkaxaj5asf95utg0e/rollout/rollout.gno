package rollout

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/nt/ufmt/v0"

	"gno.land/r/g1k4gjrf788hqe4spc99gcnwkaxaj5asf95utg0e/releasequorum"
)

var (
	deployer  = unsafe.PreviousRealm().Address()
	namespace = strings.TrimSuffix(unsafe.CurrentRealm().PkgPath(), "/rollout")
)

var (
	project string
	version string
	digest  string
	receipt int64
)

// Record saves the first rollout for this consumer. The authorization is
// evaluated against Release Quorum in the same transaction as the write.
func Record(cur realm, slug, release, sha256 string) {
	caller := cur.Previous()
	if !caller.IsUserCall() || caller.Address() != deployer {
		panic("submit a direct call from the rollout wallet")
	}
	if !releasequorum.Check(deployer, slug, release, sha256) {
		panic("release policy has not cleared this exact fingerprint")
	}
	if project != "" {
		panic("this rollout already has a receipt")
	}
	project, version, digest = slug, release, sha256
	receipt = runtime.ChainHeight()
	chain.Emit("RolloutRecorded", "project", slug, "version", release, "digest", sha256)
}

func Render(_ string) string {
	const intro = "# Rollout desk\n\n> A downstream realm checks the exact artifact before it records a rollout.\n\n"
	if project == "" {
		return intro + "No rollout has been recorded. The release must meet its review quorum before the rollout wallet can proceed.\n"
	}

	base := "/" + strings.TrimPrefix(namespace, "gno.land/") + "/releasequorum"
	status := "Blocked now"
	if releasequorum.Check(deployer, project, version, digest) {
		status = "Cleared now"
	}
	return intro + ufmt.Sprintf("## %s · %s\n\n**%s** · rollout recorded at block %d\n\nSHA-256\n\n```text\n%s\n```\n\n[Read the release receipt](%s:%s/%s/%s)\n",
		project, version, status, receipt, digest, base, string(deployer), project, version)
}

package mintmark_sponsor

import (
	"strconv"
	"strings"

	"gno.land/r/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/lamplighter/registry/v2"
)

// Render explains the realm. The path job/<id> shows what an issuer needs to
// accept that job.
func Render(path string) string {
	registryURL := strings.TrimPrefix(registry.Path(), "gno.land")
	if rest, ok := strings.CutPrefix(path, "job/"); ok {
		id, err := strconv.ParseUint(rest, 10, 64)
		if err != nil || !registry.Exists(id) {
			return "# No such job\n\nThe [Lamplighter registry](" + registryURL + ") holds no job with this id.\n"
		}
		sid := utoa(id)
		return "# Sponsor job " + sid + "\n\n" +
			"[Job " + sid + "](" + registryURL + ":job/" + sid + ") holds " +
			strconv.FormatInt(registry.Balance(id), 10) + " ugnot and pays " +
			strconv.FormatInt(registry.Reward(id), 10) + " ugnot per run. Its owner is `" + registry.Owner(id) +
			"`, which can cancel the job and keep its balance.\n\n" +
			"To accept this job, the issuer of a series calls `AddMerchant` on MintMark with:\n\n" +
			"- merchantAddr: `" + JobAddress(id).String() + "`\n" +
			"- payoutAddr: `" + RegistryAddress().String() + "`\n\n" +
			"**Before you accept:** the reward goes to whoever runs the job, and that can be someone who bought the vouchers at a discount. " +
			"Accept only a job whose reward is close to what a run costs, and which runs only when there is real work to do.\n\n" +
			"**Do not send GNOT to the merchantAddr.** It only identifies the job, and nothing can return coins sent there. " +
			"To pay with GNOT, use `Fund` on the registry.\n"
	}
	return "# MintMark Sponsor\n\n" +
		"Pay for a [Lamplighter](" + registryURL + ") job with MintMark vouchers.\n\n" +
		"1. The issuer of a series accepts a job. The page `job/<id>` of this realm shows the two addresses to use.\n" +
		"2. A holder without vouchers mints them on MintMark first, with `CoFundMint` for a co-funded series such as `brew`.\n" +
		"3. The holder calls `Sponsor` with the series, the job id and the vouchers attached.\n" +
		"4. The vouchers are burned and the job is credited with their backing in the same transaction.\n\n" +
		"If `Sponsor` fails, the holder keeps the vouchers.\n"
}

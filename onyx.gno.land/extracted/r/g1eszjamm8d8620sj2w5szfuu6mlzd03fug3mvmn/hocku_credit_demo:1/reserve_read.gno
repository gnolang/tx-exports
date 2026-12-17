package hocku_credit_demo

import "strconv"

// Monetary amounts, block heights and versions are integer strings in JSON.
func GetAccountJSON(owner address) string {
	view := GetAccount(owner)
	return `{"owner":` + strconv.Quote(view.Owner.String()) +
		`,"asset":"ugnot","idleReserve":` + quoteInt(view.IdleReserve) +
		`,"goalBalance":` + quoteInt(view.GoalBalance) +
		`,"totalSwept":` + quoteInt(view.TotalSwept) +
		`,"deployedBasis":` + quoteInt(view.DeployedBasis) +
		`,"positionVersion":` + strconv.Quote(strconv.FormatUint(positions[owner].version, 10)) + `}`
}

func QuoteSweepJSON(owner address) string {
	view := QuoteSweep(owner)
	net, eligible := "null", "null"
	if view.Status == sweepAvailable {
		net, eligible = quoteInt(view.NetUgnot), quoteInt(view.Eligible)
	}
	return `{"status":` + strconv.Quote(view.Status) +
		`,"asset":"ugnot","basis":` + quoteInt(view.Basis) +
		`,"netUgnot":` + net + `,"eligible":` + eligible +
		`,"version":` + strconv.Quote(strconv.FormatUint(view.Version, 10)) +
		`,"height":` + quoteInt(view.Height) + `}`
}

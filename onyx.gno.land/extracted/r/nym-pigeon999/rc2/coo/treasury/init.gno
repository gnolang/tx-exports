// Package treasury is the Coo community treasury (like gnoswap's community_pool).
// It collects the service fees charged by the Coo realm (campaign and link creation fees)
// and any donation, in ugnot or GRC20 tokens registered in grc20reg,
// and pays them out only on a manager's order.
//
// Permissions live in the access realm (gno.land/r/nym-pigeon999/rc2/coo/access):
// only members of its RoleTreasuryManager role may withdraw.
// The role starts empty; the access admin grants it.
// Keep the admin and the managers on different keys:
// a leaked manager key can then withdraw but not grant roles or take the admin seat.
// The admin can always grant itself the role (governance cannot),
// so a leaked admin key can drain the treasury; guard that key accordingly.
//
// Every exported function resolves its caller once, from cur, and passes that address down;
// helpers never read the realm context themselves.
// Failures panic as "treasury: <code>: <detail>".
package treasury

func init(cur realm) {
	self = cur.Address()
}

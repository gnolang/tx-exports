// Realm rules offers r/dice/v3 a table of payouts: a win pays 99% of fair odds.
//
// Deploying it proposes the table, and nothing changes until the game's owner accepts
// it. The table is data; this realm's code never runs inside the game. It is also the
// template for a table of your own: any realm, in any namespace, can propose one.
package rules

import (
	"strconv"
	"strings"

	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/dice/v3"
)

// Prices is what a win pays for each target, in basis points of the stake: 99% of the
// fair payout, 100/target.
func Prices() string {
	var out []string
	for target := dice.MinTarget; target <= dice.MaxTarget; target++ {
		out = append(out, strconv.FormatInt(100*9_900/target, 10))
	}
	return strings.Join(out, ",")
}

func init(cur realm) { dice.ProposeRules(cross(cur), Prices()) }

// Propose offers the table again, to a new owner of the game: proposals end with
// the owner they were made to. Anyone may call it.
func Propose(cur realm) { dice.ProposeRules(cross(cur), Prices()) }

func Render(_ string) string {
	return "# dice rules: 1% house edge\n\nA win on target T pays 99/T times the stake.\n"
}

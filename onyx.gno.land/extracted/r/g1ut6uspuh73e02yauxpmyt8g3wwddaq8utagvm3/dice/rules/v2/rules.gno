// Realm rules is a rules module for r/dice/v2: a win pays 99% of fair odds.
//
// Deploying it proposes it. The game reads its prices once, then, and nothing
// changes until the game's owner accepts them. It is also the template for a
// module of your own: any realm, in any namespace, can propose one the same way.
package rules

import "gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/dice/v2"

type onePercent struct{}

// PayoutBps returns 99% of the fair payout, 100/target.
func (onePercent) PayoutBps(target int64) int64 { return 100 * 9_900 / target }

func init(cur realm) { dice.ProposeRules(cross(cur), onePercent{}) }

// Propose offers the rules again, to a new owner of the game: proposals end with
// the owner they were made to. Anyone may call it.
func Propose(cur realm) { dice.ProposeRules(cross(cur), onePercent{}) }

func Render(_ string) string {
	return "# dice rules: 1% house edge\n\nA win on target T pays 99/T times the stake.\n"
}

// Realm dicerules is a payout module for the dice game, published by the game's
// buyer in the buyer's own namespace. A win pays 95% of fair odds.
package dicerules

import "gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/dice"

type fivePercent struct{}

func (fivePercent) PayoutBps(target int64) int64 { return 100 * 9_500 / target }

func init(cur realm) { dice.ProposeRules(cross(cur), fivePercent{}) }

func Render(_ string) string { return "# dice rules: 5% house edge\n" }

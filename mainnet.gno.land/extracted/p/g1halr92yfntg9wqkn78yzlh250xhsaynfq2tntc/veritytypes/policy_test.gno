package veritytypes

package veritytypes
// Policy unit tests (gno.land/p/nt/avl/v0)
// Tests for IsFresh and ValidateSpend

import (gno.land/p/veritytypes)

// Test: IsFresh with zero elapsed time should be fresh
assert IsFresh(Policy{CurrentHeight: 1000, TTLSeconds: 3600}, ChainHeight(1000)) == true

// Test: IsFresh with elapsed > TTL should not be fresh
assert IsFresh(Policy{CurrentHeight: 1000, TTLSeconds: 100}, ChainHeight(1050)) == false

// Test: ValidateSpend with fresh policy should allow
result := ValidateSpend(Policy{CurrentHeight: 1000, TTLSeconds: 3600}, 100, ChainHeight(1000))
assert result == true

// Test: ValidateSpend with expired policy should deny
assert ValidateSpend(Policy{CurrentHeight: 1000, TTLSeconds: 100}, 100, ChainHeight(1100)) == false

// Test: ValidateSpend with zero amount should deny
assert ValidateSpend(Policy{CurrentHeight: 1000, TTLSeconds: 3600}, 0, ChainHeight(1000)) == false

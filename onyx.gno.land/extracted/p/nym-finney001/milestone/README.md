# milestone

An append-only register of addresses that claimed a moment: one claim per
address, numbered in the order they arrive. It was built for Day 100 and works
for any "I was there" moment: a launch, an anniversary, an event.

The package holds no state of its own. A realm creates a `Register` and
decides who may claim, and when. The register guarantees the rest:

- each address claims at most once;
- serial numbers start at 1 and follow claim order;
- claims can't be changed or removed;
- reads return copies, so callers can't alter a claim.

## Use it

```go
import "gno.land/p/nym-finney001/milestone"

var attendees = milestone.New()

func Checkin(cur realm) {
	caller := cur.Previous().Address()
	if _, err := attendees.Add(caller, runtime.ChainHeight(), time.Now(), ""); err != nil {
		panic(err)
	}
}
```

| Method | Does |
|---|---|
| `Add(addr, height, time, note)` | records a claim, or fails if the address already claimed |
| `Has(addr)`, `Get(addr)` | look up one address |
| `BySerial(n)` | look up a claim by its number |
| `Size()` | the number of claims |
| `Latest(offset, count)` | a page of claims, newest first |
| `Pages(perPage)` | how many pages the register fills |

Each `Claim` has a `Serial`, an `Addr`, the block `Height`, the `Time` and an
optional `Note`.

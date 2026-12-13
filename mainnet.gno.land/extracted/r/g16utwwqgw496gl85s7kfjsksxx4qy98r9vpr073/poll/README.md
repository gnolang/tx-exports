# Poll realm

A small on-chain poll board, written to be imported into GnoLabs and deployed
from there as proof of use. It is not one of GnoLabs' templates.

- Anyone opens a poll with 2 to 6 options: `CreatePoll(question, options)`,
  options separated by `|`, for example `Gno|Go|Both`.
- Every address votes once per poll: `Vote(id, option)`, option counted from 1.
- The creator closes it: `Close(id)`.
- `Render("")` lists the latest polls; `Render("<id>")` shows one poll's
  results as bars.

| Function | Kind | Who |
|---|---|---|
| `CreatePoll(question, options string) int` | crossing (transaction) | anyone |
| `Vote(id, option int)` | crossing (transaction) | anyone, once per poll, while open |
| `Close(id int)` | crossing (transaction) | the poll's creator |
| `Count() int` | query | anyone |
| `HasVoted(id int, addr address) bool` | query | anyone |
| `Results(id int) (...)` | query | anyone |

`gnomod.toml` says `gno.land/r/myname/poll`. GnoLabs replaces that line with
the path you choose when you import it (by default your own address namespace,
`gno.land/r/<your g1 address>/poll`).

Checked with gno v1.8.1-rc.1: `gno lint` is clean, the 5 tests pass, and a
local gnodev deploy plus `CreatePoll` and `Vote` calls work.

Download it as a zip from the site: `/proof/gnolabs-poll.zip`.

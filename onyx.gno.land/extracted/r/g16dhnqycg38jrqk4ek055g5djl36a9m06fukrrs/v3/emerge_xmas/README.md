# Emerge Christmas shirt 2026

`gno.land/r/g16dhnqycg38jrqk4ek055g5djl36a9m06fukrrs/emerge_xmas`: a limited, numbered shirt for players who took part in the Emerge Christmas event.

- **Open:** 21 Dec 2026 00:00 UTC to 7 Jan 2027 00:00 UTC (`opens` and `closes` in `shirt.gno`). Outside these dates, `CheckIn` and `Claim` return `ErrClosed`.
- **`CheckIn(cur)`** records how many matches your Emerge profile has saved so far. It reads `emerge.GetProfileJSON`, so you need a profile first. The game calls this for you after your first saved match of the event.
- **`Claim(cur) int`** works once you have saved at least `Need` (3) more matches since checking in. It gives you the next serial number. Each address gets one shirt, and the shirt can't be sent or sold.
- **Read:** `Has(addr)`, `ShirtNumber(addr)`, `Count()`, `StatusJSON(addr)` (`open, opens, closes, checked_in, played, need, number, total`). The game reads `StatusJSON` and hides its shirt card when this realm isn't on the network. `Render` shows the event and the owners.

The realm imports the **mainnet** emerge realm. On the onyx testnet, point the import at `.../v3/emerge`, and the game will look for `.../v3/emerge_xmas` there (`xmasPath` in `src/gno.js`).

Tests: copy this folder into `gno-src/examples/gno.land/r/<deployer>/emerge_xmas` and run `gno test .` (3 tests).

Deploy it like the other realms (`gnokey maketx addpkg`), with the folder's `gnomod.toml` module path. Owners wear the shirt in game: the client stores the shirt number, puts a red knit on the avatar, and sends it in `hello`, so other players see it too.

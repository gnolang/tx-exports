# Vouch Pool

A social escrow realm for Gno.land, built for the Gnome Tavern hackathon.

Someone posts a need with proof. Donors lock GNOT on that post and choose how many community vouches must happen before their money is released. When the vouch count reaches a donor's number, the funds go straight to the author and the donor earns points.

## How it works

1. **Post.** An author calls `CreatePost(title, body, proof)`. Proof is a link or content hash. One open post per author.
2. **Fund.** A donor calls `Deposit(postID, threshold)` and sends `ugnot` with the transaction. The coins sit in the realm's escrow. Any number of donors can fund one post, up to 20 live deposits.
3. **Vouch.** An eligible member calls `Vouch(postID)`. Each address can vouch once per post and cannot vouch for its own post.
4. **Release.** When the vouch count reaches a deposit's threshold, that deposit is paid to the author in the same transaction, and the donor gets one point per whole GNOT.
5. **Expire.** Each deposit is locked for 7 days. After that it can no longer be released, and the donor calls `Reclaim(postID, depositID)` to take it back.

### Rules enforced on-chain

| Rule | Why |
|---|---|
| No two live deposits on a post share a threshold | One vouch releases at most one deposit, so there is no loop over donors in the vouch transaction |
| Threshold must be above the post's current vouch count | Stops a deposit from releasing the moment it is made |
| Minimum deposit of 1 GNOT, exactly one coin type (`ugnot`) | Keeps accounting simple and points meaningful |
| Authors cannot fund or vouch for their own post | Basic self-dealing guard |
| Deposits are locked for 7 days, then reclaimable | Vouchers can trust that the money will not vanish while they decide |
| State is updated before coins move | Escrow accounting stays correct if a payment fails |
| Points are awarded only on release, scaled by amount | Farming points with fake posts costs real money |

Points are only a stored balance for now (`PointsOf(address)`). A later utility can read them.

## Who does the checking (Telegram, 4 years and above)

A realm cannot look at Telegram. The chain only knows addresses, so something off-chain has to vouch for each member. The design:

1. You run a **verifier**: one Gno address whose key you control, plus a small Telegram bot.
2. A member sends their Gno address to the bot, then proves they own both the Telegram account and the address (for example by signing a challenge the bot sends).
3. The bot checks that the Telegram account is at least 4 years old. Telegram does not publish creation dates, so the bot can only **estimate** age, for example from the numeric user ID, which grows over time. Treat the result as an estimate and say so.
4. If it passes, the verifier calls `MarkEligible(address)`. From then on the realm lets that address vouch.
5. The realm stores only the eligible flag, never the handle, so no Telegram identity goes on-chain.

Trust model, stated plainly: the verifier is a trusted party for eligibility. Everything else (escrow, thresholds, release, expiry) is enforced by the realm. The verifier can be changed with `SetVerifier`, and a member can be removed with `RevokeEligible`.

## Test it

The unit tests cover the pure helpers:

```
gno test .
```

Realm behaviour (callers, sent coins, transfers) needs a running chain. Start a local node from this folder:

```
gnodev .
```

Then, with test accounts `alice` (verifier and deployer), `bob` (author), `carol` (donor) and `dave` (voucher), call the realm. Replace `YOUR_G1_ADDRESS` in `gnomod.toml` with the deployer's address first.

```
# alice marks dave eligible
gnokey maketx call -pkgpath "gno.land/r/YOUR_G1_ADDRESS/vouchpool" -func "MarkEligible" \
  -args "<dave g1 address>" \
  -gas-fee 1000000ugnot -gas-wanted 20000000 -chainid dev -remote http://localhost:26657 -broadcast alice

# bob posts a need
gnokey maketx call -pkgpath "gno.land/r/YOUR_G1_ADDRESS/vouchpool" -func "CreatePost" \
  -args "Need help with rent" -args "Details here" -args "https://example.com/proof" \
  -gas-fee 1000000ugnot -gas-wanted 20000000 -chainid dev -remote http://localhost:26657 -broadcast bob

# carol deposits 2 GNOT, released at 1 vouch
gnokey maketx call -pkgpath "gno.land/r/YOUR_G1_ADDRESS/vouchpool" -func "Deposit" \
  -args "0" -args "1" -send "2000000ugnot" \
  -gas-fee 1000000ugnot -gas-wanted 20000000 -chainid dev -remote http://localhost:26657 -broadcast carol

# dave vouches: the deposit releases to bob
gnokey maketx call -pkgpath "gno.land/r/YOUR_G1_ADDRESS/vouchpool" -func "Vouch" \
  -args "0" \
  -gas-fee 1000000ugnot -gas-wanted 20000000 -chainid dev -remote http://localhost:26657 -broadcast dave
```

Check that bob's balance rose by 2 GNOT, that `PointsOf(carol)` is 2, and that the feed at `/r/YOUR_G1_ADDRESS/vouchpool` shows the deposit as released. Also try the failure cases: a non-eligible vouch, a duplicate threshold, a deposit below 1 GNOT, and `Reclaim` before expiry.

## Deploy to the testnet

Get test tokens from the faucet, find the current chain ID in the Gno networks docs, then run `gnokey maketx addpkg` against `https://rpc.latest.testnets.gno.land:443` with `-pkgdir .`.

## Known limits

- Proof is a link or hash. The chain cannot judge whether a need is real, so the vouch threshold and the eligible-voucher set are the defense. A group of eligible accounts that collude can still push through a fake post.
- Telegram account age is an estimate (see above).
- Early withdrawal is not allowed by design. If you want donors to be able to withdraw before expiry, remove the expiry check in `Reclaim`.
- This code was written against the current Gno docs but was not compiled in the environment where it was authored. Run `gno test .` and the `gnodev` walkthrough above before deploying, and fix any API differences your toolchain version reports.

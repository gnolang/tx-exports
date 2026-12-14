# TavernFund

Crowdfunding for the tavern — a [Gno.land](https://gno.land) realm on the
Onyx testnet.

A creator opens a campaign with a funding goal (in GNOT) and a deadline.
Backers pledge test GNOT. When the deadline passes:

- **Goal reached** → anyone can call `Release` and the full raised amount
  is paid to the creator.
- **Goal missed** → every backer can call `ClaimRefund` and get their own
  pledges back.

No funds are ever locked without a way out. A campaign with no pledges can
be cancelled by its creator.

Built for the **Gnome Tavern Hackathon** (Gno.land via DoraHacks, Dec 2026).

## Live deployment

- Realm: [`gno.land/r/g1mqe2764ny79txq4ernqqytad4ejk5r3557enwv/tavernfund`](https://onyx.testnets.gno.land/r/g1mqe2764ny79txq4ernqqytad4ejk5r3557enwv/tavernfund)
- Network: Onyx testnet (`onyx-1`), all amounts in `ugnot`
  (1 GNOT = 1,000,000 ugnot). Testnet only — no real money.

## How to use

```sh
# Create a campaign: goal 10 GNOT, deadline as unix seconds
gnokey maketx call \
  -pkgpath "gno.land/r/g1mqe2764ny79txq4ernqqytad4ejk5r3557enwv/tavernfund" \
  -func CreateCampaign \
  -args '"My project"' -args '"What it is"' -args 10000000 -args 1797388800 \
  -gas-fee 5000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>

# Pledge 2 GNOT to campaign #1
gnokey maketx call \
  -pkgpath "gno.land/r/g1mqe2764ny79txq4ernqqytad4ejk5r3557enwv/tavernfund" \
  -func Pledge -args 1 -send 2000000ugnot \
  -gas-fee 5000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>

# After the deadline: release a funded campaign, or claim a refund
gnokey maketx call -pkgpath "gno.land/r/g1mqe2764ny79txq4ernqqytad4ejk5r3557enwv/tavernfund" \
  -func Release -args 1 -gas-fee 5000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>

gnokey maketx call -pkgpath "gno.land/r/g1mqe2764ny79txq4ernqqytad4ejk5r3557enwv/tavernfund" \
  -func ClaimRefund -args 1 -gas-fee 5000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>
```

Get test GNOT from the faucet: https://faucet.gno.land (pick Onyx).

Read-only queries (no transaction needed):

```sh
gnokey query qeval "gno.land/r/g1mqe2764ny79txq4ernqqytad4ejk5r3557enwv/tavernfund" "NumCampaigns()" -remote https://rpc.onyx.testnets.gno.land:443
gnokey query qeval "gno.land/r/g1mqe2764ny79txq4ernqqytad4ejk5r3557enwv/tavernfund" "CampaignStatus(1)" -remote https://rpc.onyx.testnets.gno.land:443
```

## Rules

| Rule | Value |
|---|---|
| Goal | 1 – 1,000,000 GNOT |
| Pledge | min 0.001 GNOT per call |
| Deadline | 1 hour – 90 days from creation |
| Campaigns | max 200 stored |
| Pledges | max 1,000 per campaign |

## Development

Requires Gno v1.8.0 and the source tree as `GNOROOT`
(the prebuilt binaries alone cannot resolve the stdlib):

```sh
export GNOROOT=$HOME/.gno/gno-1.8.0
gno test ./...
```

Tests cover the happy paths (funded release pays the creator in full,
failed refunds return each backer their own pledges), all validation
rejections, cancel rules, and the gnoweb render.

## License

MIT.

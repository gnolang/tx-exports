# AevumPay Gno Invoice Registry

A stateful Gno.land realm for merchant-owned invoice records. It is a separate component of the AevumPay ecosystem and is being developed for the Gnome Tavern Hackathon.

## Features

- Create an invoice record with a unique merchant-scoped external ID.
- Retrieve invoice state.
- Mark an open invoice settled by submitting a settlement reference.
- Cancel an open invoice.
- Restrict settlement and cancellation to the invoice's creating merchant.

Amounts are stored as integer micro-USD units (6 decimal places). The realm does not handle floating-point currency arithmetic.

## Important trust boundary

This realm does not transfer tokens, bridge QDay Aevum, or independently verify an external-chain transaction. A settlement reference is a merchant-submitted attestation. It is not cryptographic proof that a QDay Aevum payment occurred. The Gno realm and the EVM settlement contract remain separate systems.

## Development

Use Gno v1.8.1:

\`\`\`sh
gno fmt ./...
gno lint ./...
gno test ./...
\`\`\`

The package module path in gnomod.toml is a local development namespace. Before deployment, change it to gno.land/r/<G1_ADDRESS>/aevumpay, using the deployer's own Gno address.

See the hackathon deployment guide at ../../docs/GNOLAND_HACKATHON.md for Onyx testnet deployment and submission evidence requirements.

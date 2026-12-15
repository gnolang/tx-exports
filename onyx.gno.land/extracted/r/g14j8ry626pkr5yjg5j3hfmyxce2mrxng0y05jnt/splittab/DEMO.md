# Demo video script (~2 minutes)

Record after the Onyx testnet deploy: the realm board in a browser plus
terminal calls from three testnet keys (Fang the creator, Amy, Ben).
Upload unlisted to YouTube.

1. (0:00) Title: "SplitTab — a shared expense tab for groups, on Gno.land. Record who paid, split it equally, see who should pay whom."
2. (0:10) Problem: group trips and team lunches end with "who owes whom?" — the record scrolls away in a group chat and the math never quite adds up.
3. (0:25) Show the deployed realm page on Onyx testnet; point at the package path. Say the key line: "SplitTab is a record book only — it never holds or moves coins or money."
4. (0:40) CreateTab "Team Dinner", USD, nickname Fang, max 3 members — show tx success and the board with Fang as first member.
5. (0:55) Amy and Ben JoinTab from their own keys — board shows 3/3 members in join order.
6. (1:05) Fang AddExpense "Hotpot" 9000 (USD 90.00); Amy AddExpense "Taxi" 1000 (USD 10.00). Point at the taxi split: 3.34 / 3.33 / 3.33 — remainder cent to the first member, exact to the cent.
7. (1:20) Board balances: Fang +56.66, Amy −23.33, Ben −33.33. Settlement plan: "Ben pays Fang USD 33.33", "Amy pays Fang USD 23.33" — two payments settle three people.
8. (1:35) Fang CloseTab — the bill is frozen. Ben "pays" outside the realm (cash/bank/any coin), then Fang ConfirmReceipt from Ben 3333 — Ben hits zero, plan shrinks to one line. Amy settles the same way; board: "Everyone is settled up."
9. (1:50) Show the code briefly: integer cents, snapshot splits, greedy plan, creditor-only confirmation. Mention the included `gno test` suite.
10. (1:55) Roadmap: custom shares, subgroup splits, receipt links, web page with wallet calls.

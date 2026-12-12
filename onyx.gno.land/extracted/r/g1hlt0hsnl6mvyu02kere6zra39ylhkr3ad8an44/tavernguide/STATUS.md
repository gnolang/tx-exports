# Status — Tavern Guide (2026-12-11)

## Done
- Rules verified (RULES.md). No cost, no Vietnam exclusion found.
- Realm built: `tavernguide.gno` + `render.gno` + `tavernguide_test.gno`.
- Tests: 7/7 PASS (`gno test`, Gno v1.8.0), `gno lint` clean, `gno fmt` applied.
- Testnet keys created (disposable, Onyx only) in `.gnokey-home/`:
  - deployer `tavern` = g1hlt0hsnl6mvyu02kere6zra39ylhkr3ad8an44 (passphrase `tavern-testnet-pass`)
  - visitor `visitor` = g18n4y7jg5q8nwt7acy7tptjrftvywwppsqr5qm0 (passphrase `visitor-testnet-pass`)
  - Do NOT publish `.gnokey-home/` in the public repo.
- `deploy.sh` ready: simulate → addpkg → fund visitor → seed 3 entries + 3 ratings.
- README.md, SUBMISSION_DRAFT.md, VIDEO_SCRIPT.md written.

## Blocked on one browser step
The Onyx faucet (https://faucet.gno.land → ONYX-1) requires reCAPTCHA; the JSON-RPC drip endpoint rejects requests without a captcha token ("invalid captcha request"). A browser session must claim 100 GNOT for the deployer address above. One claim is enough (deploy + seeding costs a few GNOT).

## After faucet funding (Muse can run these)
1. `bash deploy.sh` in this folder → captures tx hashes in `deploy-tx.log`.
2. Verify Render at https://latest.testnets.gno.land/r/g1hlt0hsnl6mvyu02kere6zra39ylhkr3ad8an44/tavernguide
3. Push public GitHub repo (exclude `.gnokey-home/`), fill repo URL in SUBMISSION_DRAFT.md.
4. Record demo video per VIDEO_SCRIPT.md, upload, fill video URL.
5. User approves and submits on DoraHacks before 2026-12-18 08:00 Asia/Ho_Chi_Minh.

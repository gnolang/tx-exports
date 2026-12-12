# Hearthboard demo plan (captioned screen recording, no voice, no face)

Target length: 90 seconds. Format: 1280x720 MP4 plus an .srt subtitle file. Captions are burned into the frames and also shipped as subtitles. No on-camera footage, no voice, no music.

## Already built (from the real local run)
- `demo/hearthboard_demo.mp4` (87 s) and `demo/hearthboard_demo.srt`, produced by `python3 scripts/make_demo_video.py` from `e2e_output.txt` and the gnoweb screenshots in `demo/shots/`.
- The last slide shows the repo URL and the testnet realm path. Until those exist it shows placeholders. After Mohamed approves the repo and a testnet deploy, regenerate with:
  `REPO_URL=<url> REALM_PATH=gno.land/r/<g1>/hearthboard python3 scripts/make_demo_video.py`
- Better still for the final submission: re-run the same scenario against the real testnet (needs faucet funds and approval) and replace the terminal slides with that transcript. The script's `PKGPATH`, `RPC` and chain id variables are the only things to change.

## Storyboard (matches the video)
| # | Seconds | Screen | Caption |
|---|---|---|---|
| 1 | 6 | Title card | A bounty board where the realm itself holds the money until the work is accepted. |
| 2 | 8 | Problem and fix bullets | Escrow rules live in the realm, so neither side has to trust the other. |
| 3 | 11 | Terminal: Post with 5 GNOT, wrong callers refused, Approve pays | Post locks 5 GNOT. The poster cannot claim, a stranger cannot submit, the worker cannot approve. |
| 4 | 6 | gnoweb board | Tags, status, reward and deadline, newest first, paginated. |
| 5 | 5 | gnoweb tag filter | Filter by tag or status through plain links. No frontend needed. |
| 6 | 6 | gnoweb bounty page | Every bounty has a page with its full history and the next valid steps. |
| 7 | 8 | Terminal: Reject with reason, resubmit, approve | Reject with a reason: the worker fixes and resubmits, then the poster approves. |
| 8 | 9 | Terminal: cancel and deadline refund, double cancel refused | Refunds, and no double refund. |
| 9 | 9 | Terminal: dispute, frozen escrow, arbiter resolves | Disputes freeze the escrow. Only the named arbiter can rule, once. |
| 10 | 6 | gnoweb worker profile | Reputation lives on chain. |
| 11 | 8 | Terminal: `gno test -v` all PASS | Tests cover permissions, deadlines, disputes and an accounting invariant checked after every step. |
| 12 | 5 | Closing card with repo and realm path | Open source. Built for Gno.land. |

## If re-recording by hand instead
1. Run `./scripts/e2e_local.sh` in a terminal at 1280x720, font size 18 or larger.
2. Record the screen (any recorder, no microphone, no webcam). Hide notifications.
3. Add the captions above as text overlays or load `demo/hearthboard_demo.srt`.
4. Keep every cut on a command boundary so judges can read the output. Do not speed up the gnokey output below 1x for the three Post, Approve and Resolve steps.
5. Upload only after Mohamed approves the exact video and where it is hosted (the form needs a public link).

## Honesty notes for the submission
- The recording is of a local gnodev chain until a testnet deploy exists. Say so in the description. Judges need the testnet link and transaction references, which only exist after the approved deploy.

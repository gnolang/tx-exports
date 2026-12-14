# Flickerloop

A tavern wall of tiny films. Every frame is ASCII, every film lives on-chain, and the wall plays one frame per block, so refreshing this page moves the picture.

- **Solo loops**: `CreateLoop`, `AddFrame` (2 to 24 frames, up to 48x16 printable ASCII), `Publish`.
- **Jams**: `OpenJam` opens N empty frame slots; each address draws one with `DrawSlot`. Until the last slot is filled the page only shows the bottom edge of each frame, like a folded exquisite-corpse drawing.
- **Applause**: `Applaud`, one clap per address per loop, never for your own. See `:top`.
- **Mint**: `Mint` turns a published loop into a GRC721 token (symbol FLKR). The artists of every frame stay recorded on the loop.

Pages: `:anim/<id>`, `:anim/<id>/strip`, `:anim/<id>/frame/<n>`, `:jams`, `:top`, `:help`.

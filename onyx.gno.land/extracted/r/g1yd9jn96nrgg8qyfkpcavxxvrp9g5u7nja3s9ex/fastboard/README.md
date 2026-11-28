# fastboard

`slowboard` with every Assayer finding fixed, same public API, so the same
bench config (`demo/bench/slowboard.json`) measures both:

```bash
assayer audit demo/r/slowboard -config demo/bench/slowboard.json -out old
assayer audit demo/r/fastboard -config demo/bench/slowboard.json -out new
assayer diff old/report.json new/report.json
```

Posts live in an `avl.Tree`, likes are a field of the post, TopAuthor reads a
ranking index, Render is paginated with `pager`, inputs are capped with
`guard`, and SetTitle is owner-only with transferable ownership.

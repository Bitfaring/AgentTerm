---
name: plan
status: draft
---

# Parser plan

Cover **CSV** first, then JSON. See [the other file](other.md), [the risks](#risks)
and [the page](https://example.com).

| Case | Done |
|---|---|
| Empty line | yes |
| Quoted comma | no |

- [x] Read the code
- [ ] Write the tests

![The chart](shots/chart.png)

```swift
let fields = Parser.parse("a, b,, c")
```

> Dropped fields are the risky part.

## Risks

Column positions shift when an empty field is dropped.

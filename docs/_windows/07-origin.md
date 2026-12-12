---
label: origin
workspace: 2
width: third
tour:
  - keys: [K]
    do: workspace up
    text: Switch to the workspace above
  - keys: [J]
    do: workspace down
    travels: true
    text: And back down
go_on: Focus the next window
---

## A fork of dinky

scuttle is a fork of [dinky](https://github.com/mikker/Dinky) by Mikkel Malmberg. dinky has several layouts. scuttle keeps the scrolling one, with dinky's native Spaces workspaces and SIP-on approach, and removes the rest.

With one layout to support, the work goes into making scrolling fast. Animations are recorded, measured frame by frame and compared with the last release.

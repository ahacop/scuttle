---
label: width
workspace: 1
width: third
tour:
  - keys: [R]
    do: width preset
    times: 3
    text: "Press it three times for the full cycle: a half, two thirds, back to a third"
  - keys: ["="]
    do: width wider
    text: Wider by 50 points
  - keys: ["-"]
    do: width narrower
    text: Narrower by 50 points
  - keys: [F]
    do: width maximize
    times: 2
    text: Maximize, and again to restore
go_on: Focus the next window
---

## Width

There is one window per column, and each is as tall as the display. Width is the only size you change. The other windows keep theirs and move over.

{% include demo.html file="widths.webp" alt="A column steps through a third, a half and two thirds of the display" %}

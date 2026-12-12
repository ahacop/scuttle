---
label: move
workspace: 1
width: third
tour:
  - keys: [Shift, H]
    do: move left
    text: Move this window left
  - keys: [Shift, L]
    do: move right
    text: Move it right
  - keys: [drag]
    do: drag
    times: 2
    text: Or with the mouse, drag this window by its label past a neighbour, and back
go_on: Focus the next window
---

## Move

With Shift, the same keys move the window instead of the focus. It swaps places with its neighbour. Dragging a window onto another column does the same.

{% include demo.html file="open.webp" alt="A new window opens in its own column and the columns to its right move over" %}

A new window opens in its own column, to the right of the focused one.
{: .small}

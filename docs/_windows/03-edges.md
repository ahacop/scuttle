---
# Hidden for now: remove this line to show the window again.
published: false
label: edges
workspace: 1
width: third
go_on: Focus the next window. The first one parks on the left
---

## Off the edge

scuttle isn't a compositor. It moves windows through the Accessibility API, and macOS can't clip a window at the edge of the display. A window scrolled out of view is parked at the edge with a slice still showing.

No code is injected into the Dock, so System Integrity Protection stays on.

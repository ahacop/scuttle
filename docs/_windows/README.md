# The home page's windows

Each file here is one window on the home page, in the order of the file names. The text is Markdown.

Front matter:

| Key | |
|---|---|
| `label` | The name at the top of the window. |
| `workspace` | `1` or `2`: which strip the window starts on. |
| `width` | `third` or `half` of the display. |
| `tour` | Steps to try, each with `keys` (a list), `do` (the command) and `text`, and optionally `times`: how many presses it takes to be done, and `travels: true`: for a step that is run from another workspace (the way back after a workspace switch), so it shows in a floating window in the middle of the display until it is done. |
| `tour_title` | A heading for the tour box, in place of its small "Tour · try it" label. |
| `go_on` | The text of the prompt to focus the next window. It shows once the steps are done. Leave it out of the last window. |
| `go_on_again` | A second such prompt, shown when the window gets the focus again after the first has been used. |
| `note` | Small print under the tour steps. |
| `published` | `false` hides the window. |
| `moves` | `true` on the window that scrolling on from moves to the workspace below. |

Commands for `do`: `focus left`, `focus right`, `workspace up`, `workspace down`, `move left`, `move right`,
`send up`, `send down`, `width preset`, `width maximize`, `width wider`, `width narrower`, `overview`, and `drag`: not a key but a step done with the mouse, ticked once the window has been dragged past a neighbour, or with `times: 2` once it has been dragged there and back.

A demo is `{% include demo.html file="name.webp" alt="..." %}`, which shows `assets/demos/name.webp`, or a grey
box with its name until the file exists. Clicking a demo opens it over the page; `assets/demos/large/name.webp`, if
there is one, is what is shown there, so the page itself only loads the small ones.

A link back to the first window is `[text](#top){: data-go="first"}`: it focuses the first window of workspace 1, or
scrolls to the top on a phone.

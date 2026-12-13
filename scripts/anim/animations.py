#!/usr/bin/env python3
"""The animations the harness can record: each one's scenario, the analyzer that measures it and what run.sh needs
set for it. anim.sh, ab.sh, check.sh, history.sh and history.py all read this list, so a new animation is one entry
here and its scenario file.

One behaviour each, to record and compare only what a change touches, and three that take several at once (`glide`,
`more`, `slide-more`), which the release check and the history are recorded with.

Usage: animations.py                 the list
       animations.py shell <name>    what a script evals: `scenario`, `analyzer` and the exports run.sh reads.
                                     A path to a scenario file is taken as it is, measured by analyze.py
       animations.py names           the names, one a line
"""
import shlex
import sys
from pathlib import Path

here = Path(__file__).parent
SLIDE = dict(analyzer="slide.py", config=["animations.workspace-switch=slide"])
ANIMATIONS = {
    # One behaviour each.
    "presets": dict(scenario="scenario-presets.txt", about="switch-preset-column-width and maximize-column: one column resized, its neighbours pushed"),
    "retarget": dict(scenario="scenario-retarget.txt", about="a second width command 80 ms into the first's glide"),
    "resize": dict(scenario="scenario-resize.txt", about="resize width in steps of 50, three in a row as a key held, and balance-sizes"),
    "scroll": dict(scenario="scenario-scroll.txt", about="the strip scrolling as focus moves to a column out of view"),
    "swap": dict(scenario="scenario-swap.txt", about="move left and right: two columns changing places"),
    "open": dict(scenario="scenario-open.txt", about="a window opening and closing: neighbours making and filling room"),
    "float": dict(scenario="scenario-float.txt", about="layout floating and tiling: a column leaving the strip and coming back"),
    "scuttle-fullscreen": dict(scenario="scenario-scuttle-fullscreen.txt", about="scuttle's own fullscreen, on and off"),
    "drag": dict(scenario="scenario-drag.txt", about="the mouse: a window's edge dragged, and a window dragged onto another column"),
    "fullscreen": dict(scenario="scenario-fullscreen.txt", analyzer="switch.py", env=dict(FULLSCREEN="1"),
                       about="switching to and from a window in macOS's native full screen"),
    "slide": dict(scenario="scenario-slide.txt", **SLIDE, about="workspace-switch = 'slide' between workspace 4, empty, and 5"),
    "slide-windows": dict(scenario="scenario-slide.txt", **SLIDE, env=dict(OTHER="4"),
                          about="the same with windows on workspace 4 too"),
    # Several at once.
    "glide": dict(scenario="scenario.txt", about="presets, maximize, a retarget, a swap and a window opening, borders included"),
    "more": dict(scenario="scenario-more.txt", about="scroll, resize, balance, scuttle's fullscreen, floating, a window closing and the drags"),
    "slide-more": dict(scenario="scenario-slide-more.txt", **SLIDE, env=dict(OTHER="4"),
                       about="a workspace two away, prev and next, an interrupted slide, move-window-to-workspace --follow"),
}
ANALYZERS = {name: a.get("analyzer", "analyze.py") for name, a in ANIMATIONS.items()}


def find(name):
    """An animation by name, or a scenario file by path."""
    if name in ANIMATIONS:
        a = ANIMATIONS[name]
        return dict(name=name, scenario=str(here / a["scenario"]), analyzer=a.get("analyzer", "analyze.py"),
                    env=a.get("env", {}), config=a.get("config", []))
    if Path(name).is_file():
        return dict(name=Path(name).stem.removeprefix("scenario-"), scenario=str(Path(name).resolve()),
                    analyzer="analyze.py", env={}, config=[])
    sys.exit(f"unknown animation '{name}': {', '.join(ANIMATIONS)}, or a scenario file")


def shell(name):
    a = find(name)
    lines = ["unset FULLSCREEN OTHER", f"animation={shlex.quote(a['name'])}", f"scenario={shlex.quote(a['scenario'])}",
             f"analyzer={shlex.quote(a['analyzer'])}", f"animation_config={shlex.quote(' '.join(a['config']))}",
             f"export ANIMATION={shlex.quote(a['name'])}"]
    lines += [f"export {k}={shlex.quote(v)}" for k, v in a["env"].items()]
    return "\n".join(lines)


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "shell":
        return print(shell(sys.argv[2]))
    if sys.argv[1:] == ["names"]:
        return print("\n".join(ANIMATIONS))
    for name, a in ANIMATIONS.items():
        print(f"{name:20}{a.get('analyzer', 'analyze.py'):12}{a['about']}")


if __name__ == "__main__":
    main()

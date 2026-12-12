// The home page behaves like scuttle. Each .strip is a workspace, and the workspaces are stacked top to bottom.
// The app's default bindings work without their modifier, since someone running scuttle has those keys taken before
// the browser sees them: H/L move the focus between columns, and the strip scrolls just enough to show the focused
// one; J/K switch workspaces; with Shift they move the focused column instead, to the side or to the workspace below
// or above, following it. R, F, = and - change its width. The arrows work as H J K L do, and so does all of it with
// Alt held, as in the app.
// O opens the overview, drawn as the app's is: each workspace at 0.42 of its size, one row each, to pick a window
// from.
// Each window ends with prompts (data-do) naming a command to try: a click runs it, and a prompt is marked as done
// once its command has been run from its window. The column marked data-moves is moved to the workspace below when
// the wheel goes on from it.
// The wheel walks the windows in reading order: along workspace 1, down, then along workspace 2.
// Below 760px the columns are stacked in one page and none of this applies.
(function () {
  var display = document.getElementById("display");
  var workspaces = document.getElementById("workspaces");
  var strips = Array.prototype.slice.call(workspaces.querySelectorAll(".strip"));
  var spaceButtons = Array.prototype.slice.call(document.querySelectorAll(".spaces [data-workspace]"));
  // scuttle's default preset-column-widths, which R steps through.
  var presets = [0.33333, 0.5, 0.66667];
  var mover = workspaces.querySelector("[data-moves]");
  var stacked = window.matchMedia("(max-width: 760px)");
  var reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)");

  var workspace = 0;
  var focused = strips.map(function () { return 0; });
  var moved = false;
  var overview = null;

  function columns(w) {
    return Array.prototype.slice.call(strips[w].querySelectorAll(".column"));
  }

  // The room a column keeps from each edge of the display: a gap, and where there is a column beyond it on that
  // side, also the gutter that one's slice shows in. So the first column is flush left and the last flush right.
  function room(column) {
    var strip = column.parentElement;
    var gap = parseFloat(getComputedStyle(strip).paddingLeft) || 0;
    var peek = parseFloat(getComputedStyle(strip).getPropertyValue("--peek")) || 0;
    return {
      left: gap + (column.previousElementSibling ? peek : 0),
      right: gap + (column.nextElementSibling ? peek : 0)
    };
  }

  function gapOf(strip) {
    return parseFloat(getComputedStyle(strip).paddingLeft) || 0;
  }

  // Where a column starts along its strip. offsetLeft is where a parked column is stuck, not its place, so the
  // place is summed up.
  function place(column) {
    var strip = column.parentElement;
    var gap = gapOf(strip);
    var start = gap;
    for (var c = strip.firstElementChild; c && c !== column; c = c.nextElementSibling) start += c.offsetWidth + gap;
    return start;
  }

  // Where a column's strip has to be scrolled to show the whole column, moving it as little as possible, or null
  // if it shows already.
  function target(column) {
    var strip = column.parentElement;
    var keep = room(column);
    var start = place(column);
    var left = start - keep.left;
    var right = start + column.offsetWidth + keep.right;
    if (right - left >= strip.clientWidth || left < strip.scrollLeft) return left;
    if (right > strip.scrollLeft + strip.clientWidth) return right - strip.clientWidth;
    return null;
  }

  // Scrolls a column's strip just enough to show the whole column. Not scrollIntoView, which would also scroll the
  // display to a workspace that is out of view.
  function reveal(column) {
    var to = target(column);
    if (to !== null) {
      column.parentElement.scrollTo({ left: to, behavior: reduceMotion.matches ? "auto" : "smooth" });
    }
  }

  function render() {
    strips.forEach(function (strip, w) {
      strip.inert = !stacked.matches && !overview && w !== workspace;
      columns(w).forEach(function (column, i) {
        column.classList.toggle("focused", w === workspace && i === focused[w]);
      });
    });
    workspaces.style.setProperty("--workspace", workspace);
    pending();
    spaceButtons.forEach(function (button) {
      button.setAttribute("aria-pressed", String(Number(button.dataset.workspace) === workspace));
    });
  }

  function focus(index, scroll) {
    var all = columns(workspace);
    if (!all.length) return render();
    focused[workspace] = Math.max(0, Math.min(all.length - 1, index));
    render();
    if (scroll) reveal(all[focused[workspace]]);
  }

  function show(w) {
    workspace = Math.max(0, Math.min(strips.length - 1, w));
    focus(focused[workspace], false);
  }

  // Moves a column to another workspace and follows it there. It goes to the start of a workspace below and the end
  // of one above, so that it is still next to the columns it was read between.
  function move(column, to) {
    moved = true;
    var from = strips.indexOf(column.parentElement);
    glide(function () {
      if (to > from) strips[to].insertBefore(column, strips[to].firstChild);
      else strips[to].appendChild(column);
    });
    focused[from] = Math.max(0, Math.min(focused[from], columns(from).length - 1));
    focused[to] = columns(to).indexOf(column);
    workspace = to;
    render();
    reveal(column);
  }

  // Runs a change to the strips and glides every column that it moved sideways within its strip to its new place,
  // over the app's 200 ms.
  function glide(change) {
    var before = [];
    strips.forEach(function (strip, w) {
      columns(w).forEach(function (c) { before.push([c, strip, c.getBoundingClientRect().left]); });
    });
    change();
    if (reduceMotion.matches) return;
    before.forEach(function (was) {
      var c = was[0];
      if (c.parentElement !== was[1] || !c.animate) return;
      var dx = was[2] - c.getBoundingClientRect().left;
      if (Math.abs(dx) < 1) return;
      c.animate([{ transform: "translateX(" + dx + "px)" }, { transform: "none" }],
        { duration: 200, easing: "cubic-bezier(0.3, 0, 0.2, 1)" });
    });
  }

  // Keeps a column in view while its width glides, then shows it as reveal does.
  var resizing = null;
  function follow(column) {
    if (reduceMotion.matches) return reveal(column);
    var strip = column.parentElement;
    var until = performance.now() + 230;
    clearTimeout(resizing);
    strips.forEach(function (st) { st.classList.add("resizing"); });
    resizing = setTimeout(function () {
      strips.forEach(function (st) { st.classList.remove("resizing"); });
    }, 230);
    (function frame() {
      var to = target(column);
      if (to !== null) strip.scrollLeft = to;
      if (performance.now() < until && column.parentElement === strip) requestAnimationFrame(frame);
    })();
  }

  // Swaps the focused column with the one next to it. Both glide to their new places, as in the app.
  function shift(by) {
    var all = columns(workspace);
    var i = focused[workspace];
    var column = all[i];
    var other = all[i + by];
    if (!column || !other) return;
    glide(function () {
      if (by > 0) other.after(column);
      else other.before(column);
      focused[workspace] = i + by;
      render();
    });
    reveal(column);
  }

  // Moves the focused column to the workspace below or above. There is no wrapping.
  function send(by) {
    var column = columns(workspace)[focused[workspace]];
    var to = workspace + by;
    if (column && to >= 0 && to < strips.length) move(column, to);
  }

  // Width, as the app's commands change it. Sizes glide, as they do in the app with resize = 'glide'.
  function share(column) {
    return parseFloat(getComputedStyle(column).getPropertyValue("--share")) || 0.5;
  }

  function setWidth(column, value, extra) {
    column.style.setProperty("--share", value);
    column.style.setProperty("--extra", (extra || 0) + "px");
    follow(column);
  }

  function width(command) {
    var column = columns(workspace)[focused[workspace]];
    if (!column) return;
    var now = share(column);
    if (command === "preset") {
      var wider = presets.filter(function (p) { return p > now + 0.001; });
      delete column.dataset.restore;
      setWidth(column, wider.length ? wider[0] : presets[0]);
    } else if (command === "maximize") {
      if (now >= 1) {
        setWidth(column, Number(column.dataset.restore) || 0.5);
        delete column.dataset.restore;
      } else {
        // As wide as the display less the room it keeps on each side, which a share of 1 is only at the strip's ends.
        var keep = room(column);
        var strip = strips[workspace];
        var gap = parseFloat(getComputedStyle(strip).paddingLeft) || 0;
        var peek = parseFloat(getComputedStyle(strip).getPropertyValue("--peek")) || 0;
        column.dataset.restore = now;
        setWidth(column, 1, 2 * gap + peek - keep.left - keep.right);
      }
    } else {
      var extra = (parseFloat(column.style.getPropertyValue("--extra")) || 0) + command;
      var least = 300 - column.offsetWidth;
      var kept = room(column);
      var most = display.clientWidth - kept.left - kept.right - column.offsetWidth;
      setWidth(column, now, extra - command + Math.max(least, Math.min(most, command)));
    }
  }

  workspaces.addEventListener("pointerdown", function (e) {
    var column = e.target.closest(".column");
    if (!column || stacked.matches || overview) return;
    focused[workspace] = columns(workspace).indexOf(column);
    render();
    reveal(column);
  });

  spaceButtons.forEach(function (button) {
    button.addEventListener("click", function () {
      closeOverview(false);
      show(Number(button.dataset.workspace));
    });
  });

  // The overview, laid out and drawn as the app's is (OverviewLayout.swift, Overview.swift): a dark panel that fades
  // in, each workspace a picture of the display at 0.42 of its size, one row each, the selected row in the middle
  // and the others fainter. A row's strip scrolls to show its selected window; columns out of its view show faint
  // beside it, with a count each side. It remembers what had the focus, to go back to if nothing is picked.
  var ZOOM = 0.42;
  var ROW_GAP = 28;
  var chrome = null;
  var fading = false;

  // The parts of the overview that aren't windows: each row's number and counts, the fades and the keys.
  function buildChrome() {
    chrome = document.createElement("div");
    chrome.className = "overview-chrome";
    chrome.setAttribute("aria-hidden", "true");
    strips.forEach(function (strip, i) {
      var row = document.createElement("div");
      row.className = "overview-row";
      row.innerHTML = '<span class="overview-number">' + (i + 1) + '</span>' +
        '<span class="overview-count left"></span><span class="overview-count right"></span>';
      chrome.appendChild(row);
    });
    var hints = document.createElement("p");
    hints.className = "overview-hints";
    hints.textContent = "\u2190 \u2192  window      \u2191 \u2193  workspace      \u23ce  go      esc  close";
    chrome.appendChild(hints);
    display.appendChild(chrome);
  }

  // Puts every row, strip and count where the selection has them.
  function layoutOverview(animated) {
    var w = display.clientWidth;
    var h = display.clientHeight;
    var vw = w * ZOOM;
    var vh = h * ZOOM;
    var vx = (w - vw) / 2;
    var column = columns(workspace)[focused[workspace]];
    if (column) {
      var gap = gapOf(strips[workspace]);
      var left = place(column) - gap;
      var right = place(column) + column.offsetWidth + gap;
      var shift = overview.shifts[workspace];
      if (left < shift || right - left > w) shift = left;
      else if (right > shift + w) shift = right - w;
      overview.shifts[workspace] = shift;
    }
    var scrolled = workspace * (vh + ROW_GAP) + vh / 2 - h / 2;
    display.style.setProperty("--view-width", w + "px");
    strips.forEach(function (strip, i) {
      var shift = overview.shifts[i];
      var y = i * (vh + ROW_GAP) - scrolled;
      var opacity = Math.max(0.25, 1 - Math.abs(i - workspace) * 0.65);
      if (!animated) strip.style.transition = "none";
      strip.style.setProperty("--shift", shift + "px");
      strip.style.transform = "translate(" + (vx - shift * ZOOM) + "px, " + y + "px) scale(" + ZOOM + ")";
      strip.style.opacity = opacity;
      strip.classList.toggle("selected", i === workspace && !column);
      var hidden = [0, 0];
      columns(i).forEach(function (c) {
        var start = place(c);
        if (start + c.offsetWidth <= shift + 2) hidden[0]++;
        else if (start >= shift + w - 2) hidden[1]++;
      });
      var row = chrome.children[i];
      if (!animated) row.style.transition = "none";
      row.style.left = vx + "px";
      row.style.top = y + "px";
      row.style.width = vw + "px";
      row.style.height = vh + "px";
      row.style.opacity = opacity;
      [".left", ".right"].forEach(function (side, n) {
        var count = row.querySelector(side);
        count.textContent = "+" + hidden[n];
        count.hidden = !hidden[n];
      });
      if (!animated) {
        strip.getBoundingClientRect();
        strip.style.transition = "";
        row.style.transition = "";
      }
    });
    render();
  }

  // Fades the display out, changes it, and fades it back in, as the app's panel fades over the screen.
  function fade(change, out, back) {
    if (reduceMotion.matches || !display.animate) return change();
    fading = true;
    display.animate([{ opacity: 1 }, { opacity: 0 }], { duration: out, fill: "forwards" }).onfinish = function () {
      change();
      this.cancel();
      display.animate([{ opacity: 0 }, { opacity: 1 }], { duration: back });
      fading = false;
    };
  }

  function openOverview() {
    if (fading) return;
    fade(function () {
      var scrolls = strips.map(function (strip) { return strip.scrollLeft; });
      overview = { workspace: workspace, focused: focused.slice(), scrolls: scrolls, shifts: scrolls.slice() };
      if (!chrome) buildChrome();
      display.classList.add("overview");
      layoutOverview(false);
    }, 70, 150);
  }

  // Closes the overview: at once on the window picked in it, or without one, fading back to where it was opened.
  function closeOverview(picked) {
    if (!overview || fading) return;
    function change() {
      if (!picked) {
        workspace = overview.workspace;
        focused = overview.focused;
      }
      var scrolls = picked ? overview.shifts : overview.scrolls;
      overview = null;
      display.classList.remove("overview");
      strips.forEach(function (strip, i) {
        strip.classList.remove("selected");
        strip.style.transition = "none";
        strip.style.transform = "";
        strip.style.opacity = "";
        strip.scrollLeft = scrolls[i];
      });
      workspaces.style.transition = "none";
      render();
      var column = columns(workspace)[focused[workspace]];
      var to = column ? target(column) : null;
      if (to !== null) column.parentElement.scrollLeft = to;
      workspaces.getBoundingClientRect();
      workspaces.style.transition = "";
      strips.forEach(function (strip) { strip.style.transition = ""; });
    }
    if (picked) change();
    else fade(change, 60, 120);
  }

  // Every command by name, as the keys, the bar's buttons and the prompts in the windows run them.
  var commands = {
    "focus left": function () { focus(focused[workspace] - 1, true); },
    "focus right": function () { focus(focused[workspace] + 1, true); },
    "workspace down": function () { show(workspace + 1); },
    "workspace up": function () { show(workspace - 1); },
    "move left": function () { shift(-1); },
    "move right": function () { shift(1); },
    "send down": function () { send(1); },
    "send up": function () { send(-1); },
    "width preset": function () { width("preset"); },
    "width maximize": function () { width("maximize"); },
    "width wider": function () { width(50); },
    "width narrower": function () { width(-50); },
    "overview": function () { if (overview) closeOverview(false); else openOverview(); }
  };

  // A window's box shows its prompt to go on (.next) once its other prompts are done, or from the start if it has
  // no others.
  function pending() {
    visit();
    Array.prototype.forEach.call(workspaces.querySelectorAll(".tries"), function (box) {
      box.classList.toggle("pending", !!box.querySelector(".try:not(.next):not(.done):not(.visiting)"));
      // A prompt marked .later is for a window the tour comes back to: it shows when its window next gets the focus
      // with every prompt before it done, and stays from then on.
      var waiting = false;
      var here = box.closest(".column").classList.contains("focused");
      Array.prototype.forEach.call(box.querySelectorAll(".try:not(.visiting)"), function (prompt) {
        if (prompt.classList.contains("later") && !prompt.dataset.shown) {
          if (here && !waiting) prompt.dataset.shown = "true";
          prompt.hidden = !prompt.dataset.shown;
        }
        if (!prompt.classList.contains("done")) waiting = true;
      });
    });
  }

  // A step marked data-travels is run from another workspace: it is the way back after a workspace switch, when its
  // own window is out of view. A copy of it (the visitor) shows in a small floating window in the middle of the
  // display until the step is done or its own window has the focus again.
  var visitor = null;
  var floater = document.createElement("div");
  floater.className = "floater";
  floater.hidden = true;
  floater.innerHTML = '<p class="label">tour</p>';
  display.appendChild(floater);

  function visit() {
    if (!visitor) return;
    var column = columns(workspace)[focused[workspace]];
    if (visitor.step.classList.contains("done") || column === visitor.step.closest(".column") || stacked.matches) {
      visitor.copy.remove();
      floater.hidden = true;
      visitor = null;
      return;
    }
    if (floater.hidden) {
      floater.appendChild(visitor.copy);
      floater.hidden = false;
    }
  }

  floater.addEventListener("click", function (e) {
    var prompt = e.target.closest("[data-do]");
    if (prompt) run(prompt.dataset.do);
  });

  // After a workspace switch away from a window: its next step, if that one travels, comes along.
  function bring(from) {
    if (visitor || !from) return;
    var step = from.querySelector(".tries .try:not(.next):not(.done)");
    if (!step || !step.hasAttribute("data-travels")) return;
    var copy = step.cloneNode(true);
    copy.classList.add("visiting");
    visitor = { step: step, copy: copy };
  }

  // Runs a command. A prompt for it in the window that had the focus is marked as done, and if that prompt is a
  // visitor, so is the step it is a copy of.
  function run(name) {
    if (overview && name !== "overview") return;
    var from = columns(workspace)[focused[workspace]];
    // The prompt is marked before the command runs: a visitor is gone once the command takes the focus home.
    [from].forEach(function (column) {
      if (!column) return;
      // The first prompt for it that is showing and not done yet: a window can ask for the same command twice.
      var prompts = Array.prototype.filter.call(column.querySelectorAll("[data-do]"), function (prompt) {
        return prompt.dataset.do === name && !prompt.classList.contains("done") && prompt.offsetParent;
      });
      // The visitor is not in a window, and comes first.
      if (visitor && visitor.copy.dataset.do === name) prompts.unshift(visitor.copy);
      // A prompt can ask for its command several times (data-times) before it is done.
      var prompt = prompts[0];
      if (!prompt) return;
      var count = (Number(prompt.dataset.count) || 0) + 1;
      prompt.dataset.count = count;
      if (count >= (Number(prompt.dataset.times) || 1)) prompt.classList.add("done");
      if (visitor && prompt === visitor.copy) {
        visitor.step.dataset.count = count;
        visitor.step.classList.toggle("done", prompt.classList.contains("done"));
      }
    });
    commands[name]();
    var to = name.indexOf("workspace ") === 0 ? columns(workspace)[focused[workspace]] : null;
    if (to && to !== from) bring(from);
    pending();
  }
  pending();

  // A prompt is also a button that runs its command, for a reader without a keyboard to hand. Its window has the
  // focus by then, from the pointerdown.
  workspaces.addEventListener("click", function (e) {
    var prompt = e.target.closest("[data-do]");
    if (prompt && !stacked.matches && commands[prompt.dataset.do]) run(prompt.dataset.do);
  });

  // A link marked data-go="first" goes back to the first window of the first workspace. Where the columns are stacked
  // in one page it is left to the browser, which scrolls to the top.
  workspaces.addEventListener("click", function (e) {
    if (!e.target.closest('[data-go="first"]') || stacked.matches) return;
    e.preventDefault();
    workspace = 0;
    focus(0, true);
  });

  // The app's bindings have a modifier, Alt by default, which is the Option key. It is optional here, since a running scuttle takes those
  // keys before the browser sees them. Each prompt shows it, and it lights up while it is held.
  Array.prototype.forEach.call(workspaces.querySelectorAll(".try"), function (prompt) {
    if (prompt.dataset.do === "drag") return;
    var mod = document.createElement("kbd");
    mod.className = "mod";
    mod.textContent = "\u2325";
    mod.title = "Option (Alt in the config). Not needed here";
    mod.setAttribute("aria-label", "Option");
    prompt.insertBefore(mod, prompt.firstChild);
  });
  function held(e) { document.documentElement.classList.toggle("mod-held", !!e.altKey); }
  document.addEventListener("keydown", held);
  document.addEventListener("keyup", held);
  window.addEventListener("blur", function () { document.documentElement.classList.remove("mod-held"); });

  // Keys are read by position (e.code), since Alt with a letter types another character on a Mac. Alt is allowed
  // and not needed.
  var keys = {
    KeyH: "left", ArrowLeft: "left", KeyL: "right", ArrowRight: "right",
    KeyJ: "down", ArrowDown: "down", KeyK: "up", ArrowUp: "up"
  };
  var widths = { KeyR: "preset", KeyF: "maximize", Equal: "wider", Minus: "narrower" };
  // In the overview the same keys move between windows and rows, Return or space picks one, and Esc or O closes.
  // Up and down go to the window nearest across, as the rows are scrolled now.
  function overviewKey(e) {
    var to = keys[e.code];
    if (e.code === "Enter" || e.code === "Space") closeOverview(true);
    else if (e.code === "Escape" || e.code === "KeyO") closeOverview(false);
    else if (to === "up" || to === "down") {
      var next = workspace + (to === "down" ? 1 : -1);
      if (next >= 0 && next < strips.length) {
        var here = columns(workspace)[focused[workspace]];
        var x = here ? place(here) + here.offsetWidth / 2 - overview.shifts[workspace] : display.clientWidth / 2;
        var nearest = Infinity;
        columns(next).forEach(function (c, i) {
          var away = Math.abs(place(c) + c.offsetWidth / 2 - overview.shifts[next] - x);
          if (away < nearest - 0.5) { nearest = away; focused[next] = i; }
        });
        workspace = next;
        layoutOverview(true);
      }
    } else if (to) {
      var last = columns(workspace).length - 1;
      focused[workspace] = Math.max(0, Math.min(last, focused[workspace] + (to === "right" ? 1 : -1)));
      layoutOverview(true);
    } else return;
    e.preventDefault();
  }

  // A click in the overview picks the window under it, and one outside the windows closes it.
  display.addEventListener("click", function (e) {
    if (!overview) return;
    e.preventDefault();
    e.stopPropagation();
    var column = e.target.closest && e.target.closest(".column");
    var strip = e.target.closest && e.target.closest(".strip");
    if (strip) workspace = strips.indexOf(strip);
    if (column) focused[workspace] = columns(workspace).indexOf(column);
    closeOverview(!!strip);
  }, true);

  // The list of keys: ? or the bar's button opens it, and the dialog closes itself on Esc.
  // A click on a demo shows it as large as the window allows, over the page. A click anywhere or Escape closes it.
  var opening = null;
  var lightbox = document.createElement("dialog");
  lightbox.className = "lightbox";
  lightbox.innerHTML = "<img alt=''>";
  document.body.appendChild(lightbox);
  workspaces.addEventListener("click", function (e) {
    var demo = e.target.closest("img.demo");
    if (!demo) return;
    var picture = lightbox.firstChild;
    picture.src = demo.currentSrc || demo.src;
    picture.alt = demo.alt;
    lightbox.showModal();
    // The page's own picture is shown at once, and its larger version (data-large) in its place once that has loaded.
    var large = demo.dataset.large;
    if (!large) return;
    var loading = new Image();
    opening = loading;
    loading.onload = function () {
      if (opening === loading && lightbox.open) picture.src = large;
    };
    loading.src = large;
  });
  lightbox.addEventListener("click", function () {
    opening = null;
    lightbox.close();
  });

  var help = document.getElementById("help");
  var helpButton = document.getElementById("help-button");
  function toggleHelp() {
    if (!help || !help.showModal) return;
    if (help.open) help.close();
    else help.showModal();
  }
  if (helpButton) helpButton.addEventListener("click", toggleHelp);
  if (help) help.addEventListener("click", function (e) { if (e.target === help) help.close(); });

  document.addEventListener("keydown", function (e) {
    if (e.ctrlKey || e.metaKey || stacked.matches || lightbox.open) return;
    if (e.key === "?") {
      toggleHelp();
      return e.preventDefault();
    }
    if (help && help.open) return;
    if (fading) return e.preventDefault();
    if (overview) return overviewKey(e);
    if (e.code === "KeyO" && !e.shiftKey) {
      run("overview");
      return e.preventDefault();
    }
    var to = keys[e.code];
    var sideways = to === "left" || to === "right";
    if (to && e.shiftKey) run((sideways ? "move " : "send ") + to);
    else if (to) run((sideways ? "focus " : "workspace ") + to);
    else if (!e.shiftKey && widths[e.code]) run("width " + widths[e.code]);
    else return;
    e.preventDefault();
  });

  // Dragging a window with the mouse moves it along its strip: it follows the pointer, swaps places with a neighbour
  // once it is over that one's middle, and glides into its place when let go. Near an edge of the display the
  // strip scrolls. A drag starts on a window's label, heading, picture or empty space, not on its text or links.
  var drag = null;
  var noDrag = "a, button, pre, p:not(.label), dd, dt, li, input";

  function dragFrame() {
    if (!drag) return;
    var column = drag.column;
    var strip = column.parentElement;
    var box = display.getBoundingClientRect();
    if (drag.x > box.right - 60) strip.scrollLeft += 18;
    else if (drag.x < box.left + 60) strip.scrollLeft -= 18;
    // Where the pointer has it, against where the strip has it now.
    column.style.transform = "none";
    var rect = column.getBoundingClientRect();
    var left = drag.x - drag.grab;
    var middle = left + rect.width / 2;
    var next = column.nextElementSibling;
    var previous = column.previousElementSibling;
    var other = null;
    if (next) {
      var n = next.getBoundingClientRect();
      if (middle > n.left + n.width / 2) other = next;
    }
    if (!other && previous) {
      var p = previous.getBoundingClientRect();
      if (middle < p.left + p.width / 2) other = previous;
    }
    if (other) {
      var before = other.getBoundingClientRect().left;
      if (other === next) other.after(column);
      else other.before(column);
      focused[workspace] = columns(workspace).indexOf(column);
      render();
      var dx = before - other.getBoundingClientRect().left;
      if (!reduceMotion.matches && other.animate && Math.abs(dx) > 1) {
        other.animate([{ transform: "translateX(" + dx + "px)" }, { transform: "none" }],
          { duration: 200, easing: "cubic-bezier(0.3, 0, 0.2, 1)" });
      }
      rect = column.getBoundingClientRect();
    }
    column.style.transform = "translateX(" + (left - rect.left) + "px)";
    drag.frame = requestAnimationFrame(dragFrame);
  }

  workspaces.addEventListener("pointerdown", function (e) {
    var column = e.target.closest(".column");
    if (!column || stacked.matches || overview || e.button !== 0 || e.pointerType === "touch") return;
    if (e.target.closest(noDrag)) return;
    drag = { column: column, pending: true, startX: e.clientX, x: e.clientX, grab: e.clientX - column.getBoundingClientRect().left,
      index: Array.prototype.indexOf.call(column.parentElement.children, column) };
  });

  document.addEventListener("pointermove", function (e) {
    if (!drag) return;
    drag.x = e.clientX;
    if (!drag.pending || Math.abs(e.clientX - drag.startX) < 6) return;
    drag.pending = false;
    drag.column.classList.add("dragging");
    document.documentElement.classList.add("drag-in-progress");
    dragFrame();
  });

  function drop() {
    if (!drag) return;
    var column = drag.column;
    var dragged = !drag.pending;
    var index = drag.index;
    cancelAnimationFrame(drag.frame);
    drag = null;
    if (!dragged) return;
    // A window's prompt to drag it counts each drag that moved it, and is done after as many as it asks for
    // (data-times): there and back leaves the windows in the order the tour goes through them.
    var prompt = column.querySelector('.try[data-do="drag"]:not(.done)');
    if (prompt && prompt.offsetParent && Array.prototype.indexOf.call(column.parentElement.children, column) !== index) {
      var count = (Number(prompt.dataset.count) || 0) + 1;
      prompt.dataset.count = count;
      if (count >= (Number(prompt.dataset.times) || 1)) prompt.classList.add("done");
      pending();
    }
    var from = column.getBoundingClientRect().left;
    column.style.transform = "";
    column.classList.remove("dragging");
    document.documentElement.classList.remove("drag-in-progress");
    var dx = from - column.getBoundingClientRect().left;
    if (!reduceMotion.matches && column.animate && Math.abs(dx) > 1) {
      column.animate([{ transform: "translateX(" + dx + "px)" }, { transform: "none" }],
        { duration: 200, easing: "cubic-bezier(0.3, 0, 0.2, 1)" });
    }
    reveal(column);
    // The click that ends a drag isn't a click on what was under it. There may be none, so the wait for it ends.
    function swallow(e) { e.stopPropagation(); e.preventDefault(); }
    window.addEventListener("click", swallow, { capture: true, once: true });
    setTimeout(function () { window.removeEventListener("click", swallow, { capture: true }); }, 80);
  }
  document.addEventListener("pointerup", drop);
  document.addEventListener("pointercancel", drop);
  workspaces.addEventListener("dragstart", function (e) { e.preventDefault(); });

  // One step of the wheel: the next or previous window in reading order, across workspaces. Going on from the column
  // that moves, before it has, moves it at once.
  function step(by) {
    var all = columns(workspace);
    var next = focused[workspace] + by;
    if (by > 0 && !moved && all[focused[workspace]] === mover) return move(mover, 1);
    if (next >= 0 && next < all.length) return focus(next, true);
    var w = workspace + by;
    if (w < 0 || w >= strips.length || !columns(w).length) return;
    workspace = w;
    focus(by > 0 ? 0 : columns(w).length - 1, true);
  }

  // Whether a wheel event would scroll a column's own text, which comes before stepping on.
  function scrollsText(target, dy) {
    var column = target.closest && target.closest(".column");
    if (!column) return false;
    var room = column.scrollHeight - column.clientHeight;
    return dy > 0 ? column.scrollTop < room - 1 : column.scrollTop > 0;
  }

  // A vertical wheel or trackpad scroll steps once per gesture: the distance adds up to a step, and what is left of
  // the gesture, its momentum included, is dropped until it pauses. Sideways scrolling is left to the strip.
  var travelled = 0;
  var lastWheel = 0;
  var spent = false;
  display.addEventListener("wheel", function (e) {
    // The wheel works on a page that doesn't have the keyboard, and the keys come next.
    if (!document.hasFocus()) window.focus();
    if (overview) return e.preventDefault();
    if (stacked.matches || e.ctrlKey || Math.abs(e.deltaX) > Math.abs(e.deltaY)) return;
    if (scrollsText(e.target, e.deltaY)) return;
    e.preventDefault();
    var dy = e.deltaMode === 1 ? e.deltaY * 32 : e.deltaY;
    if (e.timeStamp - lastWheel > 160) { travelled = 0; spent = false; }
    lastWheel = e.timeStamp;
    if (spent) return;
    travelled += dy;
    if (Math.abs(travelled) < 48) return;
    spent = true;
    step(travelled > 0 ? 1 : -1);
  }, { passive: false });

  // The display never scrolls itself: workspaces are shown by moving them, and only strips scroll.
  display.addEventListener("scroll", function () { display.scrollTop = 0; display.scrollLeft = 0; });
  stacked.addEventListener("change", function () { closeOverview(false); render(); });
  window.addEventListener("resize", function () { closeOverview(false); });
  render();
})();

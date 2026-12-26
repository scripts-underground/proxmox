function setCollapsed(section, collapsed) {
  section.classList.toggle("collapsed", collapsed);
  const button = section.querySelector(".collapse-btn");
  if (button) button.innerHTML = collapsed ? "&#x25B6;" : "&#x25BC;";
}

function handleCollapseClick(event) {
  const section = event.target.closest(".src-section");
  if (!section) return;
  const collapsed = section.classList.contains("collapsed");
  if (event.target.closest(".collapse-btn")) setCollapsed(section, !collapsed);
  else if (collapsed && event.target.closest(".src-line.first-line")) setCollapsed(section, false);
}

function markWrappedLines(pre) {
  pre.querySelectorAll(".src-line").forEach((line) => {
    const number = line.querySelector(".line-no");
    const code = line.querySelector("pre");
    if (number && code && code.offsetHeight > number.offsetHeight * 1.3) line.classList.add("wrapped");
  });
}

function scrollToHook(pre, hook) {
  const section = pre.querySelector(".src-section.hook-" + hook);
  if (!section) return;
  if (section.classList.contains("collapsed")) setCollapsed(section, false);
  const line = section.querySelector(".src-line");
  const before = pre.scrollTop;
  pre.scrollTop = section.offsetTop - pre.offsetTop - (line ? line.offsetHeight : 20);
  if (pre.scrollTop !== before) return;
  // Already there: flash the section so the click visibly did something.
  section.classList.remove("hook-flash");
  void section.offsetWidth;
  section.classList.add("hook-flash");
  setTimeout(() => section.classList.remove("hook-flash"), 1500);
}

// Keeps what an open viewer shows in step with the state of its source: opening
// it early, a failure and a retry all end up on screen without reopening it.
function createSourceViewer({ wrapper, pre, toggle, render, nextFrame = (run) => requestAnimationFrame(run) }) {
  let shown = null;
  let pendingHook = null;
  const loader = createLoader(show);
  const isOpen = () => !wrapper.classList.contains("closed");

  function show() {
    if (!isOpen()) return;
    const state = loader.state;
    if (state !== shown) {
      shown = state;
      if (state.status === "ready") showSource(state.value);
      else if (state.status === "failed") showError(state.error);
      else pre.textContent = "Loading source...";
    }
    if (state.status === "ready") nextFrame(visitPendingHook);
  }

  function showSource(ast) {
    try {
      const { html, linePad } = render(ast);
      pre.innerHTML = html;
      pre.style.setProperty("--line-pad", linePad);
      nextFrame(() => markWrappedLines(pre));
    } catch (error) {
      showError(error);
    }
  }

  function showError(error) {
    showLoadError(pre, "Could not show the source: " + error.message, loader.retry);
  }

  function visitPendingHook() {
    if (pendingHook) scrollToHook(pre, pendingHook);
    pendingHook = null;
  }

  function setOpen(open) {
    wrapper.classList.toggle("closed", !open);
    toggle.textContent = open ? "Close source" : "Open source";
    if (!open) pendingHook = null;
    show();
  }

  function openHook(hook) {
    pendingHook = hook;
    setOpen(true);
  }

  pre.addEventListener("click", handleCollapseClick);
  toggle.addEventListener("click", () => setOpen(!isOpen()));
  wrapper.addEventListener("click", (event) => {
    if (isOpen() || event.target.closest("button, a, .flag-pill, .hook-pill")) return;
    setOpen(true);
  });

  return {
    load: loader.open,
    openHook,
    setOpen,
    source: () => (loader.state.status === "ready" ? loader.state.value.source : ""),
  };
}

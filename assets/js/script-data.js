async function fetchJSON(url) {
  const response = await fetch(url);
  if (!response.ok) throw new Error("HTTP " + response.status);
  return response.json();
}

// The same slug can exist in several collections, so both parts must match.
function findScript(catalogue, type, slug) {
  const entry = catalogue.scripts.find((script) => script.type === type && script.slug === slug);
  if (!entry) throw new Error(type + "/" + slug + " is not in the catalogue");
  return entry;
}

function checkSource(ast, type, slug) {
  if (!ast || ast.type !== type || ast.slug !== slug || typeof ast.source !== "string") {
    throw new Error("the answer is not the source of " + type + "/" + slug);
  }
  return ast;
}

// Runs one load at a time and reports its state. Only the latest request may
// change the state, so an answer that arrives late is dropped.
function createLoader(onChange) {
  let latest = 0;
  let load = null;
  const loader = { state: { status: "idle" }, open, retry };

  function open(nextLoad) {
    load = nextLoad;
    return retry();
  }

  function retry() {
    const request = ++latest;
    const settle = (state) => {
      if (request !== latest) return;
      loader.state = state;
      onChange(state);
    };
    settle({ status: "loading" });
    return load().then((value) => settle({ status: "ready", value }), (error) => settle({ status: "failed", error }));
  }

  return loader;
}

// Replaces the container's content with the reason and a way to try again.
function showLoadError(container, message, retry) {
  container.textContent = message + " ";
  const button = container.ownerDocument.createElement("button");
  button.type = "button";
  button.className = "source-copy-btn";
  button.textContent = "Retry";
  button.addEventListener("click", retry);
  container.append(button);
}

const HOOK_LABELS = {
  install_script: "install", update_script: "update", uninstall_script: "uninstall",
  pre_build_script: "pre-build", post_build_script: "post-build", post_install_script: "post-install",
  header_info: "header",
};

const SECTION_STYLES = {
  "global": { cls: "global-section", label: "global", labelCls: "src-label global-label" },
  "bootstrap": { cls: "bootstrap-section", label: "bootstrap", labelCls: "src-label bootstrap-label" },
  "repo-base": { cls: "repo-base-section", label: "REPO_BASE", labelCls: "src-label repo-base-label" },
};

function sectionStyle(type) {
  if (SECTION_STYLES[type]) return SECTION_STYLES[type];
  if (HOOK_LABELS[type]) return { cls: "hook-section hook-" + type, label: HOOK_LABELS[type], labelCls: "src-label hook-" + type };
  return { cls: type.startsWith("fn-") ? "fn-section" : "other-section", label: "", labelCls: "" };
}

// AST columns count UTF-8 bytes, JavaScript strings index UTF-16 units. Both
// columns are 1-based. A column inside a character maps to its start.
function utf16Column(line, byteColumn) {
  let bytes = 1;
  let units = 1;
  for (const char of line) {
    const code = char.codePointAt(0);
    bytes += code < 0x80 ? 1 : code < 0x800 ? 2 : code < 0x10000 ? 3 : 4;
    if (bytes > byteColumn) break;
    units += char.length;
  }
  return units;
}

function escapeHTML(text) {
  return String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

// The parts of all tokens that lie on one line, outermost first.
function gatherLineSpans(tokens, ln, sourceLines) {
  const line = sourceLines[ln - 1] || "";
  const spans = [];
  for (const tok of tokens) {
    if (tok.start_line > ln || tok.end_line < ln) continue;
    spans.push({
      kind: tok.kind,
      startCol: tok.start_line === ln ? utf16Column(line, tok.start_col) : 1,
      endCol: tok.end_line === ln ? utf16Column(line, tok.end_col) : line.length + 1,
      expand: tok.expand,
    });
  }
  return spans.sort((a, b) => a.startCol - b.startCol || b.endCol - a.endCol);
}

function renderLine(raw, spans, ln) {
  let out = "";
  let pos = 1;
  const stack = [];
  let si = 0;
  while (si < spans.length || stack.length > 0) {
    const parent = stack[stack.length - 1];
    if (si < spans.length && (!parent || spans[si].startCol < parent.endCol)) {
      const sp = spans[si++];
      if (parent && sp.endCol > parent.endCol) {
        console.warn("[ast-render] line " + ln + ": child span extends past parent: "
          + "child kind=" + sp.kind + " child span=(" + sp.startCol + "," + sp.endCol + ")"
          + " parent kind=" + parent.kind + " parent span=(" + parent.startCol + "," + parent.endCol + ")");
      }
      if (pos < sp.startCol) out += escapeHTML(raw.substring(pos - 1, sp.startCol - 1));
      out += '<span class="tok-' + (sp.kind || "unknown") + (sp.expand ? " expand" : "") + '">';
      stack.push(sp);
      pos = sp.startCol;
    } else {
      const sp = stack.pop();
      if (sp.endCol < pos) {
        console.warn("[ast-render] line " + ln + ": pos regression on close:"
          + " kind=" + sp.kind + " span=(" + sp.startCol + "," + sp.endCol + ") pos=" + pos
          + " - overlapping-but-not-nested AST tokens");
      }
      if (pos < sp.endCol) out += escapeHTML(raw.substring(pos - 1, sp.endCol - 1));
      out += "</span>";
      pos = sp.endCol;
    }
  }
  if (pos <= raw.length) out += escapeHTML(raw.substring(pos - 1));
  return out;
}

// What each source line belongs to. Later rules win, except that global code
// never relabels a function.
function lineKinds(ast, totalLines) {
  const kinds = new Array(totalLines).fill("");
  const mark = (index, kind) => { if (index >= 0 && index < totalLines) kinds[index] = kind; };
  for (const fn of ast.functions || []) {
    for (let i = fn.start_line - 1; i < fn.end_line; i++) mark(i, HOOK_LABELS[fn.name] ? fn.name : "fn-" + fn.name);
  }
  for (const range of ast.global_ranges || []) {
    for (let i = range.start_line - 1; i <= range.end_line; i++) if (!kinds[i]) mark(i, "global");
  }
  if (ast.bootstrap_line > 0) mark(ast.bootstrap_line - 1, "bootstrap");
  for (const assign of ast.assigns || []) {
    if (assign.is_repo_base && assign.line) mark(assign.line - 1, "repo-base");
  }
  return kinds.map((kind) => kind || "other");
}

function groupSections(kinds) {
  const sections = [];
  kinds.forEach((type, index) => {
    const last = sections[sections.length - 1];
    if (last && last.type === type) last.size++;
    else sections.push({ type, first: index + 1, size: 1 });
  });
  return sections;
}

function markedLines(ranges) {
  const marked = new Set();
  for (const range of ranges) for (let ln = range.start_line; ln <= range.end_line; ln++) marked.add(ln);
  return marked;
}

function renderSource(ast) {
  const totalLines = ast.source.split("\n").length;
  const external = markedLines(ast.external_spans || []);
  const bodies = markedLines((ast.heredocs || []).filter((hd) => hd.body && !hd.code).map((hd) => hd.body));

  const html = groupSections(lineKinds(ast, totalLines)).map((section) => {
    const style = sectionStyle(section.type);
    const collapsible = section.size > 1 && (HOOK_LABELS[section.type] || section.type.startsWith("fn-"));
    let rows = "";
    for (let ln = section.first; ln < section.first + section.size; ln++) {
      const first = ln === section.first;
      const code = renderLine(ast.source_lines[ln - 1] || "", gatherLineSpans(ast.tokens, ln, ast.source_lines), ln);
      rows += '<div class="src-line' + (first ? " first-line" : "") + (bodies.has(ln) ? " heredoc-body" : "")
        + (external.has(ln) ? " external-line" : "") + '">'
        + (first && collapsible ? '<button class="collapse-btn" type="button">&#x25BC;</button>' : "")
        + '<span class="line-no">' + ln + "</span><pre><code>" + code + "</code></pre></div>";
    }
    return '<div class="src-section ' + style.cls + (section.size === 1 ? " single-line" : "") + '">'
      + (style.label ? '<span class="' + style.labelCls + '">' + style.label + "</span>" : "") + rows + "</div>";
  }).join("");
  return { html, linePad: (1 + String(totalLines).length) + "ch" };
}

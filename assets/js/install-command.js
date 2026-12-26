// Must quote exactly like quote() in services/mcp/src/command.ts.
function shellQuote(value) {
  return "'" + String(value).replace(/'/g, "'\\''") + "'";
}

// Ordered as the scripts resolve them: a commit wins over a tag, a tag over a branch.
const GIT_REF_VARIABLES = {
  commit: "var_lxc_pinned_commit",
  tag: "var_lxc_git_tag",
  branch: "var_lxc_git_branch",
};

// Which kind of ref the script uses when nobody chooses one.
function defaultRefMode(entry) {
  if (entry.pinned_commit) return "commit";
  return entry.git_tag ? "tag" : "branch";
}

// The kinds a script can act on. Its own default always stays selectable, even
// when there is no variable behind it (a branch fixed in the script).
function availableRefModes(entry) {
  const declared = entry.overrides || [];
  return Object.keys(GIT_REF_VARIABLES)
    .filter((mode) => declared.includes(GIT_REF_VARIABLES[mode]) || mode === defaultRefMode(entry));
}

// Choosing a ref also empties the kinds that would win over it, whether they
// come from the script's default or from the caller's environment.
function gitRefAssignments(mode, value, declared) {
  if (mode !== "branch" && !value) return {}; // No tag or commit entered yet.
  const assignments = {};
  for (const [kind, name] of Object.entries(GIT_REF_VARIABLES)) {
    if (declared.includes(name)) assignments[name] = kind === mode ? value : "";
    if (kind === mode) break;
  }
  return assignments;
}

// A control is {name, value, chosen}, or {mode, value, chosen} for the Git ref.
// Chosen values are emitted even when they equal the default, because the
// caller's environment may hold something else.
function buildInstallCommand(baseCommand, controls, declared) {
  const assignments = {};
  for (const control of controls) {
    if (!control.chosen) continue;
    Object.assign(assignments, control.mode
      ? gitRefAssignments(control.mode, control.value, declared)
      : { [control.name]: control.value });
  }
  return Object.entries(assignments).map(([name, value]) => name + "=" + shellQuote(value) + " ").join("") + baseCommand;
}

package main

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"mvdan.cc/sh/v3/syntax"
)

func TestTopLevelAssignmentSpan(t *testing.T) {
	first := `prefix='é🌿'; `
	last := `  )}"`
	source := first + `var_cpu="${var_cpu:-$(printf 'é🌿'` + "\n" + last + "; echo next\n"
	var violations []string
	output := analyzeScript(source, TypeLXC, "fixture", &violations)
	for _, assignment := range output.Assigns {
		if assignment.Name != "var_cpu" {
			continue
		}
		bytes, err := json.Marshal(assignment)
		if err != nil {
			t.Fatal(err)
		}
		var span map[string]any
		if err := json.Unmarshal(bytes, &span); err != nil {
			t.Fatal(err)
		}
		if span["line"] != float64(1) || span["end_line"] != float64(2) ||
			span["start_col"] != float64(len(first)+1) || span["end_col"] != float64(len(last)+1) {
			t.Fatalf("unexpected assignment span: %s", bytes)
		}
		return
	}
	t.Fatalf("no var_cpu assignment: %v", violations)
}

func TestCallExprCommandName(t *testing.T) {
	for _, tc := range []struct{ source, want string }{
		{`cat`, "cat"},
		{`[`, "["},
		{`['a']`, ""},
		{`"/usr/bin/cat"`, "cat"},
		{`cat'_extra'`, "cat_extra"},
		{`c\at`, "cat"},
		{`cat"$suffix"`, ""},
		{`cat*`, ""},
		{`cat{,-other}`, ""},
		{`~/bin/cat`, ""},
	} {
		t.Run(tc.source, func(t *testing.T) {
			file, err := syntax.NewParser().Parse(strings.NewReader(tc.source), "")
			if err != nil {
				t.Fatal(err)
			}
			if got := callExprCommandName(getCallExpr(file.Stmts[0])); got != tc.want {
				t.Fatalf("command = %q, want %q", got, tc.want)
			}
		})
	}
}

func TestUserCreationCommands(t *testing.T) {
	cases := []struct {
		name, src string
		want      []ScriptUser
	}{
		{"or", `useradd --system rea || return "$?"`, []ScriptUser{{Name: "rea", Source: "useradd", Line: 1}}},
		{"and", `useradd first&&echo meanwhile`, []ScriptUser{{Name: "first", Source: "useradd", Line: 1}}},
		{"semicolon", `useradd beta; adduser -D alpha`, []ScriptUser{{Name: "alpha", Source: "adduser", Line: 1}, {Name: "beta", Source: "useradd", Line: 1}}},
		{"pipe", `useradd piped | tee log`, []ScriptUser{{Name: "piped", Source: "useradd", Line: 1}}},
		{"multiline", "# setup\n$STD useradd --system \\\n  --comment 'Worker account' \\\n  \"worker\" 2>log", []ScriptUser{{Name: "worker", Source: "useradd", Line: 2}}},
		{"redirection", `useradd -r logged 2>report`, []ScriptUser{{Name: "logged", Source: "useradd", Line: 1}}},
		{"literal wrapper and quotes", `silent adduser --system --gecos 'A system user' 'worker'`, []ScriptUser{{Name: "worker", Source: "adduser", Line: 1}}},
		{"trailing options", `useradd service -g worker -s "$(which bash)"`, []ScriptUser{{Name: "service", Source: "useradd", Line: 1}}},
		{"attached values", `"useradd" -rgworkers --shell="$SHELL" -- build_user`, []ScriptUser{{Name: "build_user", Source: "useradd", Line: 1}}},
		{"quoted short operand", `useradd -s"/bin/bash" worker`, []ScriptUser{{Name: "worker", Source: "useradd", Line: 1}}},
		{"quoted clustered short operand", `useradd -rs'/bin/'"bash" worker`, []ScriptUser{{Name: "worker", Source: "useradd", Line: 1}}},
		{"missing short operand", `useradd worker -s`, nil},
		{"short operand is not a name", `useradd -s worker`, nil},
		{"dynamic short operand", `useradd -s "$SHELL" worker`, []ScriptUser{{Name: "worker", Source: "useradd", Line: 1}}},
		{"dynamic attached short operand", `useradd -s"$SHELL" worker`, nil},
		{"adduser group only", `adduser --group workers`, nil},
		{"adduser system user and group", `adduser --system --group worker`, []ScriptUser{{Name: "worker", Source: "adduser", Line: 1}}},
		{"busybox system user", `adduser -S worker`, []ScriptUser{{Name: "worker", Source: "adduser", Line: 1}}},
		{"busybox user without password", `adduser -D worker`, []ScriptUser{{Name: "worker", Source: "adduser", Line: 1}}},
		{"busybox user without home", `adduser -H worker`, []ScriptUser{{Name: "worker", Source: "adduser", Line: 1}}},
		{"system flag in operand", `adduser --gecos --system not_created`, nil},
		{"short system flag in operand", `adduser -g-S worker`, nil},
		{"command word as identity", `useradd return && echo done`, []ScriptUser{{Name: "return", Source: "useradd", Line: 1}}},
		{"duplicate", "$STD adduser -D shared\nuseradd shared", []ScriptUser{{Name: "shared", Source: "adduser", Line: 1}}},
		{"dynamic identity", `useradd -g unrelated "$SERVICE_USER"`, nil},
		{"dynamic command", `useradd${suffix} --system invented`, nil},
		{"adduser group membership", `adduser existing group; echo --system`, nil},
		{"noncommand text", `# useradd comment
echo "example useradd quoted ignored"
printf '%s\n' useradd argument
cat <<'EOF'
useradd heredoc
EOF`, nil},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var violations []string
			got := analyzeScript(tc.src, TypePVE, "test", &violations).Users
			if len(violations) > 0 {
				t.Fatalf("unexpected violations: %v", violations)
			}
			if !slices.Equal(got, tc.want) {
				t.Errorf("users = %+v, want %+v", got, tc.want)
			}
		})
	}
}

func TestReleaseCheckPolicy(t *testing.T) {
	good := `if check_for_gh_release app owner/repo; then :; else
local release_status=$?
[[ "$release_status" == 1 ]] || return "$release_status"
fi`
	cases := []struct {
		name, body string
		bad        bool
	}{
		{"tri-state", good, false},
		{"predeclared-status", "local release_status\n" + strings.Replace(good, "local release_status=$?", "release_status=$?", 1), false},
		{"declaration-resets-status", strings.Replace(good, "local release_status=$?", "local release_status\nrelease_status=$?", 1), true},
		{"predeclared-literal", strings.Replace(good, "local release_status=$?", "release_status=1", 1), true},
		{"predeclared-other-variable", strings.Replace(good, "local release_status=$?", "other=$?", 1), true},
		{"predeclared-command-prefix", strings.Replace(good, "local release_status=$?", "release_status=$? true", 1), true},
		{"no-update-output", strings.Replace(good, "\nfi", "\nmsg_ok 'No update'; cleanup; return 0\nfi", 1), false},
		{"no-else", `if check_for_gh_release app owner/repo; then :; fi; exit`, true},
		{"boolean", `check_for_gh_release app owner/repo || true`, true},
		{"lost-status", strings.Replace(good, "local release_status=$?", "true; local release_status=$?", 1), true},
		{"inverted", strings.Replace(good, "== 1", "!= 1", 1), true},
		{"returns-success", strings.Replace(good, `return "$release_status"`, "return 0", 1), true},
		{"negated", `if ! check_for_gh_release app owner/repo; then return 0; fi`, true},
		{"compound-and", strings.Replace(good, "if check_for_gh_release", "if ready && check_for_gh_release", 1), true},
		{"compound-or", strings.Replace(good, "; then", " || ready; then", 1), true},
		{"later-condition", strings.Replace(good, "; then", "; ready; then", 1), true},
		{"checker-redirection", strings.Replace(good, "; then", " 2>log; then", 1), true},
		{"capture-redirection", strings.Replace(good, "local release_status=$?", "local release_status=$? 2>log", 1), true},
		{"guard-background", strings.Replace(good, `return "$release_status"`, "return \"$release_status\" &", 1), true},
		{"substitution", "echo \"$(" + good + "\n)\"", true},
		{"process-substitution", "cat <(" + good + "\n)", true},
		{"subshell", "(" + good + "; ) || true", true},
		{"background", good + " &\nwait; exit 0", true},
		{"pipeline", "{ " + good + "; } | cat", true},
		{"stderr-pipeline", "{ " + good + "; } |& cat", true},
		{"coproc", "coproc { " + good + "; }; wait; return 0", true},
		{"named-coproc", "coproc checker { " + good + "; }; wait; return 0", true},
		{"nested-helper", "helper() { " + good + "; }; helper || true", true},
		{"comment", `# check_for_gh_release app owner/repo`, false},
		{"quoted-text", `echo 'check_for_gh_release app owner/repo'`, false},
		{"heredoc-text", "cat <<'RECIPE'\n" + good + "\nRECIPE", false},
		{"dynamic-command-outside-static-view", `"$checker" app owner/repo`, false},
		{"indirect-helper-outside-static-view", `app_release_check app owner/repo`, false},
	}
	for _, collection := range []ScriptType{TypeLXC, TypeAddon} {
		for _, checker := range releasePolicyCheckers {
			for _, c := range cases {
				t.Run(string(collection)+"/"+checker+"/"+c.name, func(t *testing.T) {
					body := strings.ReplaceAll(c.body, "check_for_gh_release", checker)
					var violations []string
					src := "REPO_BASE=offline\nupdate_script() {\n:\n" + body + "\n}\n"
					if collection == TypeLXC {
						src += `source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "fixture" -- "$@"` + "\n"
					}
					analyzeScript(src, collection, "fixture", &violations)
					if (len(violations) > 0) != c.bad {
						t.Fatalf("violations=%v; want invalid=%v", violations, c.bad)
					}
					for _, violation := range violations {
						if !strings.Contains(violation, "scripts/"+string(collection)+"/fixture.sh:") || !strings.Contains(violation, "release check:") {
							t.Fatalf("wrong diagnostic owner: %s", violation)
						}
					}
				})
			}
		}
	}
}

func TestLXCSourceIdentityPolicy(t *testing.T) {
	prefix := "#!/usr/bin/env bash\nREPO_BASE=offline\nAPP=Scanopy\ninstall_script() { :; }\n"
	valid := `source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "netvisor" -- "$@"`
	cases := []struct {
		name, footer string
		bad          bool
	}{
		{"literal", valid, false},
		{"absent", "", true},
		{"old", `source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc")`, true},
		{"wrong", strings.Replace(valid, `"netvisor"`, `"scanopy"`, 1), true},
		{"dynamic", strings.Replace(valid, `"netvisor"`, `"$NSAPP"`, 1), true},
		{"default", strings.Replace(valid, `"netvisor"`, `"${var_lxc_script_id:-netvisor}"`, 1), true},
		{"duplicate", valid + "\n" + valid, true},
		{"comment", "# " + valid, true},
		{"function", "fake() { " + valid + "; }", true},
		{"string", "printf '%s\\n' '" + valid + "'", true},
		{"missing-forwarding", strings.Replace(valid, ` "$@"`, "", 1), true},
		{"conditional", "if true; then " + valid + "; fi", true},
		{"background", valid + " &", true},
		{"provider-string", `source <(printf '%s' 'curl /misc/bootstrap/lxc') --script-id "netvisor" -- "$@"`, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var violations []string
			analyzeScript(prefix+c.footer+"\n", TypeLXC, "netvisor", &violations)
			if (len(violations) > 0) != c.bad {
				t.Fatalf("violations=%v; want invalid=%v", violations, c.bad)
			}
		})
	}
	for _, slug := range []string{"llama-cpp", "netvisor", "scanopy"} {
		var violations []string
		analyzeScript(prefix+strings.Replace(valid, `"netvisor"`, `"`+slug+`"`, 1)+"\n", TypeLXC, slug, &violations)
		if len(violations) > 0 {
			t.Fatalf("canonical %s: %v", slug, violations)
		}
	}
}

func TestAllMaintainedLXCSourceIdentities(t *testing.T) {
	files, err := filepath.Glob("../../scripts/lxc/*.sh")
	if err != nil || len(files) == 0 {
		t.Fatalf("maintained producer inventory: %v", err)
	}
	for _, path := range files {
		src, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		var violations []string
		analyzeScript(string(src), TypeLXC, strings.TrimSuffix(filepath.Base(path), ".sh"), &violations)
		if len(violations) > 0 {
			t.Errorf("%s: %v", path, violations)
		}
	}
	t.Logf("audited %d maintained LXC producers", len(files))
}

func TestGeneratorRemovesOrphanASTs(t *testing.T) {
	if os.Getenv("AST_GENERATOR_TEST_HELPER") == "1" {
		main()
		os.Exit(0)
	}

	root := t.TempDir()
	write := func(path, content string) {
		t.Helper()
		path = filepath.Join(root, path)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0644); err != nil {
			t.Fatal(err)
		}
	}
	write("_config.yml", "")
	for _, coll := range collections {
		name := string(coll)
		content := "#!/usr/bin/env bash\necho kept\n"
		if coll == TypeLXC {
			content = "#!/usr/bin/env bash\nREPO_BASE=offline\n" + `source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "kept" -- "$@"` + "\n"
		}
		write(filepath.Join("scripts", name, "kept.sh"), content)
		write(filepath.Join("_ast", name, "kept.json"), "stale output")
		write(filepath.Join("_ast", name, "removed.json"), "orphan")
		write(filepath.Join("_ast", name, "notes.txt"), "keep non-JSON files")
		if err := os.Mkdir(filepath.Join(root, "_ast", name, "directory.json"), 0755); err != nil {
			t.Fatal(err)
		}
	}
	// A matching slug in another collection must not keep an orphan alive.
	write("scripts/lxc/other-collection.sh", "REPO_BASE=offline\n"+`source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "other-collection" -- "$@"`+"\n")
	write("_ast/addon/other-collection.json", "orphan")
	// An entirely removed source collection still needs its outputs cleaned up.
	if err := os.RemoveAll(filepath.Join(root, "scripts", "vm")); err != nil {
		t.Fatal(err)
	}

	executable, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	for run := 1; run <= 2; run++ {
		cmd := exec.Command(executable, "-test.run=^TestGeneratorRemovesOrphanASTs$")
		cmd.Dir = root
		cmd.Env = append(os.Environ(), "AST_GENERATOR_TEST_HELPER=1")
		if output, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("generator run %d: %v\n%s", run, err, output)
		}
		for _, coll := range collections {
			name := string(coll)
			orphans := []string{"removed"}
			if coll == TypeAddon {
				orphans = append(orphans, "other-collection")
			}
			for _, slug := range orphans {
				path := filepath.Join(root, "_ast", name, slug+".json")
				if _, err := os.Stat(path); !os.IsNotExist(err) {
					t.Errorf("run %d: orphan %s remains (stat: %v)", run, path, err)
				}
			}
			kept := filepath.Join(root, "_ast", name, "kept.json")
			if coll == TypeVM {
				if _, err := os.Stat(kept); !os.IsNotExist(err) {
					t.Errorf("run %d: AST from removed collection remains: %v", run, err)
				}
			} else if data, err := os.ReadFile(kept); err != nil || len(data) == 0 || string(data) == "stale output" {
				t.Errorf("run %d: matching AST was not regenerated: %v", run, err)
			}
			for _, file := range []string{"notes.txt", "directory.json"} {
				if _, err := os.Stat(filepath.Join(root, "_ast", name, file)); err != nil {
					t.Errorf("run %d: unrelated entry %s was removed: %v", run, file, err)
				}
			}
		}
	}
}

func TestAssignmentDefaults(t *testing.T) {
	cases := []struct {
		name, source, operator, value string
		selfDefault, literal          bool
	}{
		{"unquoted", `X=${X:-plain}`, ":-", "plain", true, true},
		{"quoted", `X="${X:-plain}"`, ":-", "plain", true, true},
		{"unset-only", `X=${X-plain}`, "-", "plain", true, true},
		{"quoted-unset-only", `X="${X-plain}"`, "-", "plain", true, true},
		{"empty", `X=${X:-}`, ":-", "", true, true},
		{"quoted-empty", `X="${X:-}"`, ":-", "", true, true},
		{"unset-only-empty", `X="${X-}"`, "-", "", true, true},
		{"single-quoted-default", `X=${X:-'two words'}`, ":-", "two words", true, true},
		{"double-quoted-default", `X=${X:-"two words"}`, ":-", "two words", true, true},
		{"nested-double-quotes", `X="${X:-"two words"}"`, ":-", "two words", true, true},
		{"concatenated-literals", `X=${X:-one' two'" three"}`, ":-", "one two three", true, true},
		{"single-quoted-expansion-text", `X=${X:-'$(not-run) $Y'}`, ":-", "$(not-run) $Y", true, true},
		{"escaped-space", `X=${X:-two\ words}`, ":-", "two words", true, true},
		{"escaped-double-quote", `X=${X:-"say \"yes\""}`, ":-", `say "yes"`, true, true},
		{"escaped-dollar", `X="${X:-\$Y}"`, ":-", "$Y", true, true},
		{"quoted-backslash", `X=${X:-"a\qb"}`, ":-", `a\qb`, true, true},
		{"other-variable", `X="${Y:-a}"`, "", "", false, false},
		{"unquoted-other-variable", `X=${Y:-a}`, "", "", false, false},
		{"command-default", `X="${X:-$(printf nope)}"`, ":-", "", true, false},
		{"backtick-default", "X=${X:-`printf nope`}", ":-", "", true, false},
		{"parameter-default", `X="${X:-$Y}"`, ":-", "", true, false},
		{"nested-default", `X=${X:-${Y:-a}}`, ":-", "", true, false},
		{"arithmetic-default", `X=${X:-$((1+2))}`, ":-", "", true, false},
		{"locale-quoted-default", `X=${X:-$"translated"}`, ":-", "", true, false},
		{"ansi-quoted-default", `X=${X:-$'a\nb'}`, ":-", "", true, false},
		{"tilde-default", `X=${X:-~}`, ":-", "", true, false},
		{"quoted-tilde", `X=${X:-"~"}`, ":-", "~", true, true},
		{"prefix", `X="prefix${X:-a}"`, "", "", false, false},
		{"suffix", `X=${X:-a}suffix`, "", "", false, false},
		{"two-expansions", `X="${X:-a}${X:-b}"`, "", "", false, false},
		{"indirect", `X=${!X:-a}`, "", "", false, false},
		{"array-element", `X=${X[0]:-a}`, "", "", false, false},
		{"length", `X=${#X}`, "", "", false, false},
		{"assign-default", `X=${X:=a}`, "", "", false, false},
		{"alternate", `X=${X:+a}`, "", "", false, false},
		{"single-quoted-value", `X='${X:-a}'`, "", "", false, false},
		{"plain-value", `X=plain`, "", "", false, false},
		{"empty-value", `X=`, "", "", false, false},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var violations []string
			ast := analyzeScript(c.source+"\n", TypePVE, "defaults", &violations)
			if len(violations) != 0 || len(ast.Assigns) != 1 {
				t.Fatalf("violations=%v assigns=%v", violations, ast.Assigns)
			}
			assignment := ast.Assigns[0]
			if assignment.ValueIsParamDefault != c.selfDefault {
				t.Fatalf("self-default=%v; want %v", assignment.ValueIsParamDefault, c.selfDefault)
			}
			data, err := json.Marshal(assignment)
			if err != nil {
				t.Fatal(err)
			}
			var fields map[string]interface{}
			if err := json.Unmarshal(data, &fields); err != nil {
				t.Fatal(err)
			}
			for key, want := range map[string]interface{}{
				"default_operator": c.operator, "default_value": c.value, "default_is_literal": c.literal,
			} {
				if got, exists := fields[key]; !exists || got != want {
					t.Errorf("%s=%v (present=%v); want %v", key, got, exists, want)
				}
			}
		})
	}
}

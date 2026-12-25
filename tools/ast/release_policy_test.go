package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"mvdan.cc/sh/v3/syntax"
)

var releasePolicyCheckers = []string{
	"check_for_gh_release", "check_for_codeberg_release", "check_for_gl_release", "check_for_gh_tag",
}

const releasePolicyGuard = `if check_for_gh_release app owner/repo; then :; else
local release_status=$?
[[ "$release_status" == 1 ]] || return "$release_status"
fi`

func TestReleaseAnalysisRoot(t *testing.T) {
	for _, tc := range []struct {
		name, body, root string
		bad              bool
	}{
		{"block", "{ " + releasePolicyGuard + "; }", "block", false},
		{"direct-subshell", "( " + releasePolicyGuard + "; )", "subshell", false},
		{"sole-subshell", "{ ( " + releasePolicyGuard + "; ); }", "subshell", false},
		{"preceding-command", "{ :; ( " + releasePolicyGuard + "; ); }", "block", true},
		{"following-command", "{ ( " + releasePolicyGuard + "; ); :; }", "block", true},
		{"or-wrapper", "{ ( " + releasePolicyGuard + "; ) || :; }", "block", true},
		{"and-wrapper", "{ ( " + releasePolicyGuard + "; ) && :; }", "block", true},
		{"negated-shell", "{ ! ( " + releasePolicyGuard + "; ); }", "block", true},
		{"redirected-shell", "{ ( " + releasePolicyGuard + "; ) 2>log; }", "block", true},
		{"background-shell", "{ ( " + releasePolicyGuard + "; ) & }", "block", true},
		{"redirected-body", "{ ( " + releasePolicyGuard + "; ); } 2>log", "none", true},
		{"redirected-direct-shell", "( " + releasePolicyGuard + "; ) 2>log", "none", true},
		{"nested-shell", "{ ((true)); ( ( " + releasePolicyGuard + "; ); ); }", "block", true},
		{"two-shells", "{ ( ( " + releasePolicyGuard + "; ); ); }", "subshell", true},
		{"nested-helper", "{ ( helper() { " + releasePolicyGuard + "; }; helper; ); }", "subshell", true},
		{"nested-pipe", "{ ( { " + releasePolicyGuard + "; } | cat; ); }", "subshell", true},
		{"nested-coproc", "{ ( coproc { " + releasePolicyGuard + "; }; wait; ); }", "subshell", true},
	} {
		for _, collection := range []ScriptType{TypeLXC, TypeAddon} {
			for _, checker := range releasePolicyCheckers {
				t.Run(string(collection)+"/"+checker+"/"+tc.name, func(t *testing.T) {
					src := "update_script() " + strings.ReplaceAll(tc.body, "check_for_gh_release", checker) + "\n"
					file, err := syntax.NewParser().Parse(strings.NewReader(src), "root")
					if err != nil {
						t.Fatal(err)
					}
					fn := file.Stmts[0].Cmd.(*syntax.FuncDecl)
					root := releaseAnalysisRoot(fn.Body)
					got := "none"
					switch root.(type) {
					case *syntax.Block:
						got = "block"
					case *syntax.Subshell:
						got = "subshell"
					}
					if got != tc.root {
						t.Fatalf("root=%s; want %s", got, tc.root)
					}
					var violations []string
					validateReleaseChecks(file, collection, "root", &violations)
					if (len(violations) != 0) != tc.bad {
						t.Fatalf("violations=%v; want invalid=%v", violations, tc.bad)
					}
				})
			}
		}
	}
}

func TestReleaseCheckerInputs(t *testing.T) {
	for _, tc := range []struct {
		name, prefix string
		valid        bool
	}{
		{"none", "", true},
		{"force", `UPDATE_FORCE="$companion_force"`, true},
		{"mask", `var_appversion=''`, true},
		{"bare-empty", `var_appversion=`, true},
		{"literal", `UPDATE_FORCE=1`, true},
		{"quoted-data", `var_appversion='$(literal) $value'`, true},
		{"parameter-data", `var_appversion="v${version}"`, true},
		{"unquoted-parameter", `UPDATE_FORCE=$companion_force`, true},
		{"two-inputs", `UPDATE_FORCE="$companion_force" var_appversion=''`, true},
		{"duplicate", `UPDATE_FORCE=0 UPDATE_FORCE=1`, false},
		{"foreign", `FORCE_DEPLOY=1`, false},
		{"append", `UPDATE_FORCE+=1`, false},
		{"command-substitution", `UPDATE_FORCE=$(echo 1)`, false},
		{"quoted-substitution", `UPDATE_FORCE="$(echo 1)"`, false},
		{"process-substitution", `var_appversion=<(echo 1)`, false},
		{"arithmetic", `UPDATE_FORCE=$((1+1))`, false},
		{"parameter-default", `UPDATE_FORCE=${value:-0}`, false},
		{"nested-parameter", `UPDATE_FORCE="${value:-$(echo 1)}"`, false},
		{"parameter-length", `UPDATE_FORCE=${#value}`, false},
		{"parameter-indirect", `UPDATE_FORCE=${!value}`, false},
		{"parameter-index", `UPDATE_FORCE=${value[0]}`, false},
		{"parameter-slice", `UPDATE_FORCE=${value:1}`, false},
		{"parameter-replacement", `UPDATE_FORCE=${value/a/b}`, false},
		{"parameter-case", `UPDATE_FORCE=${value^^}`, false},
		{"parameter-names", `UPDATE_FORCE=${!value*}`, false},
		{"special-parameter", `UPDATE_FORCE=$?`, false},
		{"positional-parameter", `UPDATE_FORCE=$1`, false},
		{"ansi-quotes", `var_appversion=$'v1\n'`, false},
		{"locale-quotes", `var_appversion=$"v1"`, false},
	} {
		for _, collection := range []ScriptType{TypeLXC, TypeAddon} {
			for _, checker := range releasePolicyCheckers {
				t.Run(string(collection)+"/"+checker+"/"+tc.name, func(t *testing.T) {
					body := strings.Replace(releasePolicyGuard, "check_for_gh_release", tc.prefix+" "+checker, 1)
					file, err := syntax.NewParser().Parse(strings.NewReader("update_script() { "+body+"; }"), "inputs")
					if err != nil {
						t.Fatal(err)
					}
					fn := file.Stmts[0].Cmd.(*syntax.FuncDecl)
					clause := fn.Body.Cmd.(*syntax.Block).Stmts[0].Cmd.(*syntax.IfClause)
					call := clause.Cond[0].Cmd.(*syntax.CallExpr)
					if got := releaseCheckerInputs(call.Assigns); got != tc.valid {
						t.Fatalf("inputs accepted=%v; want %v", got, tc.valid)
					}
					var violations []string
					validateReleaseChecks(file, collection, "inputs", &violations)
					if (len(violations) == 0) != tc.valid {
						t.Fatalf("violations=%v; want valid=%v", violations, tc.valid)
					}
				})
			}
		}
	}
}

func TestReleaseStatusCapture(t *testing.T) {
	for _, tc := range []struct{ src, prefix, name string }{
		{`local status=$?`, "local ", "status"},
		{`status=$?`, "", "status"},
		{`export status=$?`, "", ""},
		{`local status=$? other=1`, "", ""},
		{`status=$? other=1`, "", ""},
		{`status=$? true`, "", ""},
		{`true`, "", ""},
		{`{ status=$?; }`, "", ""},
	} {
		t.Run(tc.src, func(t *testing.T) {
			file, err := syntax.NewParser().Parse(strings.NewReader(tc.src), "capture")
			if err != nil {
				t.Fatal(err)
			}
			prefix, name := releaseStatusCapture(file.Stmts[0])
			if prefix != tc.prefix || name != tc.name {
				t.Fatalf("capture=(%q, %q); want (%q, %q)", prefix, name, tc.prefix, tc.name)
			}
		})
	}
}

func TestReleaseStatementUndecorated(t *testing.T) {
	for _, stmt := range []*syntax.Stmt{
		nil, {Negated: true}, {Background: true}, {Disown: true}, {Coprocess: true},
		{Redirs: []*syntax.Redirect{{}}},
	} {
		if releaseStatementUndecorated(stmt) {
			t.Fatalf("decorated statement accepted: %+v", stmt)
		}
	}
	if !releaseStatementUndecorated(&syntax.Stmt{}) {
		t.Fatal("plain statement rejected")
	}
}

func TestReleaseCheckerInputsRejectNonScalarShapes(t *testing.T) {
	// Some of these shapes are rejected by the parser in a command prefix. Test
	// the recognizer itself too, without relying on parser rejection as its proof.
	for _, assign := range []*syntax.Assign{
		{},
		{Name: &syntax.Lit{Value: "UPDATE_FORCE"}, Naked: true},
		{Name: &syntax.Lit{Value: "UPDATE_FORCE"}, Append: true},
		{Name: &syntax.Lit{Value: "UPDATE_FORCE"}, Index: &syntax.Word{}},
		{Name: &syntax.Lit{Value: "UPDATE_FORCE"}, Array: &syntax.ArrayExpr{}},
	} {
		if releaseCheckerInputs([]*syntax.Assign{assign}) {
			t.Fatalf("non-scalar assignment accepted: %+v", assign)
		}
	}
}

func TestIsReleaseChecker(t *testing.T) {
	for _, name := range append(append([]string{}, releasePolicyCheckers...), "check_for_release", "helper", "/bin/check_for_gh_release", `"$checker"`) {
		file, err := syntax.NewParser().Parse(strings.NewReader(name+" app owner/repo"), "checker")
		if err != nil {
			t.Fatal(err)
		}
		want := name == "check_for_gh_release" || name == "check_for_codeberg_release" || name == "check_for_gl_release" || name == "check_for_gh_tag"
		if got := isReleaseChecker(file.Stmts[0].Cmd.(*syntax.CallExpr)); got != want {
			t.Fatalf("%s recognized=%v; want %v", name, got, want)
		}
	}
}

func TestAllMaintainedReleaseChecks(t *testing.T) {
	for _, collection := range []ScriptType{TypeLXC, TypeAddon} {
		files, err := filepath.Glob("../../scripts/" + string(collection) + "/*.sh")
		if err != nil || len(files) == 0 {
			t.Fatalf("maintained %s inventory: %v", collection, err)
		}
		for _, path := range files {
			src, err := os.ReadFile(path)
			if err != nil {
				t.Fatal(err)
			}
			var violations []string
			analyzeScript(string(src), collection, strings.TrimSuffix(filepath.Base(path), ".sh"), &violations)
			if len(violations) != 0 {
				t.Errorf("%s: %v", path, violations)
			}
		}
		t.Logf("audited %d maintained %s scripts without slug exemptions", len(files), collection)
	}
}

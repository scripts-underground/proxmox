package main

import (
	"os"
	"slices"
	"strings"
	"testing"
)

const recipeTestFooter = `source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id test -- "$@"`

func TestBakedRecipe(t *testing.T) {
	src := "REPO_BASE=https://example.invalid\n" + `var_lxc_test_recipe=$(cat << 'RECIPE'
render() {
  cat << 'UNIT'
[Service]
User=worker
ExecStart=/usr/bin/worker
UNIT
}
setup() {
  curl example.invalid | sh
  wget example.invalid | tar xz
  npm ci
  useradd --system worker
  whiptail --yesno "Continue?" 10 40
  cat << 'DATA'
sudo wget ignored
whiptail --yesno ignored
DATA
}
RECIPE
)
install_script() {
  source /dev/stdin <<< "${var_lxc_test_recipe}"
  setup
  render > /etc/systemd/system/worker.service
}
update_script() {
  eval "$var_lxc_test_recipe"
  setup
}
post_install_script() { setup; }
` + recipeTestFooter
	var violations []string
	ast := analyzeScript(src, TypeLXC, "test", &violations)
	if len(violations) != 0 {
		t.Fatal(violations)
	}
	if !ast.HasDownload || !ast.HasExternal || !ast.HasPipedDownload || !ast.Flags.NPM || !ast.HasEval || ast.Flags.Sudo || ast.HasGlobal {
		t.Fatalf("incorrect recipe flags: downloads=%v external=%v piped=%v flags=%+v globals=%v", ast.DownloadSpans, ast.ExternalSpans, ast.PipedDownloadSpans, ast.Flags, ast.GlobalRanges)
	}
	if want := []Span{{11, 3, 11, 23, "download"}, {12, 3, 12, 23, "download"}}; !slices.Equal(ast.DownloadSpans, want) {
		t.Errorf("download spans = %+v, want %+v", ast.DownloadSpans, want)
	}
	if !slices.Equal(ast.ExternalSpans, []Span{{11, 3, 11, 28, "pipe_to_shell"}}) {
		t.Errorf("external spans = %+v", ast.ExternalSpans)
	}
	if !slices.Equal(ast.SystemdServices, []SystemdService{{"worker.service", "/etc/systemd/system/worker.service", "worker", true}}) ||
		!slices.Equal(ast.Users, []ScriptUser{{"worker", "useradd", 14}}) ||
		!slices.Equal(ast.InteractivePrompts, []InteractivePrompt{{"yesno", "Continue?", 15}}) {
		t.Errorf("services=%+v users=%+v prompts=%+v", ast.SystemdServices, ast.Users, ast.InteractivePrompts)
	}
	if !slices.Equal(ast.HookOrder, []string{"install_script", "update_script", "post_install_script"}) || ast.Functions[0].StartLine != 3 || ast.Functions[1].StartLine != 10 {
		t.Errorf("hooks=%v functions=%+v", ast.HookOrder, ast.Functions)
	}
	for _, want := range []Token{
		{Kind: "command", StartLine: 11, StartCol: 3, EndLine: 11, EndCol: 7},
		{Kind: "heredoc-delim", StartLine: 8, StartCol: 1, EndLine: 8, EndCol: 5},
		{Kind: "function-call", StartLine: 25, StartCol: 3, EndLine: 25, EndCol: 8},
		{Kind: "function-call", StartLine: 30, StartCol: 3, EndLine: 30, EndCol: 8},
		{Kind: "command", StartLine: 32, StartCol: 25, EndLine: 32, EndCol: 30},
	} {
		if !slices.Contains(ast.Tokens, want) {
			t.Errorf("missing token %+v", want)
		}
	}
}

func TestRecipeTextIsNotCode(t *testing.T) {
	for _, tc := range []struct{ name, src string }{
		{"ordinary heredoc", "cat <<EOF\ncurl ignored | sh\nwhiptail --yesno ignored\nEOF"},
		{"unused quoted assignment", "var_lxc_test_recipe=$(cat <<'EOF'\nif\nEOF\n)\ninstall_script() { printf '%s' \"$var_lxc_test_recipe\"; }"},
		{"unquoted assignment", "var_lxc_test_recipe=$(cat <<EOF\ncurl ignored | sh\nEOF\n)\ninstall_script() { eval \"$var_lxc_test_recipe\"; }"},
		{"non-top-level assignment", "install_script() {\nvar_lxc_test_recipe=$(cat <<'EOF'\nif\nEOF\n)\neval \"$var_lxc_test_recipe\"\n}"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var violations []string
			ast := analyzeScript("REPO_BASE=https://example.invalid\n"+tc.src+"\n"+recipeTestFooter, TypeLXC, "test", &violations)
			if len(violations) != 0 || ast.HasDownload || ast.HasExternal || len(ast.InteractivePrompts) != 0 {
				t.Fatalf("violations=%v downloads=%v external=%v prompts=%v", violations, ast.DownloadSpans, ast.ExternalSpans, ast.InteractivePrompts)
			}
		})
	}
}

func TestInteractivePromptsInHeredocSubstitutions(t *testing.T) {
	src := "REPO_BASE=https://example.invalid\n" + `var_lxc_test_recipe=$(cat <<'RECIPE'
render() {
cat <<DATA
whiptail --yesno "Literal data" 10 40
$(
  whiptail --yesno "Continue?" 10 40
  cat <<'INNER'
dialog --menu "Nested literal" 10 40 0
INNER
)
inline: $(dialog --inputbox "Enter a name" 10 40)
DATA
cat <<'QUOTED'
$(whiptail --yesno "Quoted data" 10 40)
QUOTED
}
RECIPE
)
install_script() {
  source /dev/stdin <<< "$var_lxc_test_recipe"
  render
  whiptail --passwordbox "Password?" 10 40
}
` + recipeTestFooter
	var violations []string
	ast := analyzeScript(src, TypeLXC, "test", &violations)
	want := []InteractivePrompt{{"yesno", "Continue?", 7}, {"inputbox", "Enter a name", 12}, {"passwordbox", "Password?", 23}}
	if len(violations) != 0 || !slices.Equal(ast.InteractivePrompts, want) {
		t.Fatalf("violations=%v prompts=%+v, want %+v", violations, ast.InteractivePrompts, want)
	}
}

func TestTabStrippedRecipe(t *testing.T) {
	src := "REPO_BASE=https://example.invalid\n" +
		"var_lxc_helpers=\"$(cat <<-\\RECIPE\n\t\tcurl example.invalid\n\tRECIPE\n)\"\n" +
		"install_script() { . /dev/stdin <<< \"$var_lxc_helpers\"; }\n" + recipeTestFooter
	var violations []string
	ast := analyzeScript(src, TypeLXC, "test", &violations)
	if want := []Span{{3, 3, 3, 23, "download"}}; len(violations) != 0 || !slices.Equal(ast.DownloadSpans, want) || ast.HasExternal {
		t.Fatalf("violations=%v downloads=%+v external=%+v", violations, ast.DownloadSpans, ast.ExternalSpans)
	}
}

func TestColumnsCountBytes(t *testing.T) {
	src := "REPO_BASE=https://example.invalid\n" + `var_lxc_test_recipe=$(cat << 'RECIPE'
run() {
  printf 'é🌿'; curl example.invalid # naïve
}
RECIPE
)
install_script() {
  source /dev/stdin <<< "$var_lxc_test_recipe"
  echo 'ü🌿'; run # déjà 🌿
}
` + recipeTestFooter
	var violations []string
	ast := analyzeScript(src, TypeLXC, "test", &violations)
	if len(violations) != 0 {
		t.Fatal(violations)
	}
	found := map[string]string{}
	for _, tok := range ast.Tokens {
		line := ast.SourceLines[tok.StartLine-1]
		if tok.StartLine == tok.EndLine && tok.StartCol > 0 && tok.EndCol-1 <= len(line) {
			found[line[tok.StartCol-1:tok.EndCol-1]] = tok.Kind
		}
	}
	for text, kind := range map[string]string{
		"'é🌿'": "string-sq", "curl": "command", "# naïve": "comment",
		"'ü🌿'": "string-sq", "run": "function-call", "# déjà 🌿": "comment",
	} {
		if found[text] != kind {
			t.Errorf("token %q = %q, want %q", text, found[text], kind)
		}
	}
}

func TestMalformedBakedRecipe(t *testing.T) {
	src := "REPO_BASE=https://example.invalid\n" + `var_lxc_test_recipe=$(cat << 'RECIPE'
  if true; then
RECIPE
)
install_script() { source /dev/stdin <<< "$var_lxc_test_recipe"; }
` + recipeTestFooter
	var violations []string
	analyzeScript(src, TypeLXC, "test", &violations)
	if len(violations) != 1 || !strings.Contains(violations[0], "scripts/lxc/test.sh:3:12:") || !strings.Contains(violations[0], "var_lxc_test_recipe") {
		t.Fatalf("expected mapped recipe parse error, got %v", violations)
	}
}

func TestBakedRecipeUsesEffectiveStdin(t *testing.T) {
	for _, tc := range []struct {
		name, redirects string
		wantRecipe      bool
	}{
		{"single here-string", `<<< "$var_lxc_data"`, true},
		{"unrelated descriptor", `<<< "$var_lxc_data" 3</dev/null`, true},
		{"later here-string", `</dev/null 0<<< "$var_lxc_data"`, true},
		{"later file", `<<< "$var_lxc_data" </dev/null`, false},
		{"later here-string with different data", `<<< "$var_lxc_data" <<< ':'`, false},
		{"later read-write file", `<<< "$var_lxc_data" <>/dev/null`, false},
		{"implicit stdin self-duplication", `<<< "$var_lxc_data" <&0`, true},
		{"explicit stdin self-duplication", `<<< "$var_lxc_data" 0<&0`, true},
		{"quoted zero-padded fd", `<<< "$var_lxc_data" 00<&"00"`, true},
		{"later stdin close", `<<< "$var_lxc_data" 0<&-`, false},
		{"later stdin duplication from another fd", `<<< "$var_lxc_data" 3</dev/null <&3`, false},
		{"later stdin duplication from an unknown fd", `<<< "$var_lxc_data" 0<&"$fd"`, false},
		{"later stdin move", `<<< "$var_lxc_data" <&0-`, false},
		{"later explicit descriptor zero", `<<< "$var_lxc_data" 00>/dev/null`, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			src := "REPO_BASE=https://example.invalid\n" + `var_lxc_data=$(cat <<'DATA'
if
DATA
)
install_script() { source /dev/stdin ` + tc.redirects + "; }\n" + recipeTestFooter
			var violations []string
			analyzeScript(src, TypeLXC, "test", &violations)
			if !tc.wantRecipe && len(violations) == 0 {
				return
			}
			if tc.wantRecipe && len(violations) == 1 && strings.Contains(violations[0], "baked recipe var_lxc_data") {
				return
			}
			t.Fatalf("want recipe parse error = %v, violations = %v", tc.wantRecipe, violations)
		})
	}
}

func TestTubeArchivistRecipe(t *testing.T) {
	src, err := os.ReadFile("../../scripts/lxc/tubearchivist.sh")
	if err != nil {
		t.Fatal(err)
	}
	var violations []string
	ast := analyzeScript(string(src), TypeLXC, "tubearchivist", &violations)
	want := []SystemdService{}
	// The shared renderer has an expandable template. Its registered user
	// is unknown even for the branch that emits a literal unit.
	for _, unit := range []string{"ta-bgutil.service", "tubearchivist.service", "tubearchivist-celery.service", "tubearchivist-beat.service"} {
		want = append(want, SystemdService{unit, "/etc/systemd/system/" + unit, "", true})
	}
	if len(violations) != 0 || !ast.HasDownload || ast.HasExternal || !slices.Equal(ast.SystemdServices, want) {
		t.Fatalf("violations=%v downloads=%v external=%v services=%+v", violations, ast.DownloadSpans, ast.ExternalSpans, ast.SystemdServices)
	}
}

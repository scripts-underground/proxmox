package main

import (
	"slices"
	"testing"
)

func analyzeRenderedRecipe(t *testing.T, recipe, install string) ASTOutput {
	t.Helper()
	src := "REPO_BASE=https://example.invalid\nvar_lxc_recipe=$(cat <<'RECIPE'\n" + recipe + "\nRECIPE\n)\n" +
		"install_script() {\n  source /dev/stdin <<< \"$var_lxc_recipe\"\n" + install + "\n}\n" + recipeTestFooter
	var violations []string
	ast := analyzeScript(src, TypeLXC, "test", &violations)
	if len(violations) != 0 {
		t.Fatal(violations)
	}
	return ast
}

func TestRenderedServiceCatCommandPaths(t *testing.T) {
	const unit = " <<'UNIT'\n[Service]\nUser=worker\nUNIT\n"
	for _, command := range []string{"cat", "/bin/cat", "/usr/bin/cat"} {
		t.Run(command, func(t *testing.T) {
			recipe := "render_direct() {\n" + command + unit + "}\n" +
				"render_capture() {\ntext=$(\n" + command + unit + ")\nprintf '%s\\n' \"$text\"\n}"
			install := "  render_direct > /etc/systemd/system/direct.service\n" +
				"  render_capture > /etc/systemd/system/capture.service"
			ast := analyzeRenderedRecipe(t, recipe, install)
			want := []SystemdService{
				{"direct.service", "/etc/systemd/system/direct.service", "worker", true},
				{"capture.service", "/etc/systemd/system/capture.service", "worker", true},
			}
			if !slices.Equal(ast.SystemdServices, want) {
				t.Fatalf("services = %+v, want %+v", ast.SystemdServices, want)
			}
		})
	}
}

func TestRenderedServiceRequiresStdoutTemplate(t *testing.T) {
	const unit = "cat <<'UNIT'\n[Service]\nUser=worker\nUNIT\n"
	wantWorker := []SystemdService{{"worker.service", "/etc/systemd/system/worker.service", "worker", true}}
	for _, tc := range []struct {
		name, body string
		want       []SystemdService
	}{
		{"direct", unit, wantWorker},
		{"direct cat lookalike", "cat'_extra'" + unit[3:], nil},
		{"captured", "local text=$(\n" + unit + ")\nprintf '%s\\n' unrelated\n", nil},
		{"captured and printed", "text=$(\n" + unit + ")\nprintf '%s\\n' \"$text\"\n", wantWorker},
		{"double quoted newline escape", "text=$(\n" + unit + ")\nprintf \"%s\\n\" \"$text\"\n", wantWorker},
		{"bare percent s", "text=$(\n" + unit + ")\nprintf %s \"$text\"\n", wantWorker},
		{"bare backslash escapes n", "text=$(\n" + unit + ")\nprintf %s\\n \"$text\"\n", nil},
		{"bare escaped backslash preserves format", "text=$(\n" + unit + ")\nprintf %s\\\\n \"$text\"\n", wantWorker},
		{"literal format fragments", "text=$(\n" + unit + ")\nprintf %s'\\n' \"$text\"\n", wantWorker},
		{"captured cat lookalike", "text=$(\ncat'_extra'" + unit[3:] + ")\nprintf %s \"$text\"\n", nil},
		{"captured dynamic command", "text=$(\ncat\"$suffix\"" + unit[3:] + ")\nprintf %s \"$text\"\n", nil},
		{"captured literal cat fragments", "text=$(\nc'a't" + unit[3:] + ")\nprintf %s \"$text\"\n", wantWorker},
		{"local capture printed", "local text=$(\n" + unit + ")\nprintf '%s' \"${text}\"\n", wantWorker},
		{"capture printed to a file", "local text=$(\n" + unit + ")\nprintf '%s\\n' \"$text\" > /dev/null\n", nil},
		{"capture overwritten before print", "local text=$(\n" + unit + ")\ntext=unrelated\nprintf '%s\\n' \"$text\"\n", nil},
		{"capture unused by format", "local text=$(\n" + unit + ")\nprintf unrelated \"$text\"\n", nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ast := analyzeRenderedRecipe(t, "render() {\n"+tc.body+"}", "  render > /etc/systemd/system/worker.service")
			if !slices.Equal(ast.SystemdServices, tc.want) {
				t.Fatalf("services = %+v, want %+v", ast.SystemdServices, tc.want)
			}
		})
	}
}

func TestRenderedServiceRequiresExactRenderer(t *testing.T) {
	const recipe = "render() {\ncat <<'UNIT'\n[Service]\nUNIT\n}"
	for _, tc := range []struct {
		name, command string
		want          int
	}{
		{"literal fragments", `ren'der'`, 1},
		{"different command", `render'_other'`, 0},
		{"path is not a function call", `./render`, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ast := analyzeRenderedRecipe(t, recipe, "  "+tc.command+" > /etc/systemd/system/worker.service")
			if len(ast.SystemdServices) != tc.want {
				t.Fatalf("services = %+v, want %d", ast.SystemdServices, tc.want)
			}
		})
	}
}

func TestRenderedServiceUserAgreement(t *testing.T) {
	for _, tc := range []struct {
		name, first, second, third string
		wantUser                   string
		wantUsers                  []ScriptUser
	}{
		{"disagreement", "User=alpha", "User=beta", "User=alpha", "", nil},
		{"agreement", "User=alpha", "User=alpha", "User=alpha", "alpha", []ScriptUser{{Name: "alpha", Source: "unknown"}}},
		{"default root", "", "", "", "root", []ScriptUser{{Name: "root", Source: "implicit"}}},
		{"root agreement", "", "User=", "User=root", "root", []ScriptUser{{Name: "root", Source: "implicit"}}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			unit := func(user string) string { return "cat <<'UNIT'\n[Service]\n" + user + "\nUNIT\n" }
			recipe := "render() {\nif first; then\n" + unit(tc.first) + "elif second; then\n" + unit(tc.second) + "else\n" + unit(tc.third) + "fi\n}"
			ast := analyzeRenderedRecipe(t, recipe, "  render > /etc/systemd/system/worker.service")
			if len(ast.SystemdServices) != 1 || ast.SystemdServices[0].User != tc.wantUser || !slices.Equal(ast.Users, tc.wantUsers) {
				t.Fatalf("services = %+v; users = %+v; want service user %q and users %+v", ast.SystemdServices, ast.Users, tc.wantUser, tc.wantUsers)
			}
		})
	}
}

func TestStagedUnitRequiresUnchangedLiteralArray(t *testing.T) {
	const recipeStart = `render() {
cat <<'UNIT'
[Service]
UNIT
}
stage_and_install() {
local -a units=(old)
`
	const loops = `
for unit in "${units[@]}"; do
  render > "/tmp/${unit}.service"
done
for unit in "${units[@]}"; do
  mv "/tmp/${unit}.service" "/etc/systemd/system/${unit}.service"
done
}`
	for _, tc := range []struct {
		name, mutation string
		want           []SystemdService
	}{
		{"unchanged", "", []SystemdService{{"old.service", "/etc/systemd/system/old.service", "root", true}}},
		{"indexed write", "units[0]=new", nil},
		{"scalar write", "units=new", nil},
		{"scalar append", "units+=new", nil},
		{"array write", "units=(new)", nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ast := analyzeRenderedRecipe(t, recipeStart+tc.mutation+loops, "  stage_and_install")
			if !slices.Equal(ast.SystemdServices, tc.want) {
				t.Fatalf("services = %+v, want %+v", ast.SystemdServices, tc.want)
			}
		})
	}
}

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

func TestRenderedServiceRequiresStdoutTemplate(t *testing.T) {
	const unit = "cat <<'UNIT'\n[Service]\nUser=worker\nUNIT\n"
	for _, tc := range []struct {
		name, body string
		want       []SystemdService
	}{
		{"direct", unit, []SystemdService{{"worker.service", "/etc/systemd/system/worker.service", "worker", true}}},
		{"captured", "local text=$(\n" + unit + ")\nprintf '%s\\n' unrelated\n", nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ast := analyzeRenderedRecipe(t, "render() {\n"+tc.body+"}", "  render > /etc/systemd/system/worker.service")
			if !slices.Equal(ast.SystemdServices, tc.want) {
				t.Fatalf("services = %+v, want %+v", ast.SystemdServices, tc.want)
			}
		})
	}
}

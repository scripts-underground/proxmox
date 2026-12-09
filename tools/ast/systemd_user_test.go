package main

import (
	"slices"
	"testing"
)

func analyzeDirectService(t *testing.T, path, delim, body string) ASTOutput {
	t.Helper()
	src := "REPO_BASE=https://example.invalid\ninstall_script() {\ncat <<" + delim + " > " + path + "\n" + body + "UNIT\n}\n" + recipeTestFooter
	var violations []string
	ast := analyzeScript(src, TypeLXC, "test", &violations)
	if len(violations) != 0 {
		t.Fatal(violations)
	}
	return ast
}

func TestSystemdHeredocUser(t *testing.T) {
	const path = "/etc/systemd/system/worker.service"
	for _, tc := range []struct{ name, delim, body, user string }{
		{"parameter", "UNIT", "User=$service_user", ""},
		{"parameter default", "UNIT", "User=${service_user:-worker}", ""},
		{"substitution", "UNIT", "User=$(printf worker)", ""},
		{"dynamic directive", "UNIT", "DynamicUser=$dynamic", ""},
		{"dynamic lines", "UNIT", "User=worker\n$extra_directives", ""},
		{"shell continuation", "UNIT", "User=work\\\ner", "worker"},
		{"escaped dollar", "UNIT", `User=\$service_user`, `$service_user`},
		{"quoted dollar", "'UNIT'", `User=$service_user`, `$service_user`},
		{"partially quoted delimiter", `U"N"IT`, `User=$service_user`, `$service_user`},
		{"quoted continuation", "'UNIT'", "User=work\\\ner", "work er"},
		{"unquoted literal", "UNIT", "User=worker", "worker"},
		{"unquoted default root", "UNIT", "", "root"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			body := "[Service]\n" + tc.body + "\n"
			want := []SystemdService{{"worker.service", path, tc.user, true}}
			check := func(kind string, ast ASTOutput) {
				t.Helper()
				if !slices.Equal(ast.SystemdServices, want) {
					t.Errorf("%s: services = %+v, want %+v", kind, ast.SystemdServices, want)
				}
				if tc.user == "" && len(ast.Users) != 0 {
					t.Errorf("%s: users = %+v, want no inferred user", kind, ast.Users)
				}
			}
			check("direct", analyzeDirectService(t, path, tc.delim, body))
			cat := "cat <<" + tc.delim + "\n" + body + "UNIT\n"
			check("renderer", analyzeRenderedRecipe(t, "render() {\n"+cat+"}", "render > "+path))
			check("captured renderer", analyzeRenderedRecipe(t, "render() {\ntext=$(\n"+cat+")\nprintf '%s\\n' \"$text\"\n}", "render > "+path))
		})
	}
}

func TestSystemdDynamicUser(t *testing.T) {
	const path = "/etc/systemd/system/worker.service"
	for _, tc := range []struct{ name, unit, user string }{
		{"enabled", "DynamicUser=yes", ""},
		{"boolean alias", "DynamicUser = ON", ""},
		{"explicit user", "DynamicUser=yes\nUser=worker", "worker"},
		{"empty user", "User=\nDynamicUser=yes", ""},
		{"disabled", "DynamicUser=yes\nDynamicUser=no", "root"},
		{"continued argument", "ExecStart=/bin/echo \\\nDynamicUser=yes", "root"},
		{"comments inside continuation", "ExecStart=/bin/echo \\\n # a comment\n ; another comment\nUser=nobody", "root"},
		{"continued boolean", "DynamicUser=\\\n yes", ""},
		{"continued user", "User=\\\n worker", "worker"},
		{"continued section lookalike", "ExecStart=/bin/echo \\\n[Unit]\nDynamicUser=yes", ""},
		{"escaped backslash", "ExecStart=/bin/echo \\\\\nDynamicUser=yes", ""},
		{"backslash before trailing space", "ExecStart=/bin/echo \\ \nDynamicUser=yes", ""},
		{"absent", "", "root"},
		{"other section", "[Unit]\nDynamicUser=yes", "root"},
		{"user in other section", "[Unit]\nUser=nobody", "root"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			body := "[Service]\n" + tc.unit + "\n"
			direct := analyzeDirectService(t, path, "'UNIT'", body)
			if len(direct.SystemdServices) != 1 || direct.SystemdServices[0].User != tc.user {
				t.Errorf("direct services = %+v, want one service with user %q", direct.SystemdServices, tc.user)
			}
			recipe := "render() {\ncat <<'UNIT'\n" + body + "UNIT\n}"
			ast := analyzeRenderedRecipe(t, recipe, "  render > "+path)
			if len(ast.SystemdServices) != 1 || ast.SystemdServices[0].User != tc.user {
				t.Errorf("rendered services = %+v, want one service with user %q", ast.SystemdServices, tc.user)
			}
			if tc.user == "" && len(ast.Users) != 0 {
				t.Errorf("users = %+v, want no inferred user", ast.Users)
			}
		})
	}
}

func TestSystemdBodyRequiresLogicalSection(t *testing.T) {
	const path = "/etc/systemd/system/worker.service"
	for _, body := range []string{"# [Unit]\n", "key=\\\n[Service]\n"} {
		if ast := analyzeDirectService(t, path, "'UNIT'", body); len(ast.SystemdServices) != 0 {
			t.Errorf("direct services = %+v for %q without a section", ast.SystemdServices, body)
		}
		ast := analyzeRenderedRecipe(t, "render() {\ncat <<'UNIT'\n"+body+"UNIT\n}", "  render > "+path)
		if len(ast.SystemdServices) != 0 {
			t.Errorf("rendered services = %+v for %q without a section", ast.SystemdServices, body)
		}
	}
}

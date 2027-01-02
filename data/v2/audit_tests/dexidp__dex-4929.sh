#!/usr/bin/env bash
# SWE-Bench-ProMax V2.1 Audited Check for dexidp__dex-4929
# Uses Go's official go/parser + go/ast over all non-test server/*.go files.
# Strictly grounded in explicit problem.md requirements:
#   - Discovery-related mutable fields (supportedGrantTypes, supportedResponseTypes)
#     must not remain on server.Server.
#   - Duplicated absPath/absURL helper methods must not remain on server.Server.
set -euo pipefail
cd /testbed

for extra in /usr/local/go/bin /go/bin "$HOME/go/bin"; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done

TMPGO="$(mktemp /tmp/promax_dex4929_XXXXXX.go)"
trap 'rm -f "$TMPGO"' EXIT

cat > "$TMPGO" <<'PROMAX_GO_EOF'
package main

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"io/fs"
	"os"
	"strings"
)

func recvTypeName(expr ast.Expr) string {
	switch t := expr.(type) {
	case *ast.Ident:
		return t.Name
	case *ast.StarExpr:
		if id, ok := t.X.(*ast.Ident); ok {
			return id.Name
		}
	}
	return ""
}

func main() {
	fset := token.NewFileSet()
	pkgs, err := parser.ParseDir(fset, "/testbed/server", func(fi fs.FileInfo) bool {
		return strings.HasSuffix(fi.Name(), ".go") && !strings.HasSuffix(fi.Name(), "_test.go")
	}, 0)
	if err != nil {
		fmt.Printf("PROMAX_FAIL: failed to parse /testbed/server: %v\n", err)
		os.Exit(1)
	}
	pkg, ok := pkgs["server"]
	if !ok {
		fmt.Println("PROMAX_FAIL: package server not found under /testbed/server")
		os.Exit(1)
	}

	forbiddenFields := map[string]bool{
		"supportedGrantTypes":    true,
		"supportedResponseTypes": true,
	}
	forbiddenMethods := map[string]bool{
		"absPath": true,
		"absURL":  true,
	}

	foundServer := false
	var errs []string

	for fname, file := range pkg.Files {
		for _, decl := range file.Decls {
			switch d := decl.(type) {
			case *ast.GenDecl:
				if d.Tok != token.TYPE {
					continue
				}
				for _, spec := range d.Specs {
					ts, ok := spec.(*ast.TypeSpec)
					if !ok || ts.Name.Name != "Server" {
						continue
					}
					st, ok := ts.Type.(*ast.StructType)
					if !ok {
						continue
					}
					foundServer = true
					for _, fld := range st.Fields.List {
						for _, name := range fld.Names {
							if forbiddenFields[name.Name] {
								errs = append(errs, fmt.Sprintf("%s: Server struct still retains mutable field %q", fname, name.Name))
							}
						}
					}
				}
			case *ast.FuncDecl:
				if d.Recv == nil || len(d.Recv.List) == 0 {
					continue
				}
				if recvTypeName(d.Recv.List[0].Type) == "Server" && forbiddenMethods[d.Name.Name] {
					errs = append(errs, fmt.Sprintf("%s: Server still defines helper method %q", fname, d.Name.Name))
				}
			}
		}
	}

	if !foundServer {
		errs = append(errs, "could not locate type Server struct in package server")
	}

	if len(errs) > 0 {
		for _, e := range errs {
			fmt.Println("PROMAX_FAIL:", e)
		}
		os.Exit(1)
	}
	fmt.Println("PROMAX_PASS: dexidp__dex-4929 Server struct and methods verified via go/ast")
}
PROMAX_GO_EOF

set +e
(cd /tmp && go run "$TMPGO")
rc=$?
set -e
echo "OMNIGRIL_EXIT_CODE=${rc}"
exit "$rc"

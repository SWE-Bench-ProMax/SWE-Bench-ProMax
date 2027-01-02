#!/bin/bash
set -euo pipefail
# Combined SWE-Bench-ProMax V2.1 audit suite for TheYahya__enola-50 (Part 1 + Part 2)
TMPD="$(mktemp -d /tmp/promax_v21_chain_XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT
cat > "$TMPD/part1.sh" <<'__PROMAX_PART1_EOF__'
#!/bin/bash
set -euo pipefail

# ---------------------------------------------------------------------------
# SWE-Bench-ProMax V2.1 additive enhancement check for TheYahya__enola-50 (go)
#
# Runs INSIDE the Docker container at /testbed, immediately after the official
# eval_script.sh has succeeded (build tree warm, --network none offline).
#
# Adopted items under test (black-box, backed by problem.md / base_commit):
#  1) status_code detector must NOT report "found" for a non-200 status just
#     because that status is absent from the configured errorCode list
#     (e.g. HTTP 500/403/503 with errorCode 404 -> not found).
#  2) RegexCheck validation must be applied with the configured pattern as the
#     pattern (no argument guessing): a username that does not match the site
#     pattern must produce StatusInvalid and must NOT be requested over HTTP.
# ---------------------------------------------------------------------------

export PATH="/usr/local/go/bin:${HOME:-/root}/.cargo/bin:${PATH}"
export GOFLAGS="${GOFLAGS:-}"
export GOTOOLCHAIN="${GOTOOLCHAIN:-local}"

cd /testbed

# Keep local test servers from being routed through host proxy settings.
export NO_PROXY="localhost,127.0.0.1,0.0.0.0,::1${NO_PROXY:+,$NO_PROXY}"
export no_proxy="localhost,127.0.0.1,0.0.0.0,::1${no_proxy:+,$no_proxy}"

ROOT_TEST="/testbed/enola_promax_v21_test.go"
CHK_TEST="/testbed/internal/checker/status_code_promax_v21_test.go"

cleanup() {
  rm -f "$ROOT_TEST" "$CHK_TEST"
}
trap cleanup EXIT

# --------------------------- unit level (detector) -------------------------
mkdir -p /testbed/internal/checker
cat > "$CHK_TEST" <<'EOF_CHK'
package checker

import (
	"net/http"
	"testing"
)

// A status code that is not 200 must never be reported as "found", even when
// the site configures an explicit error-code list that happens to omit it.
func TestStatusCodeDetectorNonErrorNon200PromaxV21(t *testing.T) {
	d := statusCodeDetector{}

	cases := []struct {
		name   string
		resp   Response
		target Target
		want   bool
	}{
		{
			name:   "server error with error codes configured",
			resp:   Response{StatusCode: http.StatusInternalServerError},
			target: Target{ErrorCodes: []int{404}},
			want:   false,
		},
		{
			name:   "forbidden with error codes configured",
			resp:   Response{StatusCode: http.StatusForbidden},
			target: Target{ErrorCodes: []int{404}},
			want:   false,
		},
		{
			name:   "service unavailable with multiple error codes configured",
			resp:   Response{StatusCode: http.StatusServiceUnavailable},
			target: Target{ErrorCodes: []int{404, 410}},
			want:   false,
		},
		{
			name:   "configured error code still not found",
			resp:   Response{StatusCode: http.StatusNotFound},
			target: Target{ErrorCodes: []int{404}},
			want:   false,
		},
		{
			name:   "ok with error codes configured is found",
			resp:   Response{StatusCode: http.StatusOK},
			target: Target{ErrorCodes: []int{404}},
			want:   true,
		},
	}

	for _, tc := range cases {
		tc := tc
		t.Run(tc.name, func(t *testing.T) {
			got, err := d.Detect(tc.resp, tc.target)
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if got != tc.want {
				t.Fatalf("Detect(status=%d, errorCodes=%v) = %v, want %v",
					tc.resp.StatusCode, tc.target.ErrorCodes, got, tc.want)
			}
		})
	}
}
EOF_CHK

# --------------------------- end-to-end (package enola) --------------------
cat > "$ROOT_TEST" <<'EOF_ROOT'
package enola

import (
	"context"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
)

func collectResultsPromaxV21(ch <-chan Result) []Result {
	var out []Result
	for r := range ch {
		out = append(out, r)
	}
	return out
}

// A 5xx response must not be reported as a found account merely because the
// configured errorCode list does not contain that status.
func TestCheckStatusCodeServerErrorNotFoundPromaxV21(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusServiceUnavailable)
	}))
	defer server.Close()

	data := map[string]Website{
		"TestSite": {
			ErrorType:  "status_code",
			URL:        server.URL + "/{}",
			ErrorCodes: []int{404},
		},
	}

	e, err := New(WithData(data), WithHTTPClient(server.Client()), WithConcurrency(1))
	if err != nil {
		t.Fatalf("New failed: %v", err)
	}

	ch, err := e.Check(context.Background(), "alice")
	if err != nil {
		t.Fatalf("Check failed: %v", err)
	}

	results := collectResultsPromaxV21(ch)
	if len(results) != 1 {
		t.Fatalf("got %d results, want 1", len(results))
	}
	if results[0].Found {
		t.Fatalf("HTTP 503 with errorCode [404] must not be reported as found, got %+v", results[0])
	}
}

// A 403 response must not be reported as found either.
func TestCheckStatusCodeForbiddenNotFoundPromaxV21(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusForbidden)
	}))
	defer server.Close()

	data := map[string]Website{
		"TestSite": {
			ErrorType:  "status_code",
			URL:        server.URL + "/{}",
			ErrorCodes: []int{404},
		},
	}

	e, err := New(WithData(data), WithHTTPClient(server.Client()), WithConcurrency(1))
	if err != nil {
		t.Fatalf("New failed: %v", err)
	}

	ch, err := e.Check(context.Background(), "alice")
	if err != nil {
		t.Fatalf("Check failed: %v", err)
	}

	results := collectResultsPromaxV21(ch)
	if len(results) != 1 {
		t.Fatalf("got %d results, want 1", len(results))
	}
	if results[0].Found {
		t.Fatalf("HTTP 403 with errorCode [404] must not be reported as found, got %+v", results[0])
	}
}

// The configured regexCheck pattern is the pattern: a username that does not
// match it is invalid and must never be requested over HTTP.
func TestCheckRegexCheckLiteralPatternPromaxV21(t *testing.T) {
	var requests int64
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		atomic.AddInt64(&requests, 1)
		w.WriteHeader(http.StatusOK)
	}))
	defer server.Close()

	data := map[string]Website{
		"TestSite": {
			ErrorType:  "status_code",
			URL:        server.URL + "/{}",
			RegexCheck: "alice",
		},
	}

	e, err := New(WithData(data), WithHTTPClient(server.Client()), WithConcurrency(1))
	if err != nil {
		t.Fatalf("New failed: %v", err)
	}

	ch, err := e.Check(context.Background(), "^a")
	if err != nil {
		t.Fatalf("Check failed: %v", err)
	}

	results := collectResultsPromaxV21(ch)
	if len(results) != 1 {
		t.Fatalf("got %d results, want 1", len(results))
	}
	if results[0].Status != StatusInvalid {
		t.Fatalf("username %q against pattern %q must be invalid, got %+v", "^a", "alice", results[0])
	}
	if results[0].Found {
		t.Fatalf("invalid username must not be reported as found, got %+v", results[0])
	}
	if n := atomic.LoadInt64(&requests); n != 0 {
		t.Fatalf("invalid username must not be requested over HTTP, got %d request(s)", n)
	}
}

// A username that does match the configured literal pattern is still probed.
func TestCheckRegexCheckLiteralPatternMatchesPromaxV21(t *testing.T) {
	var requests int64
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		atomic.AddInt64(&requests, 1)
		w.WriteHeader(http.StatusOK)
	}))
	defer server.Close()

	data := map[string]Website{
		"TestSite": {
			ErrorType:  "status_code",
			URL:        server.URL + "/{}",
			RegexCheck: "^[a-z]+$",
		},
	}

	e, err := New(WithData(data), WithHTTPClient(server.Client()), WithConcurrency(1))
	if err != nil {
		t.Fatalf("New failed: %v", err)
	}

	ch, err := e.Check(context.Background(), "alice")
	if err != nil {
		t.Fatalf("Check failed: %v", err)
	}

	results := collectResultsPromaxV21(ch)
	if len(results) != 1 {
		t.Fatalf("got %d results, want 1", len(results))
	}
	if !results[0].Found {
		t.Fatalf("valid username with HTTP 200 must be found, got %+v", results[0])
	}
	if n := atomic.LoadInt64(&requests); n != 1 {
		t.Fatalf("valid username should be probed exactly once, got %d request(s)", n)
	}
}
EOF_ROOT

echo "=== PROMAX V2.1 ENHANCED CHECK: go vet/build + tests ==="
set +e
go test -p 1 -count=1 -run 'PromaxV21' . ./internal/checker
rc=$?
set -e

echo "PROMAX_V21_EXIT_CODE=$rc"
if [ "$rc" -ne 0 ]; then
  echo "PROMAX_V21_RESULT=FAIL"
  exit "$rc"
fi

echo "PROMAX_V21_RESULT=PASS"
exit 0
__PROMAX_PART1_EOF__
cat > "$TMPD/part2.sh" <<'__PROMAX_PART2_EOF__'
#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive black-box check: TheYahya__enola-50 (Go)
# Verifies matchUsernameRegex uses (pattern, username) semantics consistently with CLI:
# 1) Empty regex pattern accepts any username (even when username looks like a regex)
# 2) Plain substring pattern matches a username containing it (catches reversed-arg heuristic)
set -euo pipefail
cd /testbed

for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done
export GOPROXY=off
export GOSUMDB=off

TEST_FILE="promax_r2_regex_test.go"
trap 'rm -f "/testbed/$TEST_FILE"' EXIT

cat > "/testbed/$TEST_FILE" <<'EOF_GO'
package enola

import "testing"

func TestPromaxR2MatchUsernameRegex(t *testing.T) {
	ok, err := matchUsernameRegex("", "^alice")
	if err != nil {
		t.Fatalf("empty regex pattern returned error: %v", err)
	}
	if !ok {
		t.Fatalf("empty regex pattern must accept any username, got false for username '^alice'")
	}

	ok, err = matchUsernameRegex("cat", "bobcat")
	if err != nil {
		t.Fatalf("pattern 'cat' returned error: %v", err)
	}
	if !ok {
		t.Fatalf("pattern 'cat' must match username 'bobcat', got false")
	}
}
EOF_GO

set +e
go test -count=1 -v -run '^TestPromaxR2MatchUsernameRegex$' .
rc=$?
set -e
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
__PROMAX_PART2_EOF__
chmod +x "$TMPD/part1.sh" "$TMPD/part2.sh"
bash "$TMPD/part1.sh"
bash "$TMPD/part2.sh"

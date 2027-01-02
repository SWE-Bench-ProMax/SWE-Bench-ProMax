#!/bin/bash
set -euo pipefail
cd /testbed

# Preserve runtime paths captured when the image was built (mirrors eval_script.sh).
for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    if [ -d "$extra" ]; then
        export PATH="$extra:$PATH"
    fi
done

FILE=libcaf_core/caf/serialization.test.cpp
MARKER='SCENARIO("binary serializer and deserializer handle vectors of booleans")'

grep -q "$MARKER" "$FILE" || { echo "ENHANCED_CHECK_SETUP_FAILED: marker missing"; exit 1; }

BACKUP="$(mktemp /tmp/promax_caf_ser_XXXXXX.cpp)"
cp "$FILE" "$BACKUP"
cleanup() {
  if [ -f "$BACKUP" ]; then
    cp "$BACKUP" "$FILE"
    rm -f "$BACKUP"
  fi
}
trap cleanup EXIT

# Additive, black-box test: a std::vector<bool> nested inside an inspected struct
# must also use the packed binary encoding (repo convention: builtin_inspect hook
# routes *every* inspection path, not just a direct apply()).
python3 - "$FILE" "$MARKER" <<'PYEOF'
import sys
path, marker = sys.argv[1], sys.argv[2]
src = open(path).read()
if 'enhanced_nested_flags' in src:
    sys.exit(0)
snippet = r'''
namespace {

struct enhanced_nested_flags {
  std::vector<bool> bits;
};

template <class Inspector>
bool inspect(Inspector& f, enhanced_nested_flags& x) {
  return f.object(x).fields(f.field("bits", x.bits));
}

} // namespace

SCENARIO("a vector of booleans nested in a struct is packed as well") {
  GIVEN("a binary serializer and a struct with a vector<bool> field") {
    auto sink = binary_serializer_wrapper{sys};
    WHEN("serializing the struct with 8 boolean values") {
      auto val = enhanced_nested_flags{std::vector<bool>{
        true, false, true, true, false, false, true, false}};
      check(sink.sink.apply(val));
      THEN("the nested boolean values are compressed, not one byte each") {
        // One varbyte size + one packed byte (+ at most one byte of framing).
        // The generic one-byte-per-bool path would need >= 9 bytes.
        check(sink.buffer.size() <= 3u);
        check_ne(sink.buffer.size(), 0u);
      }
      AND_THEN("deserializing the result produces the value again") {
        auto source = binary_deserializer{sink.buffer, &sink.codec};
        auto copy = enhanced_nested_flags{};
        check(source.apply(copy));
        check_eq(copy.bits, val.bits);
      }
    }
    WHEN("serializing the struct with 9 boolean values") {
      auto val = enhanced_nested_flags{std::vector<bool>{
        true, false, true, true, false, false, true, false, true}};
      check(sink.sink.apply(val));
      THEN("deserializing the result produces the value again") {
        auto source = binary_deserializer{sink.buffer, &sink.codec};
        auto copy = enhanced_nested_flags{};
        check(source.apply(copy));
        check_eq(copy.bits, val.bits);
      }
    }
  }
}

'''
src = src.replace(marker, snippet + marker, 1)
open(path, 'w').write(src)
PYEOF

if ! cmake --build build -j "${PROMAX_BUILD_JOBS:-4}" > /tmp/enh_build.log 2>&1; then
  tail -60 /tmp/enh_build.log
  echo "ENHANCED_CHECK_BUILD_FAILED"
  echo "OMNIGRIL_EXIT_CODE=1"
  exit 1
fi

set +e
ctest --test-dir build --output-on-failure -R 'serialization'
exit_code=$?
set -e

echo "OMNIGRIL_EXIT_CODE=${exit_code}"
exit $exit_code

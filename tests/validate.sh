#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OMARCHY_VALIDATOR="${OMARCHY_VALIDATOR:-/Users/medhatmohammed/Projects/omarchy/bin/omarchy-plugin-validate}"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

echo "==> 1. Checking Omarchy plugin manifest schema"
if [[ -x "$OMARCHY_VALIDATOR" ]]; then
  "$OMARCHY_VALIDATOR" "$REPO_DIR"
  echo "    omarchy-plugin-validate: OK"
fi

# Standalone manifest check (runs in CI where omarchy-plugin-validate is absent)
MANIFEST="$REPO_DIR/manifest.json"
[[ -f "$MANIFEST" ]] || fail "manifest.json missing"
jq -e '
  .schemaVersion == 1
  and (.id | type == "string" and length > 0 and (startswith("omarchy.") | not))
  and (.name | type == "string" and length > 0)
  and (.version | type == "string" and length > 0)
  and (.kinds | type == "array" and (index("overlay") != null) and (index("service") != null))
  and (.entryPoints.overlay == "Overlay.qml")
  and (.entryPoints.service == "Service.qml")
' "$MANIFEST" >/dev/null || fail "manifest.json failed schema checks"

[[ -f "$REPO_DIR/Overlay.qml" ]] || fail "Overlay.qml missing"
[[ -f "$REPO_DIR/Service.qml" ]] || fail "Service.qml missing"

echo "==> 2. Checking for forbidden symlinks"
SYMLINK="$(find "$REPO_DIR" -name .git -prune -o -type l -print -quit)"
[[ -z "$SYMLINK" ]] || fail "symlink found in plugin repo: $SYMLINK"

echo "==> 3. Linting QML files for Qt 6.12 & Omarchy 4.6 safety"
QML_FILES=()
while IFS= read -r f; do
  QML_FILES+=("$f")
done < <(find "$REPO_DIR" -name .git -prune -o -name '*.qml' -print)

[[ ${#QML_FILES[@]} -gt 0 ]] || fail "no QML files found"

for qml in "${QML_FILES[@]}"; do
  # Forbid bare Color. references (must always be Commons.Color.)
  if grep -En '(^|[^A-Za-z0-9_.])Color\.' "$qml"; then
    fail "bare Color. reference found in $qml — must use Commons.Color.*"
  fi

  # Ensure both qs.Commons imports are present
  grep -Eq '^import qs\.Commons$' "$qml" || fail "missing 'import qs.Commons' in $qml"
  grep -Eq '^import qs\.Commons as Commons$' "$qml" || fail "missing 'import qs.Commons as Commons' in $qml"

  # Ensure every Text item specifies textFormat: Text.PlainText
  python3 - "$qml" <<'PY'
import re, sys
path = sys.argv[1]
src = open(path, encoding="utf-8").read()
# Find each `Text { ... }` top-level or nested block by brace matching
for m in re.finditer(r'(?<![A-Za-z0-9_])Text\s*\{', src):
    start = m.end()
    depth = 1
    i = start
    while i < len(src) and depth > 0:
        if src[i] == '{':
            depth += 1
        elif src[i] == '}':
            depth -= 1
        i += 1
    block = src[start:i-1]
    if "textFormat: Text.PlainText" not in block:
        line = src[:m.start()].count("\n") + 1
        print(f"FAIL: Text block at {path}:{line} missing 'textFormat: Text.PlainText'", file=sys.stderr)
        sys.exit(1)
PY
done
echo "    QML lint: OK (${#QML_FILES[@]} files checked)"

echo "==> 4. Checking Python syntax"
python3 -m py_compile "$REPO_DIR/scripts/snapshot.py" "$REPO_DIR/scripts/restore.py" "$REPO_DIR/tests/test_stage.py"
echo "    Python syntax: OK"

echo "==> 5. Running Python unit test suite"
python3 -m unittest discover -s "$REPO_DIR/tests" -v

echo "==> All OmaStage validations passed!"

#!/bin/bash
# Re-emit the unique compiler/test errors in an xcodebuild log as GitHub
# workflow annotations. GitHub shows at most 10 error annotations per step,
# so the errors are also packed into one summary annotation (newlines encoded
# as %0A, as workflow commands require).
log="$1"; label="$2"
errors=$(grep -E "(error:|: error |XCTAssert|failed \()" "$log" \
  | sed -E "s|^.*/Journal/|Journal/|; s|^.*/Tests/|Tests/|" \
  | awk '!seen[$0]++' | head -n 60)
if [ -z "$errors" ]; then
  echo "::error title=$label failed::No compiler errors found; last lines: $(tail -n 15 "$log" | tr '\n' ' ' | sed 's/::/-/g' | tail -c 1500)"
  exit 0
fi
count=$(printf '%s\n' "$errors" | wc -l | tr -d ' ')
summary=$(printf '%s\n' "$errors" | sed 's/::/-/g; s/%/%25/g' | awk '{printf "%s%%0A", $0}')
echo "::error title=$label: $count error(s)::$summary"
printf '%s\n' "$errors" | head -n 9 | while IFS= read -r line; do
  echo "::error title=$label::$(printf '%s' "$line" | sed 's/::/-/g; s/%/%25/g')"
done

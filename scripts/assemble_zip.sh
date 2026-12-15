#!/usr/bin/env bash
# يُعيد بناء ملف مضغوط من نسخة المشروع الحالية.
# الاستخدام: bash assemble_zip.sh [output.zip]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUTPUT="${1:-$(dirname "$PROJECT_DIR")/offline-medical-assistant.zip}"

cd "$PROJECT_DIR"
rm -f "$OUTPUT"
zip -r "$OUTPUT" . \
  -x '*/.dart_tool/*' \
  -x '*/build/*' \
  -x '*/.flutter-plugins' \
  -x '*/.flutter-plugins-dependencies' \
  -x '*/.idea/*' \
  -x '*.iml'

echo "تم إنشاء: $OUTPUT"
unzip -l "$OUTPUT" | tail -3

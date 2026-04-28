#!/usr/bin/env bash
# Install textbook-kb-extract skill for Claude Code
set -e

SKILL_DIR="$HOME/.claude/skills"
SKILL_FILE="textbook-kb-extract.md"
SKILL_SRC="$(cd "$(dirname "$0")" && pwd)/skills/$SKILL_FILE"

mkdir -p "$SKILL_DIR"
cp "$SKILL_SRC" "$SKILL_DIR/$SKILL_FILE"
echo "✓ Installed: $SKILL_DIR/$SKILL_FILE"
echo ""
echo "Use it in any Claude Code session:"
echo "  /textbook-kb-extract"

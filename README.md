# textbook-kb-extract — Claude Code Skill

A [Claude Code](https://claude.ai/code) skill that extracts any textbook from a [Marker](https://github.com/VikParuchuri/marker)-generated JSON into a fully structured Knowledge Base.

Built and tested on NCERT textbooks (Class 10 Maths and Science), but works with **any structured PDF** that has been processed through Marker.

---

## What it does

Given a Marker JSON file, the skill guides Claude through a 7-phase pipeline:

| Phase | What happens |
|---|---|
| **0 — Orientation** | Collects inputs, reads your backend's node schema before touching any code |
| **1 — Source analysis** | Samples the Marker JSON to understand its specific structure |
| **2 — Chapter detection** | Auto-detects chapters from `CHAPTER N` headers, `N.1` first sections, splash pages |
| **3 — Content classification** | Builds full hierarchy: book → chapter → topic → subtopic → exercise → question / fundamental / table |
| **4 — Schema adaptation** | Maps logical fields to whatever your backend actually expects (not a rigid output format) |
| **5 — Implementation** | Creates or reuses extraction scripts; runs them |
| **6 — Image extraction** | Extracts embedded images, links them to correct nodes via 3-pass algorithm |
| **7 — Validation** | Hard checks: no broken parent refs, integer page types, no broken image links |

### Output

```
output/
├── content_tree.json      # Full nested hierarchy (for frontend rendering)
├── nodes.jsonl            # Flat list of all nodes (for backend ingestion)
├── image_index.json       # Image metadata + linked_node_ids
└── images/
    └── img_*.png          # Extracted figures/diagrams
```

### Handles automatically

- Books where chapter titles are inline (`CHAPTER 4 Carbon and its Compounds`)
- Books where titles follow the header (`CHAPTER 3` → next SectionHeader is the title)
- Books with no explicit chapter headers (detects from first `N.1` section)
- N.M topics and N.M.P subtopics (3-level section numbering)
- `Q U E S T I O N S` / `QUESTIONS` / `EXERCISES` exercise sections (science-style)
- `EXERCISE N.M` exercise sections (maths-style)
- Activities (science books) — accumulated as fundamentals with `[Activity N.M]` label
- Figure captions as both `Caption` blocks and `SectionHeader` figure labels
- Front matter detection (Preface, Foreword, Contents pages → skipped)
- Running page headers filtered from chapter title candidates

---

## Requirements

- [Claude Code](https://claude.ai/code) (CLI, desktop, or IDE extension)
- Python 3.8+ with `Pillow` (`pip install Pillow`) — needed for image extraction

---

## Installation

### Option 1 — Clone and install (recommended)

```bash
git clone https://github.com/jbhati305/claude-textbook-kb-skill.git
cd claude-textbook-kb-skill
bash install.sh
```

### Option 2 — One-liner (no clone needed)

```bash
mkdir -p ~/.claude/skills && curl -fsSL \
  https://raw.githubusercontent.com/jbhati305/claude-textbook-kb-skill/main/skills/textbook-kb-extract.md \
  -o ~/.claude/skills/textbook-kb-extract.md && \
  echo "✓ Installed textbook-kb-extract"
```

### Option 3 — Project-level (team sharing via git)

Copy the skill file into your project's `.claude/skills/` directory:

```bash
mkdir -p .claude/skills
cp path/to/claude-textbook-kb-skill/skills/textbook-kb-extract.md .claude/skills/
git add .claude/skills/textbook-kb-extract.md
git commit -m "add textbook-kb-extract Claude Code skill"
```

Team members get it automatically when they clone the repo. For global access, each person runs `install.sh` once.

### Verify installation

```bash
ls ~/.claude/skills/
# Should show: textbook-kb-extract.md
```

---

## Usage

Start a Claude Code session in your project directory and type:

```
/textbook-kb-extract
```

Claude will ask for (or auto-detect):
- Path to the Marker JSON file
- Output directory
- Backend schema (reads from existing code, or you paste it)
- Resource ID and book title

### Example

```
/textbook-kb-extract

I have ncert_c10_history.json and the backend uses this Pydantic model:
[paste model]

Output: output_history/
Resource ID: ncert_c10_history_claude
```

### With front matter skip

If your book has front matter pages (title page, preface, TOC) before chapter content:

```
/textbook-kb-extract

Book: ncert_c10_maths.json
Skip pages 45–58 (front matter)
Output: output_maths/
```

---

## How it adapts to your backend

The skill reads your backend schema **before** generating any output. It looks for:
- Existing `nodes.jsonl` in the project (parses first line)
- Pydantic models or TypeScript interfaces for KB nodes
- API contracts or README descriptions
- Or just asks you directly

This means it works whether your backend expects `node_id` or `id`, `page_start` or `startPage`, flat arrays or nested trees.

---

## Improving the skill

The skill file (`skills/textbook-kb-extract.md`) has an **Extension Points** section at the bottom. When you discover a better approach for any phase, document it there and open a PR.

Current known improvement areas:
- OCR on chapter title images (for books where titles are embedded in pictures)
- Difficulty tagging from question text patterns
- TOC-based chapter detection as fallback
- Cross-book topic linking for book series

---

## Tested on

| Book | Chapters | Topics | Questions | Images |
|---|---|---|---|---|
| NCERT Class 10 Maths | 14 | 55 | 250 | 186 |
| NCERT Class 10 Science | 13 | 52 + 101 subtopics | 300 | 203 |

---

## License

MIT

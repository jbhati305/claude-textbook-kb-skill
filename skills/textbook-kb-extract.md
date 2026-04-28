---
name: textbook-kb-extract
description: >
  Extract any textbook from a Marker-generated JSON into a structured Knowledge Base.
  Handles chapter auto-detection, full content hierarchy, image extraction and linking,
  and adapts output schema to match whatever backend the user is targeting.
  Works for NCERT, any educational textbook, or structured PDFs processed through Marker.
type: rigid
version: "1.0"
---

# Textbook KB Extraction Skill

## What This Skill Does

Given a **Marker-generated JSON** file (output of the Marker PDF→JSON tool), this skill:

1. Reads and understands the source JSON structure
2. **Discovers the backend's node schema** (from existing code, API specs, or asks you)
3. Auto-detects chapters, topics, subtopics, exercises, and questions
4. Extracts and links embedded images to their correct nodes
5. Produces `content_tree.json`, `nodes.jsonl`, and `image_index.json` with all `image_ids` populated

## When to Invoke

Invoke this skill when you have:
- A Marker JSON file (`.json`) from PDF extraction
- A place to write output (a directory)
- Optionally: a backend schema, Pydantic model, or existing node format to match

---

## PHASE 0 — Orientation (always do this first)

Before writing any code, collect the following. If any item is missing, ask the user.

**A. Source files**
- Path to the Marker JSON (e.g., `ncert_c10_science.json`)
- Path to a meta JSON if available (often has TOC data)
- Output directory (e.g., `output_science/`)
- A short `resource_id` for this book (e.g., `ncert_c10_science_claude`)
- The book's display title

**B. Backend schema** — read ONE of the following to understand required node fields:
- Any existing `nodes.jsonl` in the project (parse first line to see fields)
- Any Pydantic model or TypeScript interface for a KB node
- Any API contract or README that describes the node format
- If nothing exists, ask the user: "What fields does a node need?"

The minimum fields almost always needed:
```
node_id, parent_id, resource_id, resource_version_id, node_type,
title, text, page_start (int), page_end (int), bbox, order_index,
children_ids, metadata, image_ids
```

Note any extra fields the backend requires or any fields with different names.
**Never hardcode `page_start` as a string** — backends always expect integers.

**C. Marker JSON structure** — sample 3–5 pages to understand:
- Block types present: `SectionHeader`, `Text`, `ListGroup`, `ListItem`, `Figure`, `Picture`, `Table`, `Caption`, `Equation`, `Form`, `PictureGroup`, `FigureGroup`, `PageHeader`, `PageFooter`
- Whether block IDs follow `/page/N/Type/M` format
- Whether images are embedded as base64 in an `images` dict on Figure/Picture blocks
- Whether the JSON has a top-level `children` array of page objects

---

## PHASE 1 — Source Structure Analysis

Run a quick Python analysis of the source JSON:

```python
# Paste and run this to understand the book
import json, re
from collections import Counter

with open('YOUR_BOOK.json') as f:
    src = json.load(f)

pages = src['children']
page_map = {int(pg['id'].split('/page/')[1].split('/')[0]): pg for pg in pages}
print(f"Total pages: {len(page_map)}, range: {min(page_map)}-{max(page_map)}")

# Block type distribution
btypes = Counter()
for pg in list(page_map.values())[:30]:
    for blk in pg.get('children', []):
        btypes[blk.get('block_type', '?')] += 1
print("Block types:", dict(btypes.most_common(15)))

# SectionHeader sample (crucial for chapter/section detection)
def h2t(html):
    if not html: return ''
    import re
    from html.parser import HTMLParser
    class S(HTMLParser):
        def __init__(self): super().__init__(); self.parts=[]
        def handle_data(self,d): self.parts.append(d)
        def get(self): return re.sub(r'\s+', ' ', ' '.join(self.parts)).strip()
    p = S(); p.feed(html); return p.get()

print("\nSectionHeaders across all pages (first 60 unique):")
seen = set()
for pid in sorted(page_map.keys()):
    for blk in page_map[pid].get('children', []):
        if blk.get('block_type') == 'SectionHeader':
            t = h2t(blk.get('html','') or '')
            if t and t not in seen:
                seen.add(t)
                print(f"  p{pid}: {t[:80]}")
                if len(seen) >= 60: break
    if len(seen) >= 60: break
```

From this output, identify:
- **Chapter markers**: `CHAPTER N`, `Chapter N`, ALL-CAPS standalone headers, or lone `[Text] N` blocks
- **Section numbering style**: `N.M`, `N.M.P` (3-level), `A1.M` (appendix)
- **Exercise markers**: `EXERCISE N.M`, `Q U E S T I O N S`, `QUESTIONS`, `EXERCISES`, `E X E R C I S E S`
- **Activity blocks**: `Activity N.M` (science-style books)
- **Answer/appendix sections**: pages with answers, hints, appendix content before ch1

---

## PHASE 2 — Chapter Detection Algorithm

### Build `detect_chapters(page_map)` with these rules (in order):

**Rule 1 — Explicit CHAPTER headers** (e.g., `CHAPTER 3`, `CHAPTER 4 Carbon and its Compounds`):
- Match `^CHAPTER\s+(\d+)\s*(.*)`
- Record page as chapter start, inline text as title if present
- If no inline title, the NEXT eligible SectionHeader on the same page is the title

**Rule 2 — First `N.1` section per chapter** (both maths and science style):
- Match `^(\d+)\.1\b` in SectionHeaders
- Chapter N starts on this page, or on the previous page if that page had a lone `[Text] N` block
- **Critical**: `prev_lone_num` must persist ACROSS pages (not reset per page), so a lone "[Text] 5" on page 106 and "5.1 Introduction" on page 107 correctly places ch5 at page 106

**Rule 3 — Chapter title extraction** (scan window from chapter start to first N.1):
- Collect SectionHeaders that are NOT: `N.M`, `N.M.P`, exercise keywords, activity headers, example/solution markers, figure captions, structural headers (Do You Know, Note, Carry out, etc.)
- Running headers look like `"Title 183"` (short text + page number). Filter them: if text ends with `\s+\d{1,3}$` and has ≤ 2 words before the number, it's a running header. If it has ≥ 3 words before the number (e.g., `"Surface Areas and Volumes 12"`), it's a chapter title with the chapter number appended — strip the trailing number.
- ALL-CAPS titles → convert to Title Case

**Rule 4 — Front matter**:
- If ch1 starts at page ≤ 5: extend ch1 back to page 0 (intro splash pages belong to ch1)
- If ch1 starts at page > 5: scan pages 0..ch1_start for front-matter keywords (Preface, Foreword, Contents, Acknowledgements) → mark those pages as skip

**Chapter page ranges**: end of chapter N = start of chapter N+1 minus 1. Last chapter ends at max page.

---

## PHASE 3 — Node Hierarchy and Content Classification

### Hierarchy rules:
```
book
  chapter          ← one per detected chapter
    topic          ← SectionHeader matching N.M (2-level numbered)
      subtopic     ← SectionHeader matching N.M.P (3-level numbered)
        exercise   ← EXERCISE N.M / Q U E S T I O N S / EXERCISES / QUESTIONS
          question ← numbered list items inside exercise context
          fundamental ← non-question content inside exercise (instructions)
        example    ← "Example N:" header
          solution ← "Solution:" header
        table      ← Table/TableGroup blocks
        fundamental← all other text, equations, activity steps
```

The current context at any time is: `cur_topic → cur_subtopic → cur_exercise / cur_example → cur_solution`

### Block type handling:

| Block type | Action |
|---|---|
| `SectionHeader` matching `N.M.P` | Open subtopic node |
| `SectionHeader` matching `N.M` | Open topic node (clears subtopic) |
| `SectionHeader` matching `CHAPTER N` | Skip (already processed in detection) |
| `EXERCISE N.M` or questions/exercises keyword | Open exercise node under current context |
| `SectionHeader` matching `Example N:` | Open example node |
| `SectionHeader/Text` matching `Solution:` | Open solution node |
| `SectionHeader` matching `Activity N.M` | Set `in_activity=True`, prepend `[Activity N.M]` to next tbuf item |
| `SectionHeader` matching `What you have learnt / Summary / Key Terms` | Set `in_skip=True` — skip until next structural header |
| `ListGroup` | Expand to individual `ListItem` blocks |
| `PictureGroup/FigureGroup` | Emit as single Picture block with caption |
| `Table/TableGroup` | Collect all cell text recursively (join with ` \| `), emit as `table` node |
| `Form` | Same as Table — collect all cell text |
| `PageHeader/PageFooter` | Skip always |
| `Text/Equation/Picture` | Accumulate in `tbuf`, flush to `fundamental` when context changes |

### Junk detection (skip these):
- Bare page numbers: `^\d{1,3}$`
- Running headers: text matching chapter name + page number (`Title 183`)
- Empty or < 2 char text

### Exercise question detection (inside exercise context):
- `ListItem` or `Text` starting with `^\d+\s*[.)]` → new question; flush previous question
- Continuation/sub-parts → append to current question buffer
- Non-numbered content inside exercise → `fundamental`

### Index counters:
Each node type has an `order_index` counter relative to its parent. Flush text buffers before opening any new structural node. Always flush before chapter end.

---

## PHASE 4 — Node Schema Adaptation

Use the schema discovered in Phase 0. Map these logical fields to whatever names the backend uses:

| Logical field | Common backend names |
|---|---|
| `node_id` | `id`, `node_id`, `uid` |
| `parent_id` | `parent_id`, `parent`, `parentId` |
| `node_type` | `type`, `node_type`, `kind` |
| `page_start` | **must be `int`**, never a block ID string |
| `page_end` | **must be `int`** |
| `resource_id` | `resource_id`, `bookId`, `source` |
| `image_ids` | `images`, `image_ids`, `figures` |

If the backend schema has fields not covered here (e.g., `difficulty`, `tags`, `subject`), add them to the `metadata` dict or as top-level fields based on what the schema requires.

Generate `node_id` as `{node_type}_{counter:04d}` unless the schema specifies a different format (UUID, slug, etc.).

---

## PHASE 5 — Implementation

Check if `{out_dir}/../ncert_extract.py` (or a similarly-named script) exists and implements the above algorithm correctly. Verify by checking for:
- `detect_chapters()` function
- `build_chapter()` function handling all block types
- Output writing to `content_tree.json` and `nodes.jsonl`

**If the script exists and is correct**: run it with appropriate arguments.

**If the script is missing or incomplete**: create `ncert_extract.py` (or `textbook_extract.py` for a non-NCERT book) implementing the full algorithm from Phases 2–4. Key implementation notes:

- Use `html.parser.HTMLParser` to strip HTML tags from block text
- Deduplicate block content by block_id (not by text prefix)
- `merge_bbox(bboxes)` = `[min(x0), min(y0), max(x1), max(y1)]` over all blocks in a node
- `has_formula(text)` = search for `\\[a-zA-Z]`, `^`, `\frac`, `\sqrt` etc.
- The `children` list in tree nodes must be removed when writing `nodes.jsonl` (keep `children_ids` only)

Run the script and capture its output. Check for any errors or warnings.

---

## PHASE 6 — Image Extraction

Check if an image extractor script exists. If not, create one. The algorithm:

### Extraction (correct deduplication):
```
extracted = {}   # block_id → record (not b64 prefix — all JPEGs share the same header)

scan(block, page_idx, parent_caption=''):
  - If block has Caption child, use its text as caption
  - If block is Figure/Picture with images dict:
      for each img_bid, b64 in images.items():
          if img_bid not in extracted: add it (don't overwrite)
  - Recurse into children, passing caption downward

scan_page_level(page, page_idx):
  - For standalone Figure/Picture blocks:
      Check adjacent siblings (delta ±1, +2) for Caption blocks
      Also check for SectionHeaders matching "Fig(ure)?\.?\s*\d+\.\d+" as captions
  - Update caption on existing extracted record if it had none
```

Skip pages in `skip_pages` set (front matter).

### Save as PNG:
- `image_id = f"img_{safe_block_id}"` where safe = `re.sub(r'[^a-zA-Z0-9_-]', '_', block_id)`
- Save to `{out_dir}/images/{image_id}.png`
- Warn and skip if PIL can't open the image

### Three-pass linking:

**Pass 1 — Exact figure-number match** (highest priority):
- Build `fig_to_img`: caption matching `^Fig(?:ure)?\.?\s*(\d+\.\d+)` → image_id
- For each node: scan its text+title for `\b(?:Fig\.?|Figure)\s*(\d+\.\d+)` references
- If the referenced fig_num has a matching image, add image_id to node's `image_ids`

**Pass 2 — Proximity linking** (for images with no caption match):
- If image is still unlinked: find best node on same page
- Priority: question(6) > example(5) > solution(4) > exercise(3) > fundamental(2) > topic(1) > chapter(0)
- Exclude `answer_key`, `book`, `chapter` type nodes

**Pass 3 — Remove stale links**:
- For each image with a resolved fig_num caption:
  - If it's linked to a node whose text does NOT reference that fig_num → remove the link
  - This removes incorrect proximity links for captioned figures

### Write outputs:
- Update `image_ids` on all nodes in `nodes.jsonl`
- Patch `image_ids` into `content_tree.json` by matching `node_id`
- Write `image_index.json`: array of `{image_id, source_block_id, page, bbox, caption_text, linked_node_ids}`

---

## PHASE 7 — Validation

Run these checks and fix any failures before declaring success:

```python
# Load outputs
with open(f'{out_dir}/nodes.jsonl') as f:
    nodes = [json.loads(l) for l in f]

ids = {n['node_id'] for n in nodes}

# 1. No broken parent refs
broken_parents = [n for n in nodes if n['parent_id'] and n['parent_id'] not in ids]
assert not broken_parents, f"{len(broken_parents)} nodes have missing parents"

# 2. No broken children refs  
broken_children = [cid for n in nodes for cid in n['children_ids'] if cid not in ids]
assert not broken_children, f"{len(broken_children)} broken children refs"

# 3. page_start and page_end are integers
bad_pages = [n for n in nodes if not isinstance(n['page_start'], int)]
assert not bad_pages, f"{len(bad_pages)} nodes with non-integer page_start"

# 4. No broken image refs
import os
all_pngs = {f.replace('.png','') for f in os.listdir(f'{out_dir}/images') if f.endswith('.png')}
broken_imgs = [iid for n in nodes for iid in n.get('image_ids',[]) if iid not in all_pngs]
assert not broken_imgs, f"{len(broken_imgs)} broken image refs"

# 5. Node counts are reasonable (sanity check)
from collections import Counter
counts = Counter(n['node_type'] for n in nodes)
print("Node counts:", dict(counts))
# Expected for a 200-300 page textbook: chapters 5-20, topics 30-100, questions 100-500
```

Also spot-check content quality:
- Pick one chapter, print its tree 3 levels deep — does the structure match the book?
- Check 3–5 exercise nodes — do they have numbered questions as children?
- Check 2–3 nodes that reference "Fig. N.M" in their text — do their `image_ids` contain the right image?

---

## Edge Cases and Known Patterns

### Books with pre-chapter content (maths-style):
Some books have appendices or answer sections BEFORE chapter 1. These pages are not assigned to any chapter in auto-detection and are therefore skipped. If you need them, you can manually define those chapters:
```python
extra_chapters = [
    ('A1', 'Appendix Title', 0, 20, {'is_appendix': True}),
    ('ANS', 'Answers/Hints', 21, 44, {'is_answers': True}),
]
```
Answer-section nodes use type `answer_key` instead of `fundamental`.

### Books where chapter titles don't appear as text:
NCERT science chapters 1, 2, 5, 6, 7, 11 have their titles embedded as images in the PDF. Marker doesn't extract image text, so these chapters fall back to "Chapter N". This is expected — it's a Marker limitation, not a bug. Future improvement: run OCR on those image blocks.

### Exercise questions not numbered:
Some books use unnumbered bullet lists inside exercises. In that case, treat each `ListItem` inside an exercise context as a separate question (no `RE_Q_NUM.match` check needed).

### Multi-column pages:
Marker usually handles reading order for multi-column layouts, but occasionally gets it wrong. If content seems out of order, check the `polygon` field on blocks for y-position ordering.

### Equations:
Marker extracts equations as LaTeX in `Equation` blocks. Treat them as `Text` blocks — accumulate into fundamentals. Set `contains_formula: true` in metadata for nodes that contain any LaTeX markers (`\\`, `^`, `_`, `\frac`, etc.).

---

## Extension Points (how to improve this skill)

These are known areas for improvement. When you extend the skill, update this section:

### Image quality
- **OCR on chapter title images**: When a chapter title appears as a Picture block (not extracted text), run OCR on that image to get the title string.
- **Better caption matching for SectionHeader captions**: Currently we check `FigureGroup/PictureGroup` adjacency; we could also look at the `polygon` (y-position) to match the nearest figure.

### Content classification
- **Difficulty tagging**: Scan question text for keywords (★, "Hard", "(HOTS)") to add difficulty metadata.
- **Topic tagging**: Use the parent topic/subtopic chain to auto-generate topic tags on question nodes.
- **Formula extraction**: For `Equation` blocks, parse the LaTeX to identify equation type (linear, quadratic, trigonometric) and add to metadata.

### Chapter detection
- **TOC-based detection**: Use the `table_of_contents` from the meta JSON as a fallback when SectionHeader detection fails. TOC entries have `page_id` and `title`.
- **OCR-based chapter detection**: For books where chapter titles are images, use a vision model to read the title image.

### Multi-book support
- **Series detection**: If processing multiple books in a series, maintain consistent `resource_id` namespacing and cross-link related topics.

### Schema evolution
- When the backend schema changes, update Phase 4 (Node Schema Adaptation) and re-run on a sample chapter to verify output before full run.

---

## Quick Reference — Key Regex Patterns

```python
RE_CHAPTER_HDR = re.compile(r'^CHAPTER\s+(\d+)\s*(.*)', re.I)
RE_SUBTOPIC    = re.compile(r'^([A-Z]?\d+)\.(\d+)\.(\d+)\b\s+\S')   # N.M.P
RE_TOPIC       = re.compile(r'^([A-Z]?\d+)\.(\d+)\b\s+\S')           # N.M (not N.M.P)
RE_EXERCISE_KW = re.compile(r'^EXERCISE\s+(\d+\.\d+|A\d+\.\d+)', re.I)
RE_EXAMPLE     = re.compile(r'^Example\s+\d+\s*:', re.I)
RE_SOLUTION    = re.compile(r'^(Solution|Alternative Solution)\s*:?\s*$', re.I)
RE_ACTIVITY    = re.compile(r'^Activity\s+[\d.]+', re.I)
RE_Q_NUM       = re.compile(r'^(\d+)\s*[.\)]')
FIG_RE         = re.compile(r'\b(?:Fig\.?|Figure)\s*(\d+\.\d+)', re.I)
FIG_CAP_RE     = re.compile(r'^Fig(?:ure)?\.?\s*(\d+\.\d+)', re.I)

def is_exercise_section(text):
    return re.sub(r'\s+', '', text).upper() in (
        'QUESTIONS', 'QUESTION', 'EXERCISES', 'EXERCISE'
    )

def is_summary_section(text):
    return bool(re.match(
        r'^(What you have learnt|Key Terms|Key Points|Summary)\s*$', text, re.I
    ))
```

---

## Installation

### For this project (team-shared via git):
The skill is already at `.claude/skills/textbook-kb-extract.md` in the repo.
Invoke with: `/textbook-kb-extract`

### For global access (available in all your Claude Code sessions):
```bash
cp .claude/skills/textbook-kb-extract.md ~/.claude/skills/textbook-kb-extract.md
```

### For team members to install globally:
```bash
# From the repo root
cp .claude/skills/textbook-kb-extract.md ~/.claude/skills/
```

Or add to team onboarding docs: "Copy `.claude/skills/textbook-kb-extract.md` to `~/.claude/skills/` to get the textbook extraction skill globally."

---

## Example Invocation

```
User: /textbook-kb-extract

I have `ncert_c10_history.json` (Marker JSON) and the backend uses this node schema:
[paste Pydantic model or existing nodes.jsonl line]

Output should go to `output_history/`.
Resource ID: ncert_c10_history_claude
```

Claude will then run all 7 phases automatically, adapting to the provided schema.

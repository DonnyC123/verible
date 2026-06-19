# Spec: `alignment_group_boundary=double-blank-lines`

## Summary

Add a new value, `double-blank-lines`, to the `--alignment_group_boundary`
formatter option. It breaks alignment groups only when **two or more**
consecutive blank lines separate blocks — a single blank line keeps adjacent
declarations in the same aligned group.

## Motivation / Problem Statement

`--alignment_group_boundary` controls what breaks alignment groups for module
items, statements, and class items. Today the blank-line behavior is binary:

- `none` (default) — blank lines never break a group. All consecutive
  declarations form one group. If that group, once aligned, would exceed the
  column limit (default 100), Verible abandons alignment for the whole group and
  leaves it flush-left.
- `blank-lines` — **any single** blank line breaks a group.

There is no middle ground. Concretely, formatting
`ethernet_assembler/rtl/nic_global_pkg.sv`:

- With `none`, all the `localparam`s collapse into one oversized group that
  overflows 100 cols → nothing aligns.
- With `blank-lines`, every single blank line splits the groups — more
  aggressively than desired when blank lines are used for light visual spacing
  between related declarations.

The wanted behavior: keep related blocks aligned together across a single blank
line, but start a fresh alignment group at a larger (double) blank-line break.

## Desired Behavior

```
--alignment_group_boundary=double-blank-lines
```

- A **single** blank line between two blocks does **not** break the group.
- **Two or more** consecutive blank lines **do** break the group.

Example under `double-blank-lines`:

```systemverilog
localparam int A   = 1;
localparam int BBB = 2;
                          // single blank line above: SAME group, still aligned
localparam int CC  = 3;
localparam int D   = 4;


                          // double blank line above: NEW group below
localparam logic [7:0] E = 8'h0;
```

Under the existing `blank-lines`, the single blank line would have split
`A`/`BBB` from `CC`/`D` into two independently aligned groups. Under
`double-blank-lines` they remain one group; only the double blank line splits.

## Key Finding (feasibility — verified in `~/verible`)

The blank-line count is already computed; it is just collapsed to a boolean and
discarded.

`verible/common/formatting/token-partition-tree.cc`,
`BlankLineSeparatorDetector::operator()` (~lines 179–208) computes:

```cpp
const bool new_bound = std::count(gap.begin(), gap.end(), '\n') >= 2;
```

The gap is the text between two adjacent partitions. Newline mapping:

| newlines in gap | meaning                | breaks under          |
| --------------- | ---------------------- | --------------------- |
| 1               | adjacent lines, no gap | (never)               |
| 2               | exactly 1 blank line   | `blank-lines`         |
| 3               | 2 blank lines          | `double-blank-lines`  |

Because the detector returns only `bool`, the count is lost above this point.
The fix is to thread a small integer threshold down to this one comparison. The
rule generalizes to:

> break when `newline_count >= min_blank_lines + 1`

with `min_blank_lines = 1` for `blank-lines` and `2` for `double-blank-lines`.

## Implementation Plan

### 1. Thread a threshold through the blank-line splitter (`common/formatting`)

Files: `verible/common/formatting/token-partition-tree.{h,cc}`

- `BlankLineSeparatorDetector`: add an `int min_blank_lines_` member (ctor arg);
  change the comparison from `>= 2` to `>= min_blank_lines_ + 1`.
- `PartitionTokenPartitionRangesAtBlankLines(bounds)` (~210–226): add an
  `int min_blank_lines` parameter; forward it to the detector.
- `GetSubpartitionsBetweenBlankLines(bounds, int min_blank_lines = 1)`
  (~228–247): add the **defaulted** parameter and forward it. Defaulting to `1`
  keeps every existing caller byte-for-byte unchanged — notably
  `GetSubpartitionsBetweenBlankLinesSingleTag` (`common/formatting/align.cc`
  ~1319), used by the always-split `PartitionBetweenBlankLines` path for
  ports / structs / case items / etc. Update the header declaration
  (`token-partition-tree.h` ~106–110) to match.

### 2. Add the enum value (`verilog/formatting`)

File: `verible/verilog/formatting/format-style.h`

- Add `kDoubleBlankLines` to `enum class AlignmentGroupBoundary` (after
  `kBlankLines`) with a doc comment.

### 3. Register the flag value + parse name (`verilog/formatting`)

File: `verible/verilog/formatting/format-style-init.cc`

- Add `{"double-blank-lines", AlignmentGroupBoundary::kDoubleBlankLines}` to
  `AlignmentGroupBoundaryNameMap()`.
- Extend the `--alignment_group_boundary` flag help string to list
  `double-blank-lines`.

### 4. Honor the new value in the boundary logic (`verilog/formatting`)

File: `verible/verilog/formatting/align.cc`

- `BlankLinesBreakGroups(b)` (~134–137): also return `true` for
  `kDoubleBlankLines`, so the pre-split branch is taken.
- `ExtractAlignablePartitionGroupsWithBoundary` (~1681–1703): the only site that
  must vary the threshold. Compute
  `const int min_blank_lines = (vstyle.alignment_group_boundary == AlignmentGroupBoundary::kDoubleBlankLines) ? 2 : 1;`
  and pass it to `GetSubpartitionsBetweenBlankLines(full_range, min_blank_lines)`
  (~1694). All other callers keep the default of `1`.

### 5. Docs

File: `verible/verilog/tools/formatter/README.md` — add `double-blank-lines` to
the documented `--alignment_group_boundary` values (mirror the existing list).

## Scope / Decisions

- **In scope:** the standalone `double-blank-lines` value only.
- **Out of scope (possible future additions):**
  - a combined `double-blank-lines-and-separator-comments` value;
  - a fully general `--alignment_group_blank_line_threshold=N` numeric knob.
  The threaded-int design above makes the numeric knob a trivial future
  extension, but this spec implements only the named value requested.
- Default behavior is unchanged (`kNone` stays default); existing `blank-lines`
  semantics are untouched (threshold stays 1).

## Acceptance Criteria

- `--alignment_group_boundary=double-blank-lines` parses and is documented.
- Two aligned blocks separated by ONE blank line align as a **single** group.
- Two aligned blocks separated by TWO (or more) blank lines align as **separate**
  groups.
- `--alignment_group_boundary=blank-lines` still splits on a single blank line
  (no regression); `none` and the `*separator-comments` modes are unchanged.
- All existing callers of `GetSubpartitionsBetweenBlankLines` behave identically
  (default threshold `1`).

## Critical Files to Modify

- `verible/common/formatting/token-partition-tree.cc` (detector + 2 helpers)
- `verible/common/formatting/token-partition-tree.h` (declaration default param)
- `verible/verilog/formatting/format-style.h` (enum value)
- `verible/verilog/formatting/format-style-init.cc` (name map + flag help)
- `verible/verilog/formatting/align.cc` (`BlankLinesBreakGroups` + threshold at
  the boundary call site)
- `verible/verilog/tools/formatter/README.md` (docs)

## Tests

- **Unit (common):** `verible/common/formatting/token-partition-tree_test.cc` —
  add cases for `GetSubpartitionsBetweenBlankLines(range, /*min_blank_lines=*/2)`:
  a single blank line does NOT split; a double blank line DOES split; and the
  default arg (`=1`) reproduces existing behavior.
- **Formatter end-to-end:** `verible/verilog/formatting/formatter_test.cc` —
  mirror the existing `alignment_group_boundary` tests. With
  `alignment_group_boundary=double-blank-lines`:
  1. two param blocks separated by ONE blank line align as a single group;
  2. two param blocks separated by TWO blank lines align as two separate groups;
  3. `blank-lines` still splits on a single blank line (no regression).
- Re-run the full `formatter_test` to confirm no regressions in other boundary
  modes.

## Building & Running

This checkout needs extra macOS build flags (pre-existing abseil
aligned-allocation issue):

```
--macos_minimum_os=11.0 --copt=-faligned-allocation --host_copt=-faligned-allocation
```

1. Build:
   ```
   bazel build --macos_minimum_os=11.0 --copt=-faligned-allocation --host_copt=-faligned-allocation \
     //verible/verilog/tools/formatter:verible-verilog-format
   ```
2. Smoke test on a file mixing single and double blank-line separation: confirm
   a single blank line keeps blocks aligned together while a double blank line
   splits them.
3. Tests:
   ```
   bazel test --macos_minimum_os=11.0 --copt=-faligned-allocation --host_copt=-faligned-allocation \
     //verible/verilog/formatting:formatter_test //verible/common/formatting:token-partition-tree_test
   ```
4. Optional real-world check: format `nic_global_pkg.sv` and confirm grouping
   matches intent.

## Local Integration (after the value exists)

Swap the boundary value in the conform.nvim args in
`~/.config/nvim/lua/plugins/verible.lua`:

```lua
"--alignment_group_boundary=double-blank-lines",
```
(replacing the current `--alignment_group_boundary=blank-lines`), and reinstall
the rebuilt binary to `~/.local/bin/verible-verilog-format`.

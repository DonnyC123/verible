# Spec: Parameter/Localparam Declaration Alignment in Verible

## Summary

Add a new formatter alignment group to Verible so that consecutive
`parameter` / `localparam` declarations (in package bodies, module bodies, and
other declaration contexts) get their columns aligned — the same way
`logic`/`wire` net/variable declarations already do.

Today Verible has **no alignment support whatsoever** for `parameter` /
`localparam` declarations. No flag, in any combination, aligns them, and any
hand-applied alignment is actively stripped on the next format pass.

## Motivation / Problem Statement

Given this source:

```systemverilog
package median_filter_pkg;
  localparam int KERNEL_LEN = 2;
  localparam logic PIXEL_W = 1;
endpackage
```

We want **three** columns aligned: the type, the name, and the `=`:

```systemverilog
package median_filter_pkg;
  localparam int   KERNEL_LEN = 2;
  localparam logic PIXEL_W    = 1;
endpackage
```

Note the type column is left-aligned and padded to the widest type in the group
(`logic`), which makes the names line up, which in turn makes the `=` line up.
It is not enough to align only the `=` — the **types must line up too**.

This is purely cosmetic but matters for readability of parameter blocks, which
are common at the top of packages and modules.

## Scope: both `parameter` and `localparam`, via one node

In the SystemVerilog grammar both `parameter` and `localparam` declarations
parse to the **same** CST node, `kParamDeclaration` (confirmed in
`verible/verilog/CST/verilog-nonterminals.h`); they differ only by the leading
keyword token (`parameter` vs `localparam`). Therefore:

- A single alignment handler keyed on `kParamDeclaration` covers **both**
  keywords — no separate `parameter`/`localparam` logic is needed.
- The single new flag `--parameter_declarations_alignment` governs both.
- Per edge case 1 below, the keyword token itself is **not** padded (the two
  keywords differ in width); alignment starts at the type column, so a run that
  mixes `parameter` and `localparam` still aligns its type/name/`=` columns
  cleanly.

This is the intended behavior: implementing "for parameter" inherently
implements it for localparam too, because they are the same node.

## Current Behavior (investigated, not assumed)

Tested with `verible-verilog-format` `v0.0-4080-ga0a8d8eb`
(built 2026-06-18) on macOS.

1. **Setting all 11 existing alignment flags to `align` does nothing** to
   `localparam` lines:

   ```
   --assignment_statement_alignment=align
   --case_items_alignment=align
   --class_member_variable_alignment=align
   --distribution_items_alignment=align
   --enum_assignment_statement_alignment=align
   --formal_parameters_alignment=align
   --module_net_variable_alignment=align
   --named_parameter_alignment=align
   --named_port_alignment=align
   --port_declarations_alignment=align
   --struct_union_members_alignment=align
   ```

   → localparams remain flush-left.

2. **The flags do work** — `--module_net_variable_alignment=align` correctly
   aligns `logic`/`wire` declarations sitting right next to the unaligned
   localparams. This isolates the gap to parameter declarations specifically;
   it is not a config or `infer`-policy issue.

3. **Hand-alignment is destroyed.** Feeding pre-aligned localparams back
   through the formatter collapses the padding to a single space around `=`.

### Existing flags and what they cover (none cover this case)

| Flag                                  | Covers                                          |
| ------------------------------------- | ----------------------------------------------- |
| `--port_declarations_alignment`       | Module ANSI port list declarations              |
| `--formal_parameters_alignment`       | `#(...)` formal parameter port list in a header |
| `--named_parameter_alignment`         | `.WIDTH(8)` named actuals at instantiation      |
| `--named_port_alignment`              | `.clk(clk)` named port connections              |
| `--module_net_variable_alignment`     | `logic`/`wire`/`reg` net & variable decls       |
| `--class_member_variable_alignment`   | Class member variables                          |
| `--struct_union_members_alignment`    | `struct`/`union` members                        |
| `--assignment_statement_alignment`    | Procedural/continuous assignment statements     |
| `--enum_assignment_statement_alignment` | Enum member assignments                       |
| `--case_items_alignment`              | `case` items                                    |
| `--distribution_items_alignment`      | Constraint `dist` items                          |

There is **no** group for stand-alone `parameter` / `localparam` *declarations*
in a body/package. (`formal_parameters` only handles the parameter *port list*
inside a module header `#( ... )`, not declarations in the body.)

## Desired Behavior

### New flag

Add a policy flag consistent with the existing ones:

```
--parameter_declarations_alignment={align,flush-left,preserve,infer}
  default: infer
```

- `align` — pad to align columns across a contiguous group.
- `flush-left` — single space between tokens (current behavior).
- `preserve` — keep input spacing as-is.
- `infer` — decide per-group from input spacing (matches the global default of
  the other groups).

### What "a group" is

A maximal run of consecutive parameter/localparam declaration statements with
no group-breaking boundary between them. Group boundaries follow the existing
`--alignment_group_boundary` semantics (blank lines, comments, and dissimilar
statements break the run). Example: a blank line splits two aligned blocks that
align independently.

### Columns to align

For a declaration of the general form:

```
<keyword> <type?> <packed_dim?> <name> <unpacked_dim?> = <value> ;
```

align these column boundaries within a group:

1. **Type column** — left-aligned, padded to the widest type in the group.
2. **Name column** — start of the identifier, padded so all names start in the
   same column.
3. **`=` column** — the equals sign aligned across the group.
4. **Value column** — values start one space after the aligned `=`.

Worked example:

```systemverilog
// input
localparam int            FOO = 2;
localparam logic [7:0]    BAR = 8'hFF;
localparam                BAZ = 3;

// desired output
localparam int         FOO = 2;
localparam logic [7:0] BAR = 8'hFF;
localparam             BAZ = 3;
```

(Type column padded to `logic [7:0]`; names aligned; `=` aligned.)

### Edge cases / decisions to make during implementation

1. **`parameter` vs `localparam` in the same group.** The keywords differ in
   width (`parameter` = 9, `localparam` = 10). Decision: align the columns
   *after* the keyword (type/name/`=`) regardless of keyword; do **not** pad the
   keyword itself. Mixed-keyword runs still align their type/name/`=` columns.
2. **No explicit type** (`localparam X = 2;`) — treat the type column as empty
   width; name column still aligns.
3. **Packed dimensions** (`localparam logic [7:0] X`) — packed dim is part of
   the type column. Respect the existing
   `--port_declarations_right_align_packed_dimensions` analog only if trivially
   reusable; otherwise left-align the type+dim as a unit (simplest, matches the
   net/variable handler).
4. **`compact_dimensions`** — honor the existing flag for any `[ ]` ranges,
   same as other groups.
5. **Multi-token types / typedefs / enums** (`localparam my_pkg::foo_t X`) —
   type column is the full type expression up to the name.
6. **Parameters with no initializer** (rare for localparam, legal for some
   parameter forms) — align name column; nothing past it.
7. **Comments** — trailing `// ...` comments are not aligned by this group
   (consistent with existing groups) unless trivial to include.
8. **Scope:** applies to parameter/localparam *declarations* in package bodies,
   module/interface/program bodies, and `generate` blocks. It does **not**
   touch the header `#( ... )` formal parameter list (that stays under
   `--formal_parameters_alignment`).

## Acceptance Criteria

- New flag `--parameter_declarations_alignment` exists with the four policy
  values and `infer` default.
- With `=align`, the median_filter example produces aligned `=`:
  ```systemverilog
  localparam int KERNEL_LEN = 2;
  localparam int PIXEL_W    = 9;
  ```
- With `=flush-left` (or default `infer` over single-spaced input), output is
  unchanged from today.
- A blank line / comment between two param runs makes them align as two
  independent groups.
- Mixed `parameter`/`localparam`, typed/untyped, and packed-dim cases align per
  the rules above and round-trip (formatting an already-formatted file is a
  no-op).
- Existing alignment groups and their tests are unaffected.

## As-Found Implementation State (verified in `~/verible`, 2026-06-18)

Investigation of the actual checkout changes the plan substantially — most of
the machinery already exists. Precise findings:

1. **Scanner + subtype + handler entry already exist in committed HEAD.**
   `align.cc` already defines `enum AlignableSyntaxSubtype::kParameterDeclaration`,
   the `ParameterDeclarationColumnSchemaScanner` class, and a handler-map entry
   mapping `kParameterDeclaration` → `ParameterDeclarationColumnSchemaScanner`
   gated on **`FormatStyle::formal_parameters_alignment`**. This scanner already
   aligns the type, name, and `=` columns (it is the same one used for header
   `#(...)` formal parameters), so it satisfies the 3-column requirement.

2. **Two paths share that subtype/flag.**
   - Header `#(...)` formal params: `kFormalParameterList` →
     `AlignParameterDeclarations` → subtype `kParameterDeclaration`.
   - Body params: `kModuleItemList`/`kGenerateItemList` → `AlignModuleItems` →
     `GetConsecutiveModuleItemGroups`, which (in the **working tree**, already
     modified) routes `kParamDeclaration` → subtype `kParameterDeclaration`.
   Both are currently gated on the single `formal_parameters_alignment` flag.
   The installed `~/.local/bin` binary predates the body-routing edit, which is
   why body params do not align today even with `--formal_parameters_alignment=align`.

3. **THE REAL BLOCKER: package bodies align nothing.** Package items parse to
   `kPackageItemList`, which is **not** registered in the `kAlignHandlers`
   dispatch map in `align.cc` (only `kModuleItemList`, `kGenerateItemList`,
   `kClassItems`, etc. are). Confirmed empirically: even `logic`/`wire`
   declarations are left flush-left inside a `package`. Since the canonical
   example here is a *package*, this must be fixed for the feature to work at
   all.

### Revised, minimal implementation plan

To implement the spec (dedicated flag; header formals stay on
`formal_parameters_alignment`; packages included), make these edits:

A. **`align.cc` — register package bodies.** Add to `kAlignHandlers`:
   `{NodeEnum::kPackageItemList, &AlignModuleItems},`. (Reuse `AlignModuleItems`;
   `GetConsecutiveModuleItemGroups` keys off node tags and works for package
   items. Note: this also makes package net/variable declarations align under
   `module_net_variable_alignment` — a desirable, consistent side effect.)

B. **`align.cc` — new dedicated subtype.** Add
   `kModuleParameterDeclaration` to `enum AlignableSyntaxSubtype`. In
   `GetConsecutiveModuleItemGroups`, change the `kParamDeclaration` routing
   (currently `→ kParameterDeclaration`) to `→ kModuleParameterDeclaration`.
   Leave the header path (`AlignParameterDeclarations` /
   `PartitionBetweenBlankLines(kParameterDeclaration)`) untouched.

C. **`align.cc` — handler-map entry** for the new subtype: same
   `ParameterDeclarationColumnSchemaScanner` scanner, but policy
   `&FormatStyle::parameter_declarations_alignment` (the new flag).

D. **`format-style.h`** — add
   `AlignmentPolicy parameter_declarations_alignment = AlignmentPolicy::kAlign;`
   near `formal_parameters_alignment`, and add it to
   `ApplyToAllAlignmentPolicies`.

E. **`format-style-init.cc`** — add
   `ABSL_FLAG(AlignmentPolicy, parameter_declarations_alignment, kInferUserIntent, "...")`
   and `STYLE_FROM_FLAG(parameter_declarations_alignment);`.

F. **`verible/verilog/tools/formatter/README.md`** — document the new flag in
   the same style as the surrounding `*_alignment` flags.

> Alternative (NOT chosen): skip the dedicated flag and just reuse
> `formal_parameters_alignment` for body params (edits A + the existing WIP
> routing only). Simpler, but couples header and body parameter alignment,
> which the spec explicitly rejects.

## Implementation Pointers (verify against the current tree)

Verified against the local checkout at `~/verible`. Touch points:

- `verible/verilog/formatting/align.cc` — alignment handlers are registered
  per CST node type; each group has a cell-scanner generator and a policy gate
  pulled from `FormatStyle`. Add a handler keyed on the parameter-declaration
  node (look at how `module_net_variable` / data-declaration alignment is wired
  and clone that path). The parameter declaration CST node is roughly
  `kParamDeclaration` / the `localparam`/`parameter` data-declaration nodes —
  confirm the exact `NodeEnum` in `verible/verilog/CST/verilog_nonterminals`.
- `verible/verilog/formatting/format-style.h` — add a
  `parameter_declarations_alignment` field to `FormatStyle`
  (type `AlignmentPolicy`).
- `verible/verilog/formatting/format-style-init.cc` (and `format-style-init.h`)
  — where the `ABSL_FLAG`s for the other `*_alignment` flags are declared and
  wired into the style. Add the `--parameter_declarations_alignment` flag here.
- Add golden tests next to the existing alignment tests in
  `verible/verilog/formatting/` (the `*_alignment` test data / `align`
  formatter tests).

Note: this is the same area touched by the existing `compact_dimensions` /
`compact_packed_dimensions` work (see `~/verible/spec.md`), so that change is a
close reference for the flag-plumbing and test layout.

The cleanest model to copy is the **net/variable declaration** alignment
(`module_net_variable_alignment`), since a parameter declaration has nearly the
same shape (optional type, optional packed dim, name, `= value`), differing
mainly by the leading `parameter`/`localparam` keyword.

## Building & Running

Build the formatter after editing the source (run from `~/verible`):

```bash
# Fast iteration build of just the formatter:
bazel build //verible/verilog/tools/formatter:verible-verilog-format

# The fresh binary lands here:
ls -l bazel-bin/verible/verilog/tools/formatter/verible-verilog-format
```

Run it on the example to verify both keywords align (one flag drives both):

```bash
cat > /tmp/p.sv <<'EOF'
package p;
  parameter  int   FOO = 2;
  localparam logic BAR = 1;
endpackage
EOF

bazel-bin/verible/verilog/tools/formatter/verible-verilog-format \
  --parameter_declarations_alignment=align /tmp/p.sv
```

Expected output (type, name, and `=` columns aligned across the mixed
`parameter`/`localparam` run):

```systemverilog
package p;
  parameter  int   FOO = 2;
  localparam logic BAR = 1;
endpackage
```

To run the alignment unit tests as you iterate:

```bash
bazel test //verible/verilog/formatting:all
```

Once it works, install it over the binary your editor uses
(`~/.local/bin/verible-verilog-format`, per `verible.lua`):

```bash
# from ~/verible, after a successful build:
cp bazel-bin/verible/verilog/tools/formatter/verible-verilog-format \
  ~/.local/bin/verible-verilog-format
```

## Local Integration (after the flag exists)

Once built, add the flag to the conform.nvim formatter args in
`~/.config/nvim/lua/plugins/verible.lua` alongside the other `*_alignment=align`
flags:

```lua
"--parameter_declarations_alignment=align",
```

## Appendix: Reproduction

```bash
cat > /tmp/p.sv <<'EOF'
package p;
  localparam int KERNEL_LEN = 2;
  localparam int PIXEL_W = 9;
endpackage
EOF

# Current: every alignment flag on, localparams still flush-left
verible-verilog-format \
  --assignment_statement_alignment=align \
  --module_net_variable_alignment=align \
  --formal_parameters_alignment=align \
  /tmp/p.sv
```

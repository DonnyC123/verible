# Spec: compact packed-dimension alignment in verible-verilog-format (shared-helper refactor)

## Summary

Add a single formatting option, `compact_packed_dimensions`, that keeps each
packed dimension compact (`[7:0]`) and places alignment slack *after* the closing
bracket, instead of verible's current behavior of right-justifying the value
*inside* the brackets (`[ 7:0]`).

The option must apply consistently across every declaration context that today
sub-aligns packed dimensions: port declarations, net/data/variable declarations,
formal parameter declarations, and class member variables. To avoid replicating
the change in each of the four scanners, the compact decision lives in one shared
helper that every node-driven scanner calls.

This is a backward-compatible addition. The option defaults to off, and with it
off the formatter must produce byte-identical output to current `master` in all
contexts.

## Background: how verible aligns dimensions today

Alignment is dispatched per syntax context by `AlignmentHandlerLibrary()` in
`verible/verilog/formatting/align.cc`. Each context maps to its own
`ColumnSchemaScanner` subclass and its own governing style flag:

| Context | Scanner | Governing flag | Dimension sub-alignment |
|---|---|---|---|
| Port declarations | `PortDeclarationColumnSchemaScanner` | `port_declarations_alignment` | yes (node-driven; reads `*_right_align_*` flags) |
| Net / data / variable | `DataDeclarationColumnSchemaScanner` | `module_net_variable_alignment` | yes (node-driven; splits MSB / `:` / LSB) |
| Formal parameters | `ParameterDeclarationColumnSchemaScanner` | `formal_parameters_alignment` | yes (leaf-driven; `[` then value FlushRight) |
| Class member variables | `ClassPropertyColumnSchemaScanner` | `class_member_variable_alignment` | yes (node-driven; splits MSB / `:` / LSB) |
| Struct / union members | `StructUnionMemberColumnSchemaScanner` | `struct_union_members_alignment` | **no** dimension sub-columns |
| Typedefs / type declarations | none | none | not aligned at all |

The padding comes from the dimension *value* column being flushed right. In the
node-driven scanners (Port, Data, Class) this is the `kDimensionScalar` /
`kDimensionRange` handling: the value sub-column (`node[1]`, and for ranges the
MSB sub-sub-column) is reserved `FlushRight`. In the leaf-driven Parameter
scanner, the `'['` leaf sets `new_column_after_open_bracket_ = true`, which forces
the following value token into a `FlushRight` column. Either way a narrower
dimension is padded inside the brackets.

`FlushLeft` / `FlushRight` are defined near the top of `align.cc`:

```cpp
static constexpr AlignmentColumnProperties FlushLeft(true);
static constexpr AlignmentColumnProperties FlushRight(false);
```

### Two facts that shape the scope

1. The default column schemes are not uniform across scanners and are not being
   unified. Examples: `DataDeclaration` reserves the range column itself
   `FlushRight` and flushes the LSB left; `ClassProperty` reserves the range
   column `FlushLeft` and flushes the LSB right; `Port` reads the
   `*_right_align_packed_dimensions` flags that the others ignore. These
   differences are preserved exactly. Unifying them is explicitly **out of scope**
   — it would change default output and is unrelated to this feature.

2. Struct/union members and typedefs are out of system. The
   `StructUnionMemberColumnSchemaScanner` has no `kDimensionScalar` /
   `kDimensionRange` cases, so it never produces in-bracket padding; the new
   option is a no-op there. Typedefs (`typedef logic [7:0] x;`) have no scanner at
   all and are never aligned. Neither is changed; both are documented as
   out-of-scope.

## Design

### New style option

Add one boolean style field, default `false`:

```
compact_packed_dimensions
```

General name (no `port_declarations_` prefix), because it spans port, data,
parameter, and class contexts.

Behavior:

- `false` (default): unchanged per-context behavior. Value flushed right inside
  the brackets.
- `true`: for **packed** dimensions only, each dimension renders as a single
  flush-left cell with no internal sub-columns, so the brackets stay compact and
  alignment slack accrues after `]`.

Scope: packed dimensions only, gated on
`Context().IsInside(NodeEnum::kPackedDimensions)`. Unpacked dimensions are
unchanged.

### Shared helper

Add a protected method to the base `VerilogColumnSchemaScanner` (which already
holds `const FormatStyle& style_` and exposes `Context()`):

```cpp
// If compact packed dimensions are enabled and we are inside a packed
// dimension, reserve a single flush-left column for the whole dimension node
// (optionally under `parent`) and return true. Otherwise return false and let
// the caller run its existing per-context column scheme.
bool TryReserveCompactPackedDimension(
    const verible::SyntaxTreeNode& node,
    verible::ColumnPositionTree* parent = nullptr) {
  if (!style_.compact_packed_dimensions) return false;
  if (!Context().IsInside(NodeEnum::kPackedDimensions)) return false;
  if (parent != nullptr) {
    ReserveNewColumn(parent, node, FlushLeft);
  } else {
    ReserveNewColumn(node, FlushLeft);
  }
  return true;
}
```

The `parent` argument exists because only `PortDeclarationColumnSchemaScanner`
reserves dimension columns under a running parent (`current_dimensions_group_`,
its own member); Data and Class reserve at the current level. The base helper
cannot see `current_dimensions_group_`, so the caller passes it in.

Because the helper acts only when the flag is on, the default code path is never
touched and default output stays byte-identical.

### Call sites

**Node-driven scanners (Port, Data, Class).** At the top of each
`kDimensionScalar` and `kDimensionRange` case (and Port's additional
`kDimensionSlice` / `kDimensionAssociativeType` cases), guard before building the
existing sub-columns:

- `PortDeclarationColumnSchemaScanner`:
  ```cpp
  if (TryReserveCompactPackedDimension(node, current_dimensions_group_)) return;
  ```
  Place it after the existing `kPackedDimensions` wrapper has set
  `current_dimensions_group_`, i.e. as the first statement of the
  `kDimensionRange` / `kDimensionScalar` cases. The wrapper still runs normally.
- `DataDeclarationColumnSchemaScanner` and `ClassPropertyColumnSchemaScanner`:
  ```cpp
  if (TryReserveCompactPackedDimension(node)) return;
  ```
  As the first statement of their `kDimensionScalar` / `kDimensionRange` cases,
  after any existing path-remapping (`kPackedDimensions` / `kDeclarationDimensions`
  kludges) has run.

**Leaf-driven scanner (Parameter).** `ParameterDeclarationColumnSchemaScanner`
reacts to the `'['` leaf and sets `new_column_after_open_bracket_ = true`, which
makes the next token a `FlushRight` column. Adapt it to read the same flag: when
`style_.compact_packed_dimensions` is set and the context is inside packed
dimensions, do not set `new_column_after_open_bracket_` and do not reserve the
value token `FlushRight`; let the dimension tokens stay contiguous and flush
left. Concretely, gate the existing `new_column_after_open_bracket_ = true`
assignment (and the corresponding `FlushRight` reservations at the top of the
node and leaf `Visit` methods) behind `!style_.compact_packed_dimensions`.

This Parameter adaptation is small but is not the shared helper, because the
scanner is leaf-driven rather than node-driven. Converting Parameter to handle
`kDimensionScalar` / `kDimensionRange` nodes like the others, so it can call the
shared helper directly, is a reasonable follow-up but is **out of scope** here to
keep the change low-risk.

**Struct/union and typedefs.** No change. Document the no-op.

## Files to change

1. `verible/verilog/formatting/format-style.h`
   - Add field:
     ```cpp
     bool compact_packed_dimensions = false;
     ```

2. `verible/verilog/formatting/format-style-init.cc`
   - Add the flag near the existing `port_declarations_right_align_*` flags:
     ```cpp
     ABSL_FLAG(bool, compact_packed_dimensions, false,
               "If true, packed dimensions are kept compact (no padding inside "
               "the brackets) and alignment slack is placed after the closing "
               "bracket. Applies to port, net/data/variable, formal parameter, "
               "and class member declarations.");
     ```
   - Add to `InitializeFromFlags`:
     ```cpp
     STYLE_FROM_FLAG(compact_packed_dimensions);
     ```

3. `verible/verilog/formatting/align.cc`
   - Add `TryReserveCompactPackedDimension` to `VerilogColumnSchemaScanner`.
   - Add the guard call to the `kDimensionScalar` / `kDimensionRange` cases of
     `PortDeclarationColumnSchemaScanner` (pass `current_dimensions_group_`),
     `DataDeclarationColumnSchemaScanner`, and `ClassPropertyColumnSchemaScanner`.
   - Gate the `new_column_after_open_bracket_` / `FlushRight` value handling in
     `ParameterDeclarationColumnSchemaScanner` behind
     `!style_.compact_packed_dimensions`.

## Canonical acceptance fixtures

### Net/data/variable (module body), `--module_net_variable_alignment=align`

Input:

```systemverilog
module m;
  logic clk;
  logic [31:0] data;
  logic [7:0] addr;
endmodule
```

`--compact_packed_dimensions=false` (current default):

```systemverilog
module m;
  logic        clk;
  logic [31:0] data;
  logic [ 7:0] addr;
endmodule
```

`--compact_packed_dimensions=true`:

```systemverilog
module m;
  logic        clk;
  logic [31:0] data;
  logic [7:0]  addr;
endmodule
```

Two spaces between `]` and `addr`; eight spaces between `logic` and `clk`.

### Other contexts

Provide equivalent on/off fixtures (single + multi + scalar dimension, plus a
no-dimension row) for:

- ports, `--port_declarations_alignment=align`
- class member variables, `--class_member_variable_alignment=align`
- formal parameters, `--formal_parameters_alignment=align`

In every case, `true` keeps each `[...]` compact with slack after `]`; `false`
reproduces the current per-context output exactly.

## Test plan

Primary file: `verible/verilog/formatting/formatter_test.cc`.

`PortDeclarationDimensionsAlignmentTest` (table
`kPortDeclarationDimensionsAlignmentTestCases`) is the pattern to mirror: a table
of input/expected strings, iterated over style variants. Add one end-to-end test
per covered context, each enabling its alignment flag and toggling
`compact_packed_dimensions`:

- `CompactPackedDimensionsPortTest`
- `CompactPackedDimensionsDataDeclarationTest`
- `CompactPackedDimensionsClassPropertyTest`
- `CompactPackedDimensionsParameterTest`

Each table covers, at minimum: single packed dimension of varied widths plus a
no-dimension row (the canonical fixture shape); multi-dimension rows
(`[2:0][31:0]`) to confirm per-slot alignment holds; scalar packed dimensions
(`[16]`, `[2]`); and both flag states, asserting `false` matches the existing
golden output.

Also add `CompactPackedDimensionsStructUnionNoOpTest`: a struct/union member group
with the flag on and off, asserting identical output (documents the no-op).

Regression guard: the full pre-existing `formatter_test` suite must pass with no
edits to its golden strings, which proves `compact_packed_dimensions=false` is
byte-identical across every context.

## Build and verification commands

```bash
bazel build //verible/verilog/tools/formatter:verible-verilog-format

bazel test //verible/verilog/formatting:formatter_test
bazel test //verible/common/formatting:align_test

bazel run //verible/verilog/tools/formatter:verible-verilog-format -- \
  --module_net_variable_alignment=align \
  --compact_packed_dimensions=true \
  /abs/path/to/fixture.sv
```

## Agents

Three agents, sequential, with explicit handoffs. Shared invariant for all:
**with `compact_packed_dimensions` off, output is byte-identical to current
`master` in every context.**

### Agent 1 — Test Author (red)

- Owns: additions to `formatter_test.cc` only.
- Writes the four context tests plus the struct/union no-op test, including the
  canonical net/data fixture (both flag states) and the multi-dimension, scalar,
  and no-dimension rows for each context.
- Does not touch `align.cc`, `format-style.h`, or `format-style-init.cc`. The flag
  will not compile yet; that is expected.
- Handoff: the exact golden strings per context and the new test target/function
  names.

### Agent 2 — Implementer (green)

- Owns: `format-style.h`, `format-style-init.cc`, `align.cc`.
- Adds the style field, the flag and its `STYLE_FROM_FLAG` binding, the
  `TryReserveCompactPackedDimension` helper on the base scanner, the guard calls
  in the three node-driven scanners, and the Parameter leaf-path adaptation.
- Does not modify tests. If a golden string is provably unreachable from the
  column engine (e.g. off-by-one spacing), return it to Agent 1 with the actual
  output and reasoning rather than editing the test.
- Verifies the `current_dimensions_group_` nesting in the port path: the compact
  column must land under that parent, matching the non-compact port layout's
  column position.
- Handoff: the diff plus actual formatter output on every canonical fixture for
  both flag states.

### Agent 3 — Verifier

- Builds the binary and runs `formatter_test` and `align_test`.
- Runs the binary on each canonical fixture and confirms both flag states match
  the spec, including exact spacing.
- Confirms `compact_packed_dimensions=false` causes zero changes to existing
  golden tests (regression proof) and that the struct/union output is identical
  on and off.
- Updates flag documentation derived from `--helpfull` (generated
  `verilog_format.md` / help text) to list the new flag.
- Reports pass/fail per the Definition of Done. On failure, returns to Agent 2
  (code defect) or Agent 1 (incorrect expectation) with specifics.

## Definition of done

- `compact_packed_dimensions` exists, defaults to false, and round-trips through
  `InitializeFromFlags`.
- Compact output is correct for ports, net/data/variable, class members, and
  formal parameters: each packed dimension compact, slack after `]`, per-slot
  alignment preserved for multi-dimension rows.
- Struct/union members and typedefs are unaffected (documented no-op / out of
  system), and this is asserted by a test for struct/union.
- The interaction with `port_declarations_right_align_packed_dimensions` is
  defined and tested for the port context (compact controls internal layout;
  right-align still controls whole-list flush — confirm composed output or make
  compact take precedence and document it).
- All pre-existing formatter tests pass with no changes to their golden strings.
- Flag help/documentation includes the new option.

## Out of scope (recorded deliberately)

- Unifying the divergent default dimension column schemes across scanners.
- Adding dimension sub-alignment to struct/union members.
- Aligning typedef / type declarations at all.
- Compact handling of unpacked dimensions.
- Converting the Parameter scanner from leaf-driven to node-driven dimension
  handling (possible follow-up that would let it use the shared helper directly).


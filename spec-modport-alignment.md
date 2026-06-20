# Spec: `--modport_ports_alignment` (multi-line + aligned modport ports)

## Summary

Add a flag that makes a `modport`'s port list format like a module
declaration's port list: one port per line, with columns aligned. Today modport
port lists are packed onto one line when they fit and are never column-aligned.
Gate the new behavior behind a flag (default = today's behavior).

## Desired Behavior

Flag: `--modport_ports_alignment={align,flush-left,preserve,infer}`, default
`infer`. The meaningful value is `align`; it switches the modport port list to
**tabular alignment**, which in Verible forces one-per-line expansion AND aligns
columns. All other values preserve today's behavior (fit-on-line, no alignment).

With `--modport_ports_alignment=align`:

```systemverilog
modport master (
    input           clk,
    output          data,
    import task     start,
    import function get_status,
    export task     finish,
    export function compute
);
```

**Full column alignment** (chosen style). Column mapping mirrors a module port
declaration:

| modport token              | module-port analog | column   |
| -------------------------- | ------------------ | -------- |
| `input`/`output`/`import`/`export` | direction  | keyword  |
| `task`/`function` (TF ports only)  | type       | type     |
| identifier                 | port name          | name     |

Simple `input`/`output` ports leave the type (`task`/`function`) column empty,
so all identifiers land in the same column. TF (`import`/`export`) ports are
treated identically to simple ports — same block, same columns — with
`task`/`function` occupying the type column.

With the flag off / default (`infer`): unchanged from today —

```systemverilog
modport master(output tdata, output tkeep, output tvalid, input tready);
```

## Why it formats single-line / unaligned today (verified in `~/verible`)

- **Single line:** `tree-unwrapper.cc` (~line 1265) gives
  `kModportSimplePortsDeclaration` and `kModportTFPortsDeclaration` the
  `PartitionPolicyEnum::kFitOnLineElseExpand` policy (pack on one line if it fits
  the column limit). Module ports inside a module header use
  `PartitionPolicyEnum::kTabularAlignment` (`tree-unwrapper.cc` ~1367), which
  always expands and aligns.
- **No alignment:** modports appear nowhere in `align.cc` — they are not
  registered in the `kAlignHandlers` dispatch and have no column scanner.

## Relevant CST structure

From `verible/verilog/parser/verilog.y` (~2598–2700) and
`verible/verilog/CST/verilog-nonterminals.h` (~408–415):

- `kModportDeclaration` → `TK_modport kModportItemList ';'`
- `kModportItem` → `GenericIdentifier '(' <modport ports list> ')'`
  (the parenthesized list of port declarations; node enum `kModportPortList`)
- `kModportSimplePortsDeclaration` → `<port_direction> <simple port list>`
  (e.g. `input a, b` — one direction, one or more `kModportSimplePort`)
- `kModportTFPortsDeclaration` → `<import|export> <tf port list>`
  (e.g. `import task t`, `export function f`)

The implementer must confirm exact child indices/tokens by inspecting the parse
tree (`verible-verilog-syntax --printtree`) on a sample modport.

## Implementation Plan

### 1. New flag (verilog/formatting)

- `format-style.h`: add
  `AlignmentPolicy modport_ports_alignment = AlignmentPolicy::kAlign;`
  near the other alignment policies; add to `ApplyToAllAlignmentPolicies`.
- `format-style-init.cc`: add
  `ABSL_FLAG(AlignmentPolicy, modport_ports_alignment, kInferUserIntent, "Format modport ports: {align,flush-left,preserve,infer}")`
  and `STYLE_FROM_FLAG(modport_ports_alignment);`.

### 2. Force multi-line expansion when aligning (tree-unwrapper.cc)

At the `kModportSimplePortsDeclaration` / `kModportTFPortsDeclaration` case
(~1265–1272), choose the policy based on the flag:
`style_.modport_ports_alignment == AlignmentPolicy::kAlign`
→ `PartitionPolicyEnum::kTabularAlignment`, else keep
`PartitionPolicyEnum::kFitOnLineElseExpand`. (`style_` is available here.) This
is what makes it go multi-line, mirroring module ports. Verify whether the
enclosing `kModportItem` paren group also needs its policy adjusted so the list
actually breaks one-per-line (compare with how `kPortDeclarationList` inside
`kModuleHeader` is wrapped).

### 3. Alignment handler + column scanner (align.cc)

- Add `kModportPort` to `enum class AlignableSyntaxSubtype`.
- Add a `ModportPortColumnSchemaScanner` (model on
  `PortDeclarationColumnSchemaScanner`, align.cc ~394, but simpler — no
  packed/unpacked dimensions). Reserve three columns per row:
  1. **keyword** (FlushLeft): the `input`/`output`/`import`/`export` leaf;
  2. **type** (FlushLeft): the `task`/`function` keyword for TF ports; absent
     for simple ports (an empty cell, so identifiers still align);
  3. **name** (FlushLeft): the port identifier.
  Handle both `kModportSimplePortsDeclaration` (direction + ids) and
  `kModportTFPortsDeclaration` (import/export + task/function + id) so they share
  the same column scheme.
- Add a handler-map entry in `AlignmentHandlerLibrary()` mapping `kModportPort`
  → `ModportPortColumnSchemaScanner` gated on
  `&FormatStyle::modport_ports_alignment`.
- Register the modport ports list node in `kAlignHandlers` (~1776) → a new
  `AlignModportPorts` function that classifies each
  `kModportSimplePortsDeclaration`/`kModportTFPortsDeclaration` partition as
  subtype `kModportPort` (model on `AlignPortDeclarations`, using
  `PartitionBetweenBlankLines(kModportPort, MinBlankLinesForBoundary(...))` for
  consistency with the boundary work already in place).

### 4. Docs

`verible/verilog/tools/formatter/README.md`: document
`--modport_ports_alignment`.

## Edge cases / decisions

- **TF ports == simple ports**: one shared aligned block, full column alignment
  (chosen). `task`/`function` sits in the "type" column.
- **Multiple ports under one direction** (`input a, b, c`): each identifier is
  its own row in the aligned block (matches how a comma-list of module ports
  expands), OR stays grouped — confirm against how
  `kModportSimplePortsDeclaration` partitions; prefer one identifier per line to
  match the module-port look.
- **Clocking ports** (`kModportClockingDeclaration`): out of scope for column
  alignment in v1; leave them formatted as today (do not crash — the scanner
  should no-op on unexpected shapes).
- **Full TF prototypes** (`import function int f(input a)`): align the leading
  keyword/type/name; leave the prototype tail as-is. Confirm no regressions.
- Default (`infer`) preserves today's output exactly.

## Acceptance Criteria

- `--modport_ports_alignment=align` produces the full-column-aligned, multi-line
  output shown above for a modport mixing `input`, `output`, `import task`,
  `import function`, `export task`, `export function`.
- Default / `infer` leaves modports formatted exactly as today (one line when
  they fit).
- Non-modport formatting is entirely unaffected.

## Critical Files

- `verible/verilog/formatting/format-style.h`
- `verible/verilog/formatting/format-style-init.cc`
- `verible/verilog/formatting/tree-unwrapper.cc`
- `verible/verilog/formatting/align.cc`
- `verible/verilog/tools/formatter/README.md`

## Tests

- `verible/verilog/formatting/formatter_test.cc`: mirror existing alignment
  tests. With `modport_ports_alignment = kAlign`: the mixed
  input/output/import-task/import-function/export-task/export-function modport
  aligns into the three columns as specified; with default, output is unchanged.
- Include an idempotence case (formatting aligned output is a no-op) and a
  regression case confirming a simple-only modport still aligns and a default
  modport stays single-line.

## Build / Verify

macOS build flags required by this checkout:
`--macos_minimum_os=11.0 --copt=-faligned-allocation --host_copt=-faligned-allocation`

1. `bazel build <flags> //verible/verilog/tools/formatter:verible-verilog-format`
2. Smoke test on a modport with all port kinds (see Acceptance Criteria).
3. `bazel test <flags> //verible/verilog/formatting:formatter_test`.

## Local Integration (after build)

Add to the conform.nvim args in `~/.config/nvim/lua/plugins/verible.lua`:
```lua
"--modport_ports_alignment=align",
```
and reinstall the binary to `~/.local/bin/verible-verilog-format`.

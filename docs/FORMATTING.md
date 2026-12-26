# Formatting

This project does not run an auto-formatter. `odinfmt.json` and
`.editorconfig` describe the base style parameters; use them as a guide and
format code by hand where mechanical output reads worse. `odinfmt.json` is a
reference only: do not run `odinfmt` or restore it in a hook. `tools/check.py`
is the verification gate (`odin check` with the style/vet flags plus the JS
checks), and `git diff --check` catches trailing whitespace.

## Base style

- 4 spaces per indent level, no tabs.
- LF line endings, UTF-8, a final newline and no trailing whitespace.
- Target 100 columns. A line may exceed it only for an unbreakable token, a
  URL or a long string; never wrap a URL to satisfy the limit.
- `_1TBS` braces: the opening brace stays on the statement line, the closing
  brace on its own line. Keep control-flow bodies multi-line, one statement
  per line.
- Normal spacing: spaces around binary operators and after commas; no spaces
  around `:` in declarations or labels.
- At most one blank line between code blocks, never two consecutive blank
  lines. Leave one blank line between top-level declarations, including
  between procedures.
- Sort imports inside each import group; keep the `// Core` and `// Vendor`
  grouping when it is present.
- Align struct fields, composite-literal fields and `::` constant blocks on
  their `=` with the longest name in the group. Do not align trailing
  comments.

## Manual prettify

These are judgment calls; there is no script enforcing them.

### Procedure layout

Break a procedure body into logical blocks with one blank line between blocks,
but keep statements that implement the same step together with no blank line
between them. Do not put a blank line before every statement, and do not leave
a whole body packed without any separation.

```odin
        // Skip a pass that collected nothing, typically the acceleration pass
        // when the frame has no acceleration-structure work.
        if len(image_barriers^) == 0 && len(buffer_barriers^) == 0 {
            continue
        }

        // A pipeline barrier must have non-empty stage masks.
        if src_stage == {} {
            src_stage = {.TOP_OF_PIPE}
        }
        if dst_stage == {} {
            dst_stage = {.BOTTOM_OF_PIPE}
        }
```

### Long calls

Try these steps in order; stop at the first form that stays within 100 columns.

1. Keep the call on one line if it fits:

   ```odin
       src_stage := vk_stage_for_texture_uses(state_from, device.queue_flags, ray_tracing, mesh_shader)
   ```

2. If it only exceeds the limit by a little, break after `:=` or `=` and keep
   the whole call on the next line (one extra indent level):

   ```odin
       dst_stage, dst_access :=
           vk_conv_buffer_uses_to_barrier(state_to, device.queue_flags, ray_tracing, mesh_shader)
   ```

3. If that second line still exceeds 100 columns, keep the assignment on its
   line, put the callee and `(` on the next line, and put all arguments on the
   line after that (one more indent), with `)` at the end:

   ```odin
               src_part, src_access :=
                   vk_conv_buffer_uses_to_barrier(
                       tr.from, device_impl.queue_flags, ray_tracing, mesh_shader)
   ```

4. If the argument line still exceeds 100 columns, switch to named arguments
   on multiple lines, aligned on `=` like struct fields:

```odin
    stage_access := vk_image_layout_get_stage_access(
        layout      = resolved_layout,
        queue_flags = device.queue_flags,
        ray_tracing = vk_state_has_ray_tracing_pipelines(device),
        mesh_shader = vk_state_has_mesh_shader(device),
    )
```

Procedures with many arguments, such as `CmdPipelineBarrier`, go straight to
the named-argument form instead of trying positional line breaks. Named
arguments align on `=` with the longest name in the group, including across
comments between arguments. If an aligned value would pass 100 columns, move
only the value to the next line, indented four more spaces:

```odin
        device_impl.fp.CmdPipelineBarrier(
            // Record into the buffer currently open for this recording.
            commandBuffer            = cmdbuf.current_cmdbuf,
            // Call-wide stage masks cover every barrier; access masks stay
            // per barrier in the structs below.
            srcStageMask             = src_stage,
            ...
            bufferMemoryBarrierCount = u32(len(buffer_barriers^)),
            pBufferMemoryBarriers    =
                raw_data(buffer_barriers^[:]) if len(buffer_barriers^) > 0 else nil,
        )
```

### Short calls and struct literals

A short call stays on one line when it fits in 100 columns.

Struct and composite literals with named fields are always multiline, even
when they would fit on one line. Put one field per line and the closing brace
on its own line; keep fields aligned on `=`:

```odin
    return {
        stage  = shader_stages,
        access = {.SHADER_READ},
    }
```

Set and bit_set literals without named fields (such as `{.SAMPLED}` or `{}`)
stay inline. If a call does not fit, use the long-call hierarchy above.
Multi-line calls keep a trailing comma when the closing parenthesis is on its
own line.

### Switch cases

Group cases with identical bodies instead of repeating the same block. A case
label that fits stays on one line; a long one breaks after a comma and aligns
under the first label.

```odin
    case .DEPTH_STENCIL_ATTACHMENT_OPTIMAL, .DEPTH_ATTACHMENT_OPTIMAL, .STENCIL_ATTACHMENT_OPTIMAL:
        // shared body
```

### Ternaries and nullable pointers

For short value choices, prefer the common condition-first ternary
`condition ? value : fallback` over the postfix `value if condition else
fallback` form, especially inside argument lists. When the same count or
pointer check is repeated in a call, hoist it into locals with explicit types
and pass the locals.

```odin
        buffer_count := u32(len(buffer_barriers^))
        buffer_barriers_ptr: [^]vk.BufferMemoryBarrier =
            buffer_count > 0 ? raw_data(buffer_barriers^[:]) : nil
```

If an argument expression, condition or ternary is still large enough to wrap
awkwardly inside a call or `if`, bind it to a well-named local variable right
before the call or condition instead of pushing the whole expression into the
argument list.

### Named returns

When a procedure accumulates its result in a local (often named `out`),
declare it as a named return and use a bare `return`:

```odin
proc(...) -> (out: T) {
    if skip {
        return
    }
    ...
    return
}
```

A single named return stays on the signature line. With two or more, put each
on its own line:

```odin
proc(...) -> (
    out:  T,
    out2: U,
) {
```

### Getters and setters

Tiny accessors that just return or assign a field/global use `#force_inline`.
When they only touch globals or constants, mark them `proc "contextless"` too:

```odin
@(private)
vk_loader_get_mutex :: #force_inline proc "contextless" () -> ^sync.Mutex {
    return &vk_loader_mutex
}
```

### General

- Compare zero-valued handles, bit sets and structs with `== {}` / `!= {}`;
  use `== 0` for lengths, indices and counters, and `nil` for pointers and
  procedure pointers.
- Prefer named locals when a wrapped condition becomes hard to read.
- Keep comments next to the code they explain.
- Prettifying during a documentation sweep must not change behavior. If a
  simplification does change code shape (for example, grouping identical
  switch cases), run `python tools/check.py` and call it out in the change
  summary.

## Documentation comments

- Top-level declarations use `/* ... */` blocks directly above the
  declaration; attributes such as `@(private)` or `@(require_results)` sit
  between the block and the declaration.
- A file overview block goes after the imports and is separated from the
  first declaration by a blank line so it does not attach to that
  declaration.
- Inside a block, prose starts at column 0; do not prefix lines with `*`.
  Write in plain, natural English: say what the thing does first, then the
  details. Keep the tone relaxed and easy to follow for a human reader; it
  should read like explaining the code to a teammate, not like a formal API
  spec. Avoid stiff boilerplate openings, and explain why a behavior matters
  when that helps it make sense.
- Section headings (`Inputs:`, `Returns:`, `Note:`, `Example:`, `Output:`)
  have one blank line before the heading and one blank line after it, before
  the content. Lists use entries like `- name: description`.
- Code under `Example:` and `Output:` is indented four spaces, with no
  Markdown fences. Leave blank lines between snippets.
- Every code reference in prose and lists uses backticks — input names in list
  entries, types, fields, constants, enum members and expressions.
- Field/member comments and comments inside procedure bodies use `//`.
  Describe what the referenced implementation actually does, not just what
  the identifier is called; comment every non-obvious line or step.
- Comment call arguments and struct-literal fields when the value alone is
  vague (`dependencyFlags = {}`, `srcQueueFamilyIndex =
  vk.QUEUE_FAMILY_IGNORED`, scratch counts and pointers). Group related
  arguments under one comment (`srcStageMask`/`dstStageMask`, count/pointer
  pairs) and skip comments when the assignment already explains itself
  (`commandBuffer = command_buffer`, `srcAccessMask = src_access`).
- Do not cite upstream Rust sources in code comments. Public API contract
  comments stay faithful to the WebGPU contract they document.
- `python tools/doc_coverage.py <path>` audits top-level declaration coverage;
  `--check` exits non-zero while a declaration is missing its comment.

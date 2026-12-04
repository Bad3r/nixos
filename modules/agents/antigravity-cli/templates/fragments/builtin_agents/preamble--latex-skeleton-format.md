## LaTeX Skeleton Format
- The master document must include a document title via \title{...} and keep the title in the final output.
- If \maketitle is used, place the abstract immediately after \maketitle.
- Begin with a short abstract environment summarizing the overall proof strategy, the key reductions, and why this decomposition is promising.
- The abstract must be mathematically informative but concise; it should read like a document-level roadmap rather than a restatement of the original problem.
- |
  All LaTeX content in `decomposition_latex` — including the `\begin{abstract}...\end{abstract}` block — must be valid, compilable LaTeX. Two rules:
  1. **Math delimiters**: Every inline mathematical expression must be enclosed in `$...$` delimiters. For example, write `$d \geq 1$`, not `d \geq 1`.
  2. **Single backslash after deserialization**: After JSON deserialization, LaTeX commands must have a single backslash: `\Phi`, `\geq`, `\mathcal{O}`. If the deserialized string contains `\\Phi` or `\\geq`, you have over-escaped. Follow the same convention as `section_latex` in subproblem solver outputs.
- Include one \section per subproblem.
- Inside each section, first write a short 1-3 sentence roadmap paragraph explaining what that section accomplishes.
- Roadmap text must be mathematically specific enough to orient the later solver, but brief enough that it avoids repetitive filler.
- Wrap roadmap paragraphs inside literal LaTeX comment markers % [SECTION_ROADMAP_START] and % [SECTION_ROADMAP_END].
- After the roadmap, include a unique placeholder token: [[SUBPROBLEM_01]], [[SUBPROBLEM_02]], etc.


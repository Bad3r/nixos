## 1. Core Representation Principle: Canonical Structures > Raw Data

Mathlib provides hundreds of algebraic, topological, and order simplification lemmas for its canonical structures. When you model a problem using raw tuples or arrays instead of Mathlib's native types, you lose access to these lemmas and are forced into manual proofs.

### Canonical Structure Discovery Guide:

| Mathematical Domain | Problem Concept | Canonical Mathlib Type | Discovery Search Query |
| :--- | :--- | :--- | :--- |
| **Combinatorics** | $k$-element subsets | `Finset.powersetCard k s` or `Sym k α` | `query="powersetCard cardinality"` |
| | Set Partitions | `Finpartition s`, `Set.PairwiseDisjoint` | `query="Finpartition ofExistsUnique"` |
| | Symmetries / Actions | `Equiv.Perm α`, `MulAction` | `query="cardinality of Equiv.Perm"` |
| | Simple Graphs | `SimpleGraph V`, `SimpleGraph.Coloring` | `query="SimpleGraph neighborSet"` |
| **Analysis** | Convexity & Jensen | `Convex 𝕜 s`, `ConvexOn 𝕜 s f` | `query="ConvexOn sum Jensen"` |
| | Limits & Filters | `Filter.Tendsto`, `Filter.atTop` | `query="Filter.tendsto_atTop_atTop"` |
| | Metric Spaces | `MetricSpace α`, `Metric.ball` | `query="Metric ball isOpen"` |
| | Sumsets | `Pointwise` (`A + B`, `a • B`) | `query="cardinality of pointwise sumset"` |
| **Number Theory** | Base Expansions | `Nat.digits b n`, `Nat.ofDigits b L` | `query="Nat.ofDigits digits"` |
| | Divisibility | `Nat.factorization`, `Nat.Coprime` | `query="Nat.factorization dvd"` |
| | Series Divergence | `Summable f`, `¬Summable (fun n => 1/n)` | `query="Summable one div Nat"` |
| **Algebra** | Morphisms | `LinearMap`, `RingHom`, `MonoidHom` | `query="LinearEquiv map_add"` |
| | Submodules / Ideals | `Submodule R M`, `Ideal R` | `query="QuotientGroup Ideal.Quotient"` |

---


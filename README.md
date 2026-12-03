# Serial Fixed-Point Softmax Accelerator

Verilog RTL for a small, fully serial softmax unit controlled by a 6-state FSM.
Course project: **EE5434 – VLSI DSP**, IIT Guwahati — Team *Circuit Raja* (Group-01).

## Overview
The accelerator computes softmax over a vector of `N` elements (default `N = 4`) using integer arithmetic only:

1. **MAX** – find the largest element.
2. **EXP** – subtract the max from each element and look up `e^d` in a 32-entry ROM (UQ0.16).
3. **SUM** – accumulate the looked-up values.
4. **NORM** – divide each value by the sum to get a probability.

Subtracting the max keeps every exponent ≤ 0, so every table value fits in an unsigned 16-bit fraction. One element is processed per clock in each phase, and a single comparator, subtractor, adder and divider are shared across all elements, which keeps the area small and needs no multipliers or DSP blocks.

## Specifications (N = 4)
| Item | Value |
|---|---|
| Input | 16-bit signed (nominal SQ5.11) |
| Exp value / output | 16-bit unsigned, UQ0.16 (probability = raw / 65536) |
| Accumulator | 32-bit unsigned |
| Latency | 4N + 2 = **18 cycles** |
| Throughput | 1 vector per 18 cycles (f_clk / 18) |
| Resources (Yosys, generic LUT6) | 236 FF, ≈1433 LUT6, 0 DSP, 0 BRAM |

## Interface
| Port | Dir | Width | Description |
|---|---|---|---|
| `clk`, `rst_n` | in | 1 | clock, asynchronous active-low reset |
| `start` | in | 1 | begin a run (sampled in IDLE; must be low to leave DONE) |
| `data_in_flat` | in | `N*16` | packed signed inputs, element *i* at `[i*16 +: 16]` |
| `data_out_flat` | out | `N*16` | packed UQ0.16 probabilities |
| `busy`, `done` | out | 1 | `busy` during a run; `done` pulses when results are valid |

## Control FSM
`IDLE → MAX → EXP → SUM → NORM → DONE → IDLE`

IDLE and DONE take one cycle each and the other four states take `N` cycles each. A single shared counter indexes the element handled in each cycle. Inputs are latched when `start` is seen in IDLE, so the input bus may change during a run.

## Example
Inputs `{0, −300, −700, −1500}` give table values `{65535, 58048, 48320, 32448}`, a sum of `204351`, and outputs `{21017, 18616, 15496, 10406}` (≈ 0.321, 0.284, 0.237, 0.159).

## Running the simulation
Requires [Icarus Verilog](https://steveicarus.github.io/iverilog/) (tested with v12).

```bash
iverilog -g2012 -o sim tb_softmax_accelerator.v softmax_accelerator_fixed.v
vvp sim +VCD=waves.vcd
```

Expected result:

```
Tests run: 173   Checks: 2702   Errors: 0
RESULT: ALL TESTS PASSED
```

## Verification
A self-checking testbench with a bit-exact golden model checks every transaction, together with property checks (output sum, monotonicity, latency, `busy`/`done` timing), 20 directed and 150 random vectors, and protocol tests (reset, `start` held high, input latching, mid-run reset). The results were reproduced on EDA Playground.

## Limitations
- Verified for `N = 4` and 16-bit data width only.
- The 32-entry exponent table is a coarse approximation: the maximum probability error against an ideal softmax is 0.162 overall (0.013 when all differences are within 1.0).
- Resource figures are a generic Yosys estimate and no clock frequency was measured; the single-cycle 32-bit divider is the critical path.

## Future work
A finer or interpolated exponent table, a reciprocal-multiply or iterative divider, and overlapped phases to cut latency toward about 2N cycles.

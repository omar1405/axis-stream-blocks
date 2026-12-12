# AXI4-Stream blocks

[![ci](https://github.com/omar1405/axis-stream-blocks/actions/workflows/ci.yml/badge.svg)](https://github.com/omar1405/axis-stream-blocks/actions/workflows/ci.yml) ![Verilog-2005](https://img.shields.io/badge/Verilog-2005-blue) ![License: MIT](https://img.shields.io/badge/license-MIT-green)

The plumbing that every streaming FPGA design needs, in plain Verilog: a register slice, single-clock and dual-clock FIFOs, a width converter for any pair of widths, a multiplexer, a demultiplexer, a round-robin arbiter, and inferred dual-port RAMs. Each block is checked against a Python model on every clock.

![Skid buffer under back-pressure](docs/img/skid.png)

## Features

- **No vendor primitives.** Memories are inferred. The same code maps to LUT RAM when shallow and to block RAM when deep, and a Yosys check confirms it.
- **One beat per clock** through every single-clock block when both sides are ready, asserted in the testbenches.
- **Registered outputs.** Every block has an option that registers all of its outputs, including `tready`.
- **Packets stay whole.** The multiplexer, demultiplexer and arbiter change source or destination only after `tlast`.
- **Packet FIFO.** Store and forward, with a drop input and automatic removal of a packet that cannot fit.
- **Dual-clock FIFO.** Gray-coded pointers and registered flags, tested at eight clock relations.
- **Lint-clean** under Verilator `-Wall` at 68 parameter sets.

## Blocks

| Block | What it does | Latency (clocks) | Throughput |
|---|---|---|---|
| `axis_register` | Register slice. `MODE` 0 wires, 1 forward registered, 2 skid buffer | 0, 1, 1 | 1 beat per clock |
| `axis_fifo` | First-word-fall-through FIFO, `DEPTH` a power of two, optional packet mode, almost-full and almost-empty flags, exact count | 2, or 3 with `OUT_REG` | 1 beat per clock |
| `axis_async_fifo` | Dual-clock FIFO | Depends on the clocks | 1 beat per clock of the slower side |
| `axis_width_converter` | `S_BYTES` to `M_BYTES` for any pair, with `tkeep` and `tlast` | 2 | 1 beat per clock on the wider side |
| `axis_mux` | K inputs to one output, chosen by `sel` between packets | 1 | 1 beat per clock |
| `axis_demux` | One input to K outputs, chosen by `sel` between packets | 1 | 1 beat per clock |
| `axis_arbiter` | K inputs to one output, round robin, grant held until `tlast`, `m_tid` output | 1, or 2 when the grant moves | 1 beat per clock |
| `ram_sdp` | Simple dual-port RAM, byte write enables, optional output register | 1 or 2 | |
| `ram_tdp` | True dual-port RAM, byte write enables, optional output register | 1 or 2 | |

Helpers: `sync_fifo_ctrl` and `fifo_fwft_ctrl` (FIFO pointers, flags and read control), `sync_2ff`, `bin2gray`, `gray2bin`.

## How it works

**Skid buffer.** A fully registered stage cannot stop its source in the same clock in which its sink stops, because `s_tready` is a register. So one beat can arrive after the output has stalled. A second register, the skid, holds that beat. The figure above shows it: `s_tready` falls one clock after `m_tready`, the beat taken in between waits in the skid, and the order is kept.

**FIFO.** The data lives in a RAM with a registered read, which is what block RAM needs. The RAM's read register is also the FIFO's output register, so there is no extra multiplexer on `tdata`. A small controller fetches the next item as soon as that register is free, which gives first-word-fall-through and one item per clock. The full flag, the ready output and the almost-full and almost-empty flags are registers computed one clock ahead.

**Packet mode.** The read side sees items only up to a commit pointer, which moves when the last beat of a packet is written. A packet that ends with `s_drop`, or that is longer than the FIFO, is removed by moving the write pointer back to the commit pointer.

**Dual-clock FIFO.** Each side keeps its pointer in binary and in Gray code. Only the Gray copy crosses to the other clock, through two flip-flops. Consecutive Gray codes differ in one bit, so the other side always samples a value the pointer really held. A late pointer makes the write side see the FIFO fuller and the read side see it emptier than it is, which is safe [1].

**Width converter.** A byte buffer holds up to `S_BYTES + M_BYTES + min(S_BYTES, M_BYTES) − gcd(S_BYTES, M_BYTES)` bytes with a last-byte flag on each. Every clock it can append one input beat and remove one output beat. That buffer size is the smallest that never stalls the wider side.

**Arbiter.** The grant is a register that moves only between packets. After a packet it goes to the next waiting input in round-robin order. If only one input is active the grant stays parked on it, so that input does not lose a clock between packets.

## Read-during-write behaviour of the RAMs

`RDW_MODE` states what a read returns when the same word is written on the same clock edge.

| Block | `RDW_MODE` | Result | Hardware |
|---|---|---|---|
| `ram_sdp` | 0 | Old data | Plain template |
| `ram_sdp` | 1 | New data on the written lanes | Bypass: address comparator, data register and multiplexer |
| `ram_sdp` | 2 | Undefined (x in simulation) | Same as 0. Use when the clocks differ or collisions cannot happen |
| `ram_tdp` | 0 | Read-first on the writing port | |
| `ram_tdp` | 1 | Write-first on the writing port | |
| `ram_tdp` | 2 | No-change on the writing port | |

When one port of `ram_tdp` writes a word that the other port reads or writes on the same clock edge, the result depends on the device. Do not rely on it.

## Clock-domain crossings

`axis_async_fifo` is the only block with two clocks. The paths between them are the two Gray pointers into their synchronisers, and the RAM. Tell the timing tool so. Example constraints for Vivado, with `u_fifo` as the instance and 4 ns as the period of the faster clock:

```tcl
set_max_delay -datapath_only 4.0 \
    -from [get_cells u_fifo/wr_gray_r_reg[*]] -to [get_cells u_fifo/u_sync_wr/sr_reg[*]]
set_max_delay -datapath_only 4.0 \
    -from [get_cells u_fifo/rd_gray_r_reg[*]] -to [get_cells u_fifo/u_sync_rd/sr_reg[*]]
set_bus_skew 4.0 -from [get_cells u_fifo/wr_gray_r_reg[*]] -to [get_cells u_fifo/u_sync_wr/sr_reg[*]]
set_bus_skew 4.0 -from [get_cells u_fifo/rd_gray_r_reg[*]] -to [get_cells u_fifo/u_sync_rd/sr_reg[*]]
```

Cell names depend on the hierarchy and on synthesis settings, so check them in your design. The synchroniser flip-flops carry the `ASYNC_REG` attribute.

**Reset.** Each side has its own synchronous reset. A reset empties the FIFO only when both sides are reset together: the two resets must overlap for at least `SYNC_STAGES + 2` clocks of the slower clock, and can start and end in any order. Items accepted after `s_rst` goes low are kept.

## PPA

<!-- PPA-TABLE:BEGIN -->
| Config | Parameters | LUT | FF | BRAM | DSP | Fmax (MHz) | Dynamic power (mW) |
|---|---|--:|--:|--:|--:|--:|--:|
| `skid_w64` | DATA_W=64, MODE=2 | 37 | 133 | 0 | 0 | 775 | 4 |
| `skid_w512` | DATA_W=512, MODE=2 | 261 | 1,029 | 0 | 0 | 775 | 31 |
| `fifo_w8_d16` | DATA_W=8, DEPTH=16 | 30 (8 as RAM) | 28 | 0 | 0 | 775 | 3 |
| `fifo_w64_d512` | DATA_W=64, DEPTH=512, OUT_REG=1 | 41 | 35 | 1 | 0 | 637 | 13 |
| `fifo_w64_d4096` | DATA_W=64, DEPTH=4096, OUT_REG=1 | 53 | 44 | 0 (+1 URAM) | 0 | 600 | 17 |
| `fifo_pkt_w64_d512` | DATA_W=64, DEPTH=512, OUT_REG=1, PACKET_MODE=1 | 89 | 57 | 1 | 0 | 637 | 15 |
| `afifo_w32_d512` | DATA_W=32, DEPTH=512, OUT_REG=1 | 90 | 103 | 0.5 | 0 | 653 | 9 |
| `wconv_8to3` | S_BYTES=8, M_BYTES=3 | 359 | 151 | 0 | 0 | 500 | 38 |
| `wconv_4to8` | S_BYTES=4, M_BYTES=8 | 603 | 186 | 0 | 0 | 433 | 61 |
| `ram_tdp_36x1024` | DATA_W=36, ADDR_W=10, BYTE_W=9, OUT_REG=1 | 0 | 0 | 1 | 0 | 637 | 7 |
| `arbiter_k4_w64` | DATA_W=64, PORTS=4, REG_MODE=2 | 210 | 142 | 0 | 0 | 659 | 7 |

- **Vivado**: Vivado 2025.2, part `xczu7ev-ffvc1156-2-e` (ZCU104), out-of-context, placed and routed. Fmax is the lowest of three limits: the worst logic path, 1 / (clock period − WNS); the minimum clock period of the cells used, from the pulse-width checks of the timing report (637 MHz for a RAMB36, 600 MHz for an UltraRAM); and the 775 MHz limit of the clock buffer (DS925, speed grade -2), which an out-of-context run does not contain. BRAM counts RAMB36 tiles (a RAMB18 is 0.5); UltraRAM blocks are listed beside it.
- **Dynamic power** is Vivado's vectorless estimate at the constrained clock, so compare it between configurations, not against measurements.
- n/a means the run is missing or failed. Raw tool reports are not committed; the parsed CSV files are in [`ppa/results/`](ppa/results/).
<!-- PPA-TABLE:END -->

![LUTs, flip-flops and Fmax per configuration](docs/img/ppa.png)

All eleven configurations meet their clock constraint. The register slices and the 16-deep FIFO reach the 775 MHz clock-buffer limit of the device. The FIFOs and the RAM that use block RAM reach its minimum clock period (637 MHz), and the 4,096-deep FIFO, which Vivado maps to one UltraRAM, reaches 600 MHz for the same reason. The dual-clock FIFO was run with two 400 MHz clocks declared asynchronous and closes at 653 MHz. The width converters are the slowest blocks (433 and 500 MHz): in each clock they can append one input beat to the byte buffer and remove one output beat.

For `afifo_w32_d512` and `ram_tdp_36x1024` both clocks have the period of the run and are declared asynchronous to each other, so the result is the slower of the two sides and the paths between the clocks are not timed.

## Verification

For each single-clock block, a cycle model in `model/` gives the expected value of every output on every clock. The testbench replays the inputs and compares all outputs on all clocks. The model's output stream is also compared with a separate stream-level reference, so the cycle model and the RTL cannot be wrong in the same way without it showing.

| Block | Tests | What is covered |
|---|--:|---|
| `axis_register` | 120 | Three modes, five stall profiles, resets mid-stream |
| `axis_fifo` | 174 | Depths 2 to 1,024, packet mode with dropped and oversize packets, fill to full, drain to empty, read and write together at full and at empty, every flag on every clock |
| `axis_width_converter` | 350 | All 64 pairs of 1 to 8 bytes, packet lengths that are not multiples of either width |
| `axis_mux`, `axis_demux` | 126 | 2 to 8 ports, `sel` changing mid-packet and out of range |
| `axis_arbiter` | 77 | Round-robin order under saturation, parked grant, `m_tid` |
| `axis_async_fifo` | 240 | Clock ratios 1:1 (three phases), 3:7, 7:3, 1:10, 10:1 and two nearly equal clocks that drift; four stall profiles; reset sequences with either side first. 720,000 items, none lost, repeated or out of order |
| `ram_sdp`, `ram_tdp` | 168 | Widths 1 to 72 bits, byte lanes of 1, 7, 8 and 9 bits, all read-during-write modes, with and without the output register, against a reference memory |

In total 1,255 tests pass in about three minutes. `make quick` runs 180 of them in a few seconds. Ten planted bugs in the dual-clock FIFO and the RAMs were each caught by the new testbenches.

Limits: simulation cannot show metastability, so the dual-clock FIFO relies on its structure and on the timing constraints above. The blocks have been simulated and synthesized, not run on a board. AXI4-Stream side-band signals other than `tlast`, `tkeep` (width converter) and `tid` (arbiter output) are not carried; widen `tdata` to carry them.

## Running it

Needs Python 3 with matplotlib, Icarus Verilog and Verilator. `make synth` also needs Yosys. The OSS CAD Suite has all the tools.

```bash
make lint      # Verilator -Wall over 68 parameter sets
make quick     # short regression
make test      # full regression
make synth     # RAM inference checks and every PPA configuration
make figures   # docs/img/skid.png
```

On Windows use `make PY=python`.

## Repository layout

```
rtl/        one module per file
model/      cycle models and stream-level references
tb/         replay testbenches, and self-checking ones for the dual-clock FIFO and the RAMs
scripts/    regression, lint, synthesis check, figures, PPA report
ppa/        FPGA flow inputs, scripts and parsed results
docs/img/   figures
```

## References

1. C. E. Cummings, "Simulation and Synthesis Techniques for Asynchronous FIFO Design," SNUG San Jose, 2002.
2. Arm, *AMBA 4 AXI4-Stream Protocol Specification*, IHI 0051A, 2010.

## License

MIT. See [LICENSE](LICENSE).

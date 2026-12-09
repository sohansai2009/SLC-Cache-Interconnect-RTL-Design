# Coherent SLC Interconnect — RTL Design

A synthesizable SystemVerilog interconnect that connects four peripheral masters (Camera, Audio, CPU L3, GPU) to a four-bank System-Level Cache (SLC), with a snoop filter that keeps the L3 and GPU coherent. Designed from architecture/spec through RTL, randomized system-level verification, and synthesis + static timing analysis at **1 GHz** on the **Nangate 45 nm** open cell library (Yosys + OpenSTA).

---

## Architecture Overview

```
                     ┌──────────────────────────────────────────┐
   Camera  ──[SKB]──▶│                                          │──▶ Camera
   Audio   ──[SKB]──▶│          SLC_X_Bar (4×4 crossbar)        │──▶ Audio
   L3      ──[SKB]──▶│   per-bank round-robin + grant lock      │──▶ L3
   GPU     ──[SKB]──▶│   one outstanding request per peripheral │──▶ GPU
                     └────────────┬─────────────────────────────┘
                                  │  b_req / b_rsp  (×4 banks)
                    ┌─────────────▼─────────────────────────────┐      snoop req/rsp
                    │  Snoop Slice ×4  (16 sets × 4 ways, PLRU) │◀────────────────────▶ Snoop Arbiter ◀──▶ L3
                    │  · tracks which lines the L3 holds         │
                    │  · GPU request + filter hit → snoop L3     │
                    └────────────┬──────────────────────────────┘
                                 │  sl_req / sl_rsp  (×4)
                    ┌────────────▼──────────────────────────────┐
                    │          SLC Bank ×4                       │
                    │   64 sets × 4 ways, 64-byte lines          │
                    └────────────┬──────────────────────────────┘
                                 │  mem_req / mem_rsp
                              [DRAM ×4 channels]
```

`[SKB]` = 2-slot request-channel skid buffer. Responses go straight from the crossbar to the peripherals (no response skid buffers — see Key Design Decisions).

Address map: `addr[5:0]` byte offset, `addr[7:6]` bank / slice, `addr[13:8]` SLC set, `addr[11:8]` snoop-filter set.

---

## Key Design Decisions

| Decision | Rationale |
|---|---|
| **Request-channel skid buffers on every port** | Registers the peripheral inputs, which cuts the path input → crossbar grant → slice that limited timing. `req_ready` comes straight from a flop. Cost: +1 cycle request latency. |
| **No response skid buffers** | On the **L3** port they broke coherence (see [Why the L3 port has no response skid buffer](#why-the-l3-port-has-no-response-skid-buffer)). On the other ports they became the worst timing path (a 512-bit select driven by one flop) and nearly doubled power, with no real benefit. |
| **One outstanding request per peripheral** | Enforced in the crossbar (`outstanding[i]` until the response handshake). Responses return in order, so no transaction IDs are needed. A peripheral can still queue up to two more requests in its skid buffer. |
| **L3 frees a write-buffer entry only on `l3_req_xbar_accepted`** | The skid buffer accepts a request before the crossbar does. Crossbar acceptance is the point where the writeback is ordered at its slice; freeing earlier opens a window where nobody holds the latest data. |
| **Per-slot kill (`l3_main_kill` / `l3_skid_kill`)** | Lets L3 withdraw a writeback that is already inside its skid buffer when a GPU snoop takes the line. L3 tracks which slot holds it, so the interconnect needs two 1-bit strobes instead of a 26-bit address compare. |
| **Kill cycle: nothing enters main, `req_ready = 0`** | Main must go empty for one cycle so `x_req_valid` drops and the crossbar releases its locked grant. Refilling main in the kill cycle (by promotion or a new request) changed the request under a locked grant and delivered it to the wrong slice. |
| **Idle promotion** | After a kill, main can be empty while the skid slot is full. The skid entry moves up on the next clock without a crossbar handshake — otherwise it could never move. |
| **Skid-slot data loads whenever the slot is empty** | Skid data is only read when `skid_req_valid` is 1, so it doesn't need the crossbar-accept or kill decision. Only the valid bits use them. This took the grant logic off ~600 flop enables. |
| **Valid bits reset, data flops not reset** | Only `main_req_valid` / `skid_req_valid` (and other control state) take the synchronous reset; data/address/strobe flops don't, which removes a large reset fanout. |
| **Clean-eviction notices** | L3 tells the snoop filter when it drops a clean line, so the filter doesn't keep stale ("ghost") entries that could later evict real ones. |
| **Bank Pre_Lookup stage** | The 64-set tag/valid select is registered in a new Pre_Lookup state; Lookup only compares 4 tags. Took the bank's tag lookup off the critical path. Cost: +1 cycle per bank access. |
| **One-hot set vectors + AND-OR reduction** | Wide `array[set]` selects are built from a one-hot set vector instead of a binary-indexed mux, which reduces fanout on the set index. |
| **Data array black-boxed in synthesis** | `SLC_Bank_Data_Array.sv` is read with `-lib`, so SRAM timing is excluded. Timing is closed on control and datapath logic only. |

---

## Coherence Protocol

Only the L3 and GPU are coherent. The GPU does not cache; the snoop filter tracks which lines the L3 holds. Policy: **write-invalidate**.

### Snoop filter (per slice)
- An L3 **read** response installs the line in the filter; an L3 **writeback** response removes it.
- A **GPU** request that hits the filter snoops the L3 before going to the SLC. A miss goes straight to the SLC.
- The snoop request carries the full 64-bit write strobe; L3 ANDs it to tell a **full** write from a **partial** one.

### L3 snoop responses

| Snoop | Clean line in L3 | Dirty line in L3 |
|---|---|---|
| Read | `wb=0` | `wb=1` + data; line stays valid and dirty |
| Full write | invalidate, `wb=0` | invalidate, `wb=0` |
| Partial write | invalidate, `wb=0` | `wb=1` + data, invalidate |

- **Write-buffer hit:** `evict=1`, the entry is removed, and the queued writeback is cancelled — withdrawn if still in L3, killed if already in the skid buffer. `wb`/data follow the same table.
- With `wb=1`, the slice first writes the returned data to the SLC (WB_Req), then serves the GPU request.
- The slice invalidates its filter entry at the snoop-response handshake on a GPU write or when `evict=1`.
- `snp_rsp_evict` passes through the snoop arbiter to the slice whose snoop is being answered.

### L3 interface rules
1. **Free write-buffer entries on crossbar acceptance:** `l3_req_xbar_accepted = p_req_valid[L3] && p_req_ready[L3]`.
2. **Withdraw:** if a snooped writeback is still in L3 (not yet handed to the skid buffer), L3 drops `l3_req_valid`.
3. **Kill:** if it is already in the skid buffer, L3 pulses `l3_main_kill` or `l3_skid_kill` for **one cycle, no later than the snoop-response handshake**, for whichever slot holds it. L3 tracks the slots itself: push on its request handshake, pop on `l3_req_xbar_accepted`, remove on kill, and after a main kill the skid entry moves to main one cycle later.
4. Only writebacks are killed. The skid buffer also checks `write == 1` on the killed slot as a safety net.
5. **Clean-eviction notice** (`l3_clean_eviction_notice_req`): sent as its own request on the L3 port, carried through the skid buffer, and forwarded by the crossbar only to the bank it is granted to. The slice invalidates the entry **only on a filter hit** (a miss is a no-op), skips the SLC bank, and acks with `id = L3`. The ack's `rdata`/`write` are don't-care — safe because L3 has only one request outstanding at the crossbar.

### Why the L3 port has no response skid buffer
The snoop slice records "L3 holds line X" at its **response handshake** for L3's refill read. With a response skid buffer on the L3 port, that handshake happens when the refill enters the skid buffer — before L3 has actually received and installed the line. If a GPU request for the same line X arrives in that window, the filter hits, the slice snoops L3, and L3 answers with an **empty snoop response** because it does not have X yet:

1. **GPU read:** harmless. The slice forwards the read to the SLC bank and the GPU gets the correct data. L3 then installs its refill, which is the same clean data.
2. **GPU write:** coherence breaks. The slice forwards the write to the SLC and the GPU updates the line in the bank (and the filter entry is invalidated, as for any GPU write). L3 then takes the old refill data out of its response skid buffer and installs it — L3 now holds a **stale copy** of X that the snoop filter no longer tracks, so later GPU writes will not snoop it, and the CPU can read stale data or write it back over the GPU's data.

The randomized system test caught this ("snoop for a line L3 does not hold", followed by a stale L3 writeback). Removing the response skid buffer on the L3 port puts L3's receipt of the refill in the same cycle as the slice's filter update, which closes the window.

### Snoop arbiter
Round-robin over the four slices into a small buffer with three pointers: `wptr` (request stored), `send_ptr` (request sent to L3), `rptr` (response returned to its slice). Pending snoops = `send_ptr != wptr`; full/empty from `wptr`/`rptr`. In the current system only the GPU snoops and it has one outstanding request, so at most one snoop is in flight. The arbiter is sized for adding more coherent peripherals later.

---

## Module Inventory

| File | Module | Description |
|---|---|---|
| `SLC_Top_Level_InterConnect_With_Skid_Buffers.sv` | `slc_interconnect_with_skid_buffers` | **Top level** — request skid buffers, direct response path |
| `Interconnect_Top_Level_Block.sv` | `slc_interconnect` | Earlier top without skid buffers (reference) |
| `SLC_X_Bar.sv` | `SLC_X_Bar` | 4×4 crossbar; per-bank round-robin with grant lock, parallel grant, outstanding tracking, response routing by ID |
| `Snoop_Slice.sv` | `snoop_slice` | 16-set × 4-way PLRU snoop filter; FSM for snoop, writeback and SLC requests |
| `Snoop_Arbiter.sv` | `snoop_arb` | Slices → L3 snoop channel (see above) |
| `SLC_Bank.sv` | `slc_bank` | 64-set × 4-way write-back cache bank; PLRU victim selection; Pre_Lookup stage |
| `SLC_Bank_Data_Array.sv` | `slc_data_array` | Data array model (black-boxed in synthesis) |
| `Skid_Buffer_Req_Channel.sv` | `req_skid_buffer` | 2-slot request skid buffer with per-slot kill |
| `Req_Channel_Aggregator.sv` | `req_channel_aggregator` | Wiring: skid buffers → crossbar `p_req_*` arrays |
| `Skid_Buffer_Resp_Channel.sv` | `rsp_skid_buffer` | 2-slot response skid buffer (**not used** in the top; kept for reference) |
| `Rsp_Channel_Distributor.sv` | `rsp_channel_distributor` | Wiring: crossbar `p_rsp_*` → ports |
| `CLKGATE_X1.sv` | `CLKGATE_X1` | Simulation/lint model of the Nangate clock-gate cell |

Clock gates in the SLC bank: request registers (on request handshake), set/tag registers (Lookup), tag array write (refill).

---

## Peripheral Ports

| Index | Peripheral | Coherent | Notes |
|---|---|---|---|
| 0 | Camera | No | Reads/writes to its own address region |
| 1 | Audio | No | Reads/writes to its own address region |
| 2 | L3 | Yes | Refills, writebacks, clean-eviction notices; answers snoops; kill/accept interface |
| 3 | GPU | Yes | Requests that hit the snoop filter snoop the L3 first |

---

## Results

| Metric | Value |
|---|---|
| Clock | 1 GHz (1.0 ns), 50 ps uncertainty, 200 ps I/O delay |
| Worst setup slack | **+0.072 ns** (synthesis-level: ideal clock, before place & route) |
| Worst hold slack | +0.028 ns |
| Total power (vectorless, OpenSTA) | ~107 mW (≈83% sequential) |
| Latency cost of timing fixes | +1 cycle (request skid buffer), +1 cycle per bank access (Pre_Lookup) |

Current limiting path: a peripheral's request valid → crossbar per-bank round-robin grant → L3 accept → L3 skid-buffer control → main-slot data enables.

Timing-closure patterns used along the way: high-fanout nets (buffering / upsizing, removing unneeded loads), wide indexed selects (one-hot vectors with AND-OR reduction), parallel grant computation, decoupling data enables from control decisions, and adding a pipeline stage where a wide select fed a decision in the same cycle.

---

## Verification

- **Randomized full-system testbench** (Verilator), AI-assisted: models of the L3 (cache, write buffer, snoop responder, notices, kill/accept with its own slot tracking), GPU, camera, audio and four DRAM channels.
- **Checks:**
  - data against a reference memory at every slice handshake and response
  - phantom or misrouted requests
  - response and stability rules
  - L3 request order
  - kill targets
  - L3's slot copy matching the skid buffer every cycle
  - no dirty line refilled over without a DRAM writeback
  - snoop-filter contents matching the L3's at every quiet point
  - hang watchdog
- **Regression:** 16 seeds (normal and stress settings), ~363–383K checks per seed, **0 errors**.
- Unit testbenches for the request skid buffer (random traffic, backpressure and kills against a FIFO reference) and the response skid buffer.

---

## Limitations

- One outstanding request per peripheral; at most one snoop in flight.
- Verified by random simulation only — no formal verification of the coherence protocol.
- Academic flow: Nangate 45 nm, Yosys/OpenSTA, ideal clock, no place & route, no SRAM macros (tags in flops), vectorless power.

---

## Synthesis & STA Flow

All scripts are in `synth/scripts/`; outputs go to `synth/reports/`.

```bash
# From synth/
yosys -l reports/slc_interconnect_skid_synth.log scripts/synth_top_skid.ys   # top level
sta scripts/sta_top.tcl                                                       # top-level STA
```

Per-block scripts: `synth_slc_xbar.ys`, `synth_snoop_slice.ys`, `synth_snoop_arb.ys`, `synth_slc_bank.ys` and the matching `sta_*.tcl`.

The synthesis script reads the data array with `-lib` (black box), flattens the hierarchy, and runs ABC with a 500 ps delay target.

SDC (`slc_interconnect.sdc`): 1.0 ns clock, 50 ps uncertainty, 200 ps input/output delay, `BUF_X2` driving cell on inputs, `set_load 2.0` on outputs, reset as a false path with an ideal input transition.

The Nangate 45 nm library (`NangateOpenCellLibrary_typical.lib`) is not included; download it from its official source and place it in `synth/lib/`.

---

## Repository Structure

```
├── synth/
│   ├── rtl/      # SystemVerilog sources
│   ├── tb/       # system and unit testbenches
│   ├── scripts/  # Yosys (.ys), OpenSTA (.tcl), SDC
│   ├── lib/      # Nangate library (not committed)
│   └── reports/  # synthesis logs, netlists, STA reports (not committed)
├── .gitignore
└── README.md
```

Not committed (see `.gitignore`): Verilator build folders, generated netlists and reports, the cell library.

---

## Design Parameters

| Parameter | Default | Description |
|---|---|---|
| `ADDR_W` | 32 | Byte address width |
| `LINE_BYTES` | 64 | Cache line size (512-bit data bus) |
| `N_BANKS` | 4 | SLC banks / snoop slices |
| `N_PERIPH` | 4 | Peripheral ports |
| `ID_W` | 4 | Request ID width (source port index) |
| `NUM_SETS` / `NUM_WAYS` (slice) | 16 / 4 | Snoop filter geometry |
| `SETS` / `WAYS` (bank) | 64 / 4 | SLC bank geometry |

# Territory Capture — micro:bit v2

> A two-player reaction-based territory capture game written in bare-metal ARM Thumb-2 Assembly, running on the **nRF52833** (ARM Cortex-M4F) microcontroller.

**Authors:** Mohit Charan Reedy M (BC2025063) · Devansh Dhoka (IC2025012)  
**Course:** EGC 121 — Computer Architecture  
**Status:** Ready to deploy

---

## Table of Contents

- [Gameplay](#gameplay)
- [Hardware](#hardware)
- [Project Structure](#project-structure)
- [Building](#building)
- [Flashing](#flashing)
- [Implementation Overview](#implementation-overview)
- [Register Map](#register-map)
- [Known Limitations & Future Work](#known-limitations--future-work)

---

## Gameplay

The 5×5 LED matrix is divided into three zones at the start of each game:

| Rows | Zone |
|------|------|
| 0–1  | Player 1 territory (solid lit) |
| 2    | Battle line (alternating LEDs) |
| 3–4  | Player 2 territory (unlit) |

Each round proceeds as follows:

1. The battle line animates left-to-right, revealing one LED at a time.
2. Both players race to press their button once the line is fully visible.
3. The first player to press wins the round.
4. The battle line shifts: a **P1 win** moves it down (+1 row); a **P2 win** moves it up (−1 row).

**Win condition:** Push the battle line to row 4 (Player 1 wins) or row 0 (Player 2 wins). A victory animation plays on the full matrix.

### Controls

| Button | Pin   | Player |
|--------|-------|--------|
| A      | P0.14 | Player 1 |
| B      | P0.23 | Player 2 |

Both buttons are **active-LOW** with internal pull-ups enabled.

---

## Hardware

- **Board:** BBC micro:bit v2
- **MCU:** Nordic nRF52833 — ARM Cortex-M4F, 64 MHz RC clock, 128 KB SRAM
- **Display:** 5×5 LED matrix (row/column multiplexed, active-HIGH rows / active-LOW columns)
- **Input:** 2× tactile buttons (Button A & Button B)

### LED Matrix Pin Mapping

| Signal | Pin   | GPIO Bank |
|--------|-------|-----------|
| ROW 1  | P0.21 | P0 |
| ROW 2  | P0.22 | P0 |
| ROW 3  | P0.15 | P0 |
| ROW 4  | P0.24 | P0 |
| ROW 5  | P0.19 | P0 |
| COL 1  | P0.28 | P0 |
| COL 2  | P0.11 | P0 |
| COL 3  | P0.31 | P0 |
| COL 4  | P1.05 | **P1** |
| COL 5  | P0.30 | P0 |

> ⚠️ COL 4 lives on the **P1 bank** and requires a separate write to `P1_BASE`.

---

## Project Structure

```
territory_capture.s   # Full source — vector table, rodata, and game logic
nrf52833.ld           # Linker script (flash origin, SRAM layout)
README.md             # This file
```

---

## Building

Requires the **ARM bare-metal toolchain** (`arm-none-eabi-*`).

### Install toolchain (Ubuntu / Debian)

```bash
sudo apt install gcc-arm-none-eabi binutils-arm-none-eabi
```

### Assemble, link, and convert

```bash
# 1. Assemble
arm-none-eabi-as -mcpu=cortex-m4 -mthumb -o territory.o territory_capture.s

# 2. Link
arm-none-eabi-ld -T nrf52833.ld -o territory.elf territory.o

# 3. Convert to Intel HEX (for flashing via USB drag-and-drop)
arm-none-eabi-objcopy -O ihex territory.elf territory.hex
```

---

## Flashing

1. Connect the micro:bit via USB — it mounts as a mass-storage drive (`MICROBIT`).
2. Copy `territory.hex` onto the drive:

```bash
cp territory.hex /media/$USER/MICROBIT/
```

The board reboots automatically and the game starts immediately.

---

## Implementation Overview

### Hardware Initialization

All GPIO setup happens once at reset via `Reset_Handler`. Row pins are configured as outputs (`CNF_OUT`); button pins are configured as inputs with pull-ups (`CNF_IN_PU`). The P1 bank is configured independently for COL 4.

### Display — Persistence of Vision (POV)

Each main loop iteration allocates **8 bytes on the stack** as a frame buffer (5 pattern bytes, 3 bytes padding). The 5×5 matrix is scanned row-by-row at roughly **2,100 Hz** — fast enough that the human eye perceives a steady image. After the scan the stack allocation is released.

Pattern bytes use a 5-bit encoding: `bit4=COL1 … bit0=COL5`; a `1` means the LED is **on**.

### Finite State Machine

Game state is held in register `r5`:

| Value | Phase | Description |
|-------|-------|-------------|
| `0`   | `PHASE_ANIMATE`  | Battle line sweeps L→R one LED at a time |
| `1`   | `PHASE_WAITING`  | Polling buttons, waiting for a press |
| `2`   | `PHASE_GAMEOVER` | Victory animation loops indefinitely |

State transitions are dispatched with `CMP` / `BEQ` at the end of every display frame.

### Button Debounce

A frame counter in `r9` (≈ 19 ms lockout at 64 MHz) prevents the CPU from detecting mechanical bounce as multiple presses.

### Victory Animation

Ten pre-defined 5-byte frames stored in `.rodata` (`victory_frames[]`) produce an expanding diamond / radial flash pattern. Each frame is held for 30 display frames (≈ 420 ms) before advancing. The animation loops indefinitely until the board is reset.

---

## Register Map

| Register | Role |
|----------|------|
| `r4` | `battle_row` — current battle line row index (0–4) |
| `r5` | `game_phase` — FSM state (0 / 1 / 2) |
| `r6` | `anim_col` — animation column progress (0–5) |
| `r7` | `frame_counter` — general-purpose frame timer |
| `r8` | `winner` — 0 = none, 1 = P1, 2 = P2 |
| `r9` | `debounce` — button lockout countdown |
| `r10` | `win_frame` — victory animation frame index |
| `r0–r3` | Scratch registers (not preserved across phases) |

---



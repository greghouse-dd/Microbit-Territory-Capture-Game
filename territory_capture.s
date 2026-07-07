@ ================================================================
@ micro:bit v2 — Territory Capture Game
@ ================================================================
@ Target    : nRF52833  (ARM Cortex-M4F, Thumb-2 ISA)
@ Assembler : arm-none-eabi-as
@ Linker    : arm-none-eabi-ld  (use nrf52833.ld)
@
@ Build:
@   arm-none-eabi-as -mcpu=cortex-m4 -mthumb -o territory.o territory_capture.s
@   arm-none-eabi-ld -T nrf52833.ld -o territory.elf territory.o
@   arm-none-eabi-objcopy -O binary territory.elf territory.bin
@
@ Game Description:
@   Two-player reaction-based territory capture on the 5×5 LED matrix.
@
@   Initial State:
@     Rows 0-1  : Player 1 territory (lit solid)
@     Row  2    : Battle line (alternating LEDs)
@     Rows 3-4  : Player 2 territory (unlit)
@
@   Each round:
@     1. Battle line animates left-to-right (one LED at a time)
@     2. Both players race to press their button
@     3. First to press wins the round
@     4. Battle line shifts: P1 win → row moves down (+1)
@                            P2 win → row moves up  (-1)
@
@   Win condition:
@     Battle line reaches row 4 → Player 1 wins
@     Battle line reaches row 0 → Player 2 wins
@     A victory animation plays on win
@
@   Controls:
@     Button A (P0.14) → Player 1
@     Button B (P0.23) → Player 2
@
@ ================================================================
@ Register Allocation (preserved across loops)
@ ================================================================
@   r4  = battle_row      : current row index of the battle line (0-4)
@   r5  = game_phase      : 0=ANIMATE, 1=WAITING, 2=GAMEOVER
@   r6  = anim_col        : current column in battle-line animation (0-4)
@   r7  = frame_counter   : general-purpose frame timer
@   r8  = winner          : 0=none, 1=P1, 2=P2
@   r9  = debounce        : button debounce counter
@   r10 = win_frame       : victory animation frame counter
@
@ r0-r3 used freely as scratch within each phase
@ ================================================================

    .syntax unified
    .cpu    cortex-m4
    .thumb

@ ----------------------------------------------------------------
@ nRF52833 GPIO peripheral registers
@ ----------------------------------------------------------------
    .equ    P0_BASE,        0x50000000
    .equ    P1_BASE,        0x50000300
    .equ    GPIO_OUTSET,    0x508
    .equ    GPIO_OUTCLR,    0x50C
    .equ    GPIO_IN,        0x510
    .equ    GPIO_DIRSET,    0x518
    .equ    GPIO_PIN_CNF,   0x700

    .equ    CNF_OUT,        0x00000003
    .equ    CNF_IN_PU,      0x0000000C

@ ----------------------------------------------------------------
@ LED matrix pin mapping  (same as reference code)
@ ----------------------------------------------------------------
    .equ    ROW1_BIT,       (1 << 21)
    .equ    ROW2_BIT,       (1 << 22)
    .equ    ROW3_BIT,       (1 << 15)
    .equ    ROW4_BIT,       (1 << 24)
    .equ    ROW5_BIT,       (1 << 19)
    .equ    ALL_ROWS,       ROW1_BIT|ROW2_BIT|ROW3_BIT|ROW4_BIT|ROW5_BIT

    .equ    COL1_BIT,       (1 << 28)   @ P0.28
    .equ    COL2_BIT,       (1 << 11)   @ P0.11
    .equ    COL3_BIT,       (1 << 31)   @ P0.31
    .equ    COL4_BIT,       (1 <<  5)   @ P1.05  ← on P1 bank
    .equ    COL5_BIT,       (1 << 30)   @ P0.30
    .equ    ALL_COLS_P0,    COL1_BIT|COL2_BIT|COL3_BIT|COL5_BIT

@ ----------------------------------------------------------------
@ Button pins
@ ----------------------------------------------------------------
    .equ    BTN_A_PIN,      14          @ P0.14  active-LOW
    .equ    BTN_B_PIN,      23          @ P0.23  active-LOW

@ ----------------------------------------------------------------
@ Timing  (64 MHz RC clock)
@ ----------------------------------------------------------------
    .equ    ROW_DELAY,      3000        @ ~94 µs per row  → ~2.1 kHz refresh
    .equ    ANIM_FRAMES,    60          @ frames each animation column is held
    .equ    DEBOUNCE,       40          @ 40 frames ≈ 19 ms lockout
    .equ    WIN_FRAMES,     300         @ total frames for victory animation

@ ----------------------------------------------------------------
@ Game phase constants
@ ----------------------------------------------------------------
    .equ    PHASE_ANIMATE,  0           @ battle line animating L→R
    .equ    PHASE_WAITING,  1           @ waiting for a button press
    .equ    PHASE_GAMEOVER, 2           @ a player has won the game

@ ----------------------------------------------------------------
@ Pattern byte encoding  (matches reference code exactly)
@   bit4→COL1  bit3→COL2  bit2→COL3  bit1→COL4  bit0→COL5
@   1=ON  0=OFF
@ ----------------------------------------------------------------
    .equ    P1_SOLID,       0x1F        @ 11111  — full row lit (P1 territory)
    .equ    P2_BLANK,       0x00        @ 00000  — row unlit   (P2 territory)
    .equ    BATTLE_EVEN,    0x15        @ 10101  — alternating (cols 1,3,5 on)
    .equ    BATTLE_ODD,     0x0A        @ 01010  — alternating (cols 2,4 on)

@ ================================================================
@ Vector Table  (must sit at flash origin 0x0000_0000)
@ ================================================================
    .section .vectors, "a", %progbits
    .align  2
_vec_table:
    .long   0x20020000          @ [0]  Initial SP (128 KB SRAM top)
    .long   Reset_Handler       @ [1]  Reset — program entry point
    .long   Fault_Handler       @ [2]  NMI
    .long   Fault_Handler       @ [3]  HardFault
    .long   Fault_Handler       @ [4]  MemManage
    .long   Fault_Handler       @ [5]  BusFault
    .long   Fault_Handler       @ [6]  UsageFault
    .long   0, 0, 0, 0          @ [7-10] Reserved
    .long   Fault_Handler       @ [11] SVCall
    .long   Fault_Handler       @ [12] DebugMon
    .long   0                   @ [13] Reserved
    .long   Fault_Handler       @ [14] PendSV
    .long   Fault_Handler       @ [15] SysTick

@ ================================================================
@ Read-only data  (.rodata)
@ ================================================================
    .section .rodata, "a", %progbits
    .align  2

@ ----------------------------------------------------------------
@ row_masks[]  —  P0 bitmask for each of the 5 row pins
@ ----------------------------------------------------------------
row_masks:
    .long   ROW1_BIT
    .long   ROW2_BIT
    .long   ROW3_BIT
    .long   ROW4_BIT
    .long   ROW5_BIT

@ ----------------------------------------------------------------
@ anim_col_patterns[]
@   Five bytes; byte N has exactly columns 0..N lit on the battle row.
@   Used during PHASE_ANIMATE to reveal the battle line one LED at a time.
@
@   col lit:   none    C1     C1-C2   C1-C3   C1-C4   C1-C5
@   bit mask:  0x00    0x10   0x18    0x1C    0x1E    0x1F
@ ----------------------------------------------------------------
anim_col_patterns:
    .byte   0x00    @ 0 columns lit  (anim_col = 0, nothing yet)
    .byte   0x10    @ col 1 only     (bit 4 = COL1)
    .byte   0x18    @ col 1-2        (bits 4,3)
    .byte   0x1C    @ col 1-3        (bits 4,3,2)
    .byte   0x1E    @ col 1-4        (bits 4,3,2,1)
    .byte   0x1F    @ col 1-5 (full) (bits 4,3,2,1,0)
    .align  2

@ ----------------------------------------------------------------
@ victory_frames[]
@   Ten distinct 5-byte display frames for the win animation.
@   Each frame is 5 bytes, one per matrix row (same bit encoding).
@
@   The animation cycles through these, producing an expanding
@   diamond / radial flash effect centred on the matrix.
@
@   Frame 0  — centre only:        ..#..
@   Frame 1  — cross:              .###.  (expanded)
@   Frame 2  — full cross+diag:    #####  (full rows 1,3 + centre)
@   Frame 3  — full bright:        all on
@   Frame 4  — all off             (dark flash)
@   Frame 5-9 repeat 0-4 in reverse for a pulse effect
@ ----------------------------------------------------------------
victory_frames:
    @ Frame 0 — single centre pixel
    .byte   0x00, 0x00, 0x04, 0x00, 0x00
    @ Frame 1 — small diamond
    .byte   0x00, 0x04, 0x0E, 0x04, 0x00
    @ Frame 2 — larger diamond
    .byte   0x04, 0x0E, 0x1F, 0x0E, 0x04
    @ Frame 3 — full bright (all on)
    .byte   0x1F, 0x1F, 0x1F, 0x1F, 0x1F
    @ Frame 4 — dark flash
    .byte   0x00, 0x00, 0x00, 0x00, 0x00
    @ Frame 5 — large diamond (mirror of frame 2)
    .byte   0x04, 0x0E, 0x1F, 0x0E, 0x04
    @ Frame 6 — small diamond (mirror of frame 1)
    .byte   0x00, 0x04, 0x0E, 0x04, 0x00
    @ Frame 7 — single centre pixel (mirror of frame 0)
    .byte   0x00, 0x00, 0x04, 0x00, 0x00
    @ Frame 8 — full bright
    .byte   0x1F, 0x1F, 0x1F, 0x1F, 0x1F
    @ Frame 9 — dark flash
    .byte   0x00, 0x00, 0x00, 0x00, 0x00
    .align  2

@ Total victory frames
    .equ    N_WIN_FRAMES,   10
    @ Frames to hold each victory_frame image before switching
    .equ    WIN_FRAME_HOLD, 30          @ ~14 ms × 30 ≈ 420 ms per frame

@ ================================================================
@ Code
@ ================================================================
    .section .text, "ax", %progbits
    .align  2

@ ----------------------------------------------------------------
@ Fault_Handler  —  safe infinite loop on any unhandled exception
@ ----------------------------------------------------------------
    .thumb_func
Fault_Handler:
    b       Fault_Handler

@ ================================================================
@ Reset_Handler  —  program entry point
@ ================================================================
    .thumb_func
Reset_Handler:

@ ────────────────────────────────────────────────────────────────
@ 1. GPIO Initialisation  (identical to reference code)
@ ────────────────────────────────────────────────────────────────

    ldr     r0, =P0_BASE

    @ Row pins → output
    ldr     r1, =ALL_ROWS
    str     r1, [r0, #GPIO_DIRSET]

    @ P0 column pins → output
    ldr     r1, =ALL_COLS_P0
    str     r1, [r0, #GPIO_DIRSET]

    @ Default: rows LOW (off), P0 cols HIGH (LEDs off, active-LOW)
    ldr     r1, =ALL_ROWS
    str     r1, [r0, #GPIO_OUTCLR]
    ldr     r1, =ALL_COLS_P0
    str     r1, [r0, #GPIO_OUTSET]

    @ COL4 on P1.5 — configure separately
    ldr     r2, =P1_BASE
    movs    r1, #COL4_BIT
    str     r1, [r2, #GPIO_DIRSET]
    str     r1, [r2, #GPIO_OUTSET]

    @ Button A (P0.14) → input, pull-up
    ldr     r1, =CNF_IN_PU
    str     r1, [r0, #(GPIO_PIN_CNF + 4*BTN_A_PIN)]

    @ Button B (P0.23) → input, pull-up
    str     r1, [r0, #(GPIO_PIN_CNF + 4*BTN_B_PIN)]

@ ────────────────────────────────────────────────────────────────
@ 2. Game State Initialisation
@ ────────────────────────────────────────────────────────────────
    movs    r4, #2              @ battle_row = 2  (centre row)
    movs    r5, #PHASE_ANIMATE  @ phase = ANIMATE
    movs    r6, #0              @ anim_col = 0 (start of animation)
    mov     r7, #ANIM_FRAMES    @ frame_counter = ANIM_FRAMES (first hold)
    movs    r8, #0              @ winner = none
    movs    r9, #0              @ debounce = 0
    mov     r10, #0             @ win_frame = 0

@ ================================================================
@ Main Loop
@
@ Structure:
@   Each iteration scans all 5 display rows (one full refresh frame).
@   After the display scan, game logic executes based on phase:
@
@     PHASE_ANIMATE : advance battle-line animation column by column
@     PHASE_WAITING : poll buttons; first press wins the round
@     PHASE_GAMEOVER: cycle victory animation until next reset
@ ================================================================
.Lmain:

@ ────────────────────────────────────────────────────────────────
@ 3. Build the current display frame into RAM
@
@   display[5] holds one pattern byte per row:
@     rows 0 .. battle_row-1  → P1_SOLID  (lit)
@     row  battle_row         → computed from phase/anim_col
@     rows battle_row+1 .. 4  → P2_BLANK  (unlit)
@
@   We build this on the stack each frame.
@   Stack layout after PUSH and 5× STRB:
@     SP+0 = display[0], SP+1 = display[1], ... SP+4 = display[4]
@ ────────────────────────────────────────────────────────────────

    @ Allocate 8 bytes on stack (5 bytes needed, aligned to 8)
    sub     sp, sp, #8

    @ Fill rows above the battle line with P1_SOLID
    movs    r0, #0              @ r0 = row index
.Lfill_p1:
    cmp     r0, r4
    bge     .Lfill_battle
    movs    r1, #P1_SOLID
    strb    r1, [sp, r0]
    adds    r0, r0, #1
    b       .Lfill_p1

    @ Battle row — compute byte based on current phase
.Lfill_battle:
    cmp     r5, #PHASE_ANIMATE
    bne     .Lbattle_full

    @ PHASE_ANIMATE: look up anim_col_patterns[anim_col]
    ldr     r1, =anim_col_patterns
    ldrb    r1, [r1, r6]        @ r1 = partial battle pattern
    strb    r1, [sp, r4]
    b       .Lfill_p2

.Lbattle_full:
    @ PHASE_WAITING or GAMEOVER: full battle row lit (0x1F)
    cmp     r5, #PHASE_GAMEOVER
    beq     .Lfill_victory_frame @ game over → skip normal display

    movs    r1, #0x1F
    strb    r1, [sp, r4]

    @ Fill rows below battle line with P2_BLANK
.Lfill_p2:
    adds    r0, r4, #1          @ start from row after battle line
.Lfill_p2_loop:
    cmp     r0, #5
    bge     .Ldisplay_ready
    movs    r1, #P2_BLANK
    strb    r1, [sp, r0]
    adds    r0, r0, #1
    b       .Lfill_p2_loop

.Ldisplay_ready:
    b       .Lscan_start

    @ PHASE_GAMEOVER: copy a frame from victory_frames[]
.Lfill_victory_frame:
    ldr     r0, =victory_frames
    @ r10 = current win_frame index (0..N_WIN_FRAMES-1)
    @ Each victory frame is 5 bytes wide
    movs    r1, #5
    mul     r2, r10, r1         @ r2 = win_frame * 5 (byte offset)
    adds    r2, r0, r2          @ r2 = pointer to current frame
    @ Copy 5 bytes into display buffer on stack
    ldrb    r1, [r2, #0]
    strb    r1, [sp, #0]
    ldrb    r1, [r2, #1]
    strb    r1, [sp, #1]
    ldrb    r1, [r2, #2]
    strb    r1, [sp, #2]
    ldrb    r1, [r2, #3]
    strb    r1, [sp, #3]
    ldrb    r1, [r2, #4]
    strb    r1, [sp, #4]

@ ────────────────────────────────────────────────────────────────
@ 4. Multiplexed Row Scan  (drives the physical LEDs)
@
@   For each row 0-4:
@     a) Blank all rows and all columns
@     b) Drive LOW the column pins whose bits are set in display[row]
@     c) Drive HIGH the row pin to enable that row
@     d) Busy-wait ROW_DELAY cycles (persistence-of-vision hold)
@ ────────────────────────────────────────────────────────────────
.Lscan_start:
    movs    r3, #0              @ r3 = row scan index (0-4)

.Lrow_loop:
    @ Load the pattern byte for this row from stack buffer
    ldrb    r0, [sp, r3]        @ r0 = display[row]

    @ Blank the display: rows LOW, all P0 cols HIGH, P1 COL4 HIGH
    ldr     r1, =P0_BASE
    ldr     r2, =ALL_ROWS
    str     r2, [r1, #GPIO_OUTCLR]
    ldr     r2, =ALL_COLS_P0
    str     r2, [r1, #GPIO_OUTSET]
    ldr     r2, =P1_BASE
    movs    r12, #COL4_BIT
    str     r12, [r2, #GPIO_OUTSET]

    @ Build OUTCLR mask for lit columns (columns are active-LOW)
    @ A 1 in the pattern byte means LED on → drive that col pin LOW
    push    {r2}                @ save P1_BASE
    movs    r2, #0              @ r2 = P0 OUTCLR accumulator

    tst     r0, #(1 << 4)       @ bit4 → COL1 (P0.28)
    it      ne
    orrne   r2, r2, #COL1_BIT

    tst     r0, #(1 << 3)       @ bit3 → COL2 (P0.11)
    it      ne
    orrne   r2, r2, #COL2_BIT

    tst     r0, #(1 << 2)       @ bit2 → COL3 (P0.31)
    it      ne
    orrne   r2, r2, #COL3_BIT

    tst     r0, #(1 << 0)       @ bit0 → COL5 (P0.30)
    it      ne
    orrne   r2, r2, #COL5_BIT

    str     r2, [r1, #GPIO_OUTCLR]  @ drive selected P0 cols LOW

    @ COL4 (P1.5) — handled separately
    pop     {r2}                @ restore P1_BASE
    tst     r0, #(1 << 1)       @ bit1 → COL4
    beq     .Lno_col4
    movs    r12, #COL4_BIT
    str     r12, [r2, #GPIO_OUTCLR]
.Lno_col4:

    @ Enable current row: drive its pin HIGH
    ldr     r2, =row_masks
    ldr     r2, [r2, r3, lsl #2]
    ldr     r1, =P0_BASE
    str     r2, [r1, #GPIO_OUTSET]

    @ Hold for ROW_DELAY cycles (busy-wait, ~94 µs)
    ldr     r2, =ROW_DELAY
.Ldelay:
    subs    r2, r2, #1
    bne     .Ldelay

    @ Next row
    adds    r3, r3, #1
    cmp     r3, #5
    blt     .Lrow_loop

    @ Deallocate display buffer from stack
    add     sp, sp, #8

@ ────────────────────────────────────────────────────────────────
@ 5. Game Logic  (runs once per full display frame, ≈ 0.47 ms)
@ ────────────────────────────────────────────────────────────────

    @ Dispatch to the handler for the current phase
    cmp     r5, #PHASE_ANIMATE
    beq     .Lphase_animate
    cmp     r5, #PHASE_WAITING
    beq     .Lphase_waiting
    b       .Lphase_gameover

@ ────────────────────────────────────────────────────────────────
@ 5a. PHASE_ANIMATE
@
@   Each column of the battle line is revealed one at a time.
@   ANIM_FRAMES display frames are spent on each column position.
@   After the final column (anim_col == 5) the phase switches to
@   PHASE_WAITING and the debounce lockout is cleared.
@ ────────────────────────────────────────────────────────────────
.Lphase_animate:
    subs    r7, r7, #1          @ decrement per-column hold timer
    bgt     .Lmain              @ still holding → next frame

    @ Timer expired — advance animation column
    adds    r6, r6, #1          @ anim_col++
    cmp     r6, #5
    blt     .Lnew_anim_col      @ columns 1-4: reset timer, stay in ANIMATE

    @ anim_col reached 5 → full battle row lit, switch to WAITING
    movs    r6, #5              @ clamp (safety)
    movs    r5, #PHASE_WAITING  @ phase = WAITING
    movs    r9, #0              @ clear debounce (fresh round)
    b       .Lmain

.Lnew_anim_col:
    mov     r7, #ANIM_FRAMES    @ reload hold timer for next column
    b       .Lmain

@ ────────────────────────────────────────────────────────────────
@ 5b. PHASE_WAITING
@
@   Poll Button A and Button B each frame.
@   A frame-count debounce (r9) prevents multiple triggers from
@   one physical press.
@
@   On a confirmed press:
@     • Adjust battle_row (clamped to 0-4)
@     • If battle_row hits 0 or 4 → transition to PHASE_GAMEOVER
@     • Otherwise reset animation state for the next round
@ ────────────────────────────────────────────────────────────────
.Lphase_waiting:

    @ Debounce guard: skip button poll while counter is active
    subs    r9, r9, #1
    bgt     .Lmain

    @ Read all P0 pin levels in one shot
    ldr     r0, =P0_BASE
    ldr     r1, [r0, #GPIO_IN]  @ r1 = all P0 pin states

    @ ── Test Button A (P0.14, active-LOW) ───────────────────────
    lsrs    r2, r1, #BTN_A_PIN  @ shift P0.14 → bit 0
    tst     r2, #1
    bne     .Lcheck_btn_b       @ bit is HIGH → not pressed

    @ Button A pressed → Player 1 wins this round
    @ battle_row moves DOWN (+1) — P1 expands territory
    adds    r4, r4, #1
    cmp     r4, #4
    ble     .Lp1_no_gameover

    @ battle_row == 4 (or beyond) → P1 wins the game
    movs    r4, #4              @ clamp
    movs    r8, #1              @ winner = P1
    movs    r5, #PHASE_GAMEOVER
    mov     r10, #0             @ reset victory animation frame
    mov     r7, #WIN_FRAME_HOLD @ load first frame hold timer
    b       .Lmain

.Lp1_no_gameover:
    b       .Lround_won

    @ ── Test Button B (P0.23, active-LOW) ───────────────────────
.Lcheck_btn_b:
    lsrs    r2, r1, #BTN_B_PIN  @ shift P0.23 → bit 0
    tst     r2, #1
    bne     .Lmain              @ bit is HIGH → not pressed

    @ Button B pressed → Player 2 wins this round
    @ battle_row moves UP (-1) — P2 expands territory
    subs    r4, r4, #1
    bge     .Lp2_no_gameover

    @ battle_row underflowed below 0 → P2 wins the game
    movs    r4, #0              @ clamp
    movs    r8, #2              @ winner = P2
    movs    r5, #PHASE_GAMEOVER
    mov     r10, #0
    mov     r7, #WIN_FRAME_HOLD
    b       .Lmain

.Lp2_no_gameover:

    @ ── Common round-won path ────────────────────────────────────
    @ Reset for the next round: restart animation from column 0
.Lround_won:
    movs    r5, #PHASE_ANIMATE  @ back to animation phase
    movs    r6, #0              @ anim_col = 0
    mov     r7, #ANIM_FRAMES    @ reload animation hold timer
    mov     r9, #DEBOUNCE       @ arm debounce counter
    b       .Lmain

@ ────────────────────────────────────────────────────────────────
@ 5c. PHASE_GAMEOVER
@
@   Cycles through victory_frames[] indefinitely.
@   Each frame image is held for WIN_FRAME_HOLD display frames,
@   then the index advances (wrapping at N_WIN_FRAMES).
@   The game stays in this phase forever (reset to restart).
@ ────────────────────────────────────────────────────────────────
.Lphase_gameover:
    subs    r7, r7, #1          @ decrement per-frame hold timer
    bgt     .Lmain              @ still within this image → next frame

    @ Advance to next victory image
    add     r10, r10, #1        @ win_frame++
    cmp     r10, #N_WIN_FRAMES
    it      eq
    moveq   r10, #0             @ wrap back to first image

    mov     r7, #WIN_FRAME_HOLD @ reload hold timer
    b       .Lmain

@ ────────────────────────────────────────────────────────────────
@ Literal pool
@ ────────────────────────────────────────────────────────────────
    .ltorg

    .end

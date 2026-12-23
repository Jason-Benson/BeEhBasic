; life.asm - Conway's Game of Life for the 65C02 homebrew (BeEhBasic ROM)
;
; Takes over the whole machine: BASIC's RAM is overwritten and the program
; never returns. Press 1-9 at the title for density (10%-90%). While it's
; running, any key jumps to the reset vector (a software cold start).
;
; Needs this line in basic.cfg SEGMENTS, just above BkLoad:
;     LIFE:  load = PRG, type = ro,  start = $E000;
; Include it from min_mon.asm, just above the .end line:  .include "life.asm"
; It starts at $E000 (check: grep -w LIFE L)
; Run it from Wozmon with  E000R, or from BASIC with  CALL $E000
;
; Everything is inside .proc LIFE, so none of these names can clash with
; labels in BASIC or Wozmon. Only LIFE itself is visible outside.

        .pushseg
        .segment "LIFE"         ; own segment at $E000 (see basic.cfg)
        .reloc                  ; undo the .org $fffa before the include

.proc LIFE

; ---------------------------------------------------------------- settings
COLS      = 80          ; board width (max 253)
ROWS      = 24          ; board height; use 23 if the screen scrolls every frame
CLOCK_MHZ = 1           ; CPU clock in MHz, rounded up; sets the serial delay
LIVE_CH   = 'O'
DEAD_CH   = ' '

; ---------------------------------------------------------------- layout
; Each board has a one-cell border all round, refreshed every generation
; with copies of the opposite edge, so the board wraps like a torus.
W         = COLS+2      ; bytes per row, including the border
H         = ROWS+2      ; rows, including the border
BUFSIZE   = W*H         ; 2132 bytes at 80x24
BUF_A     = $0300       ; skip zero page, stack and page 2
BUF_B     = BUF_A+BUFSIZE

ACIA_DATA = $5000
ACIA_STAT = $5001
RX_FULL   = $08         ; status bit 3: a received byte is waiting

; ---------------------------------------------------------------- zero page
CUR       = $10         ; board being shown / read (2 bytes)
NXT       = $12         ; board being written (2 bytes)
UP        = $14         ; row above the cell (2 bytes)
MID       = $16         ; the cell's own row (2 bytes)
DN        = $18         ; row below the cell (2 bytes)
OUT       = $1A         ; matching row in NXT (2 bytes)
P         = $1C         ; general row pointer (2 bytes)
SEED      = $1E         ; random number state (2 bytes, never 0)
THRESH    = $20         ; a cell starts alive if rand < THRESH
ROW       = $21         ; row counter
STR       = $22         ; string pointer for puts (2 bytes)
GR        = $24         ; glider row (gliders mode)
GC        = $25         ; glider column
GX        = $26         ; index into the glider table

; ADDW ptr: add one row (W bytes) to a zero-page pointer
.macro ADDW ptr
        clc
        lda ptr
        adc #<W
        sta ptr
        lda ptr+1
        adc #>W
        sta ptr+1
.endmacro

; ================================================================ start
        sei                     ; no interrupts: BASIC's handlers are gone
        cld
        ldx #$FF
        txs                     ; fresh stack, whatever called us

        lda #<BUF_A
        sta CUR
        lda #>BUF_A
        sta CUR+1
        lda #<BUF_B
        sta NXT
        lda #>BUF_B
        sta NXT+1

        ldx #<title
        ldy #>title
        jsr puts

; Wait for 1-9, counting all the while. How long the user takes becomes
; the random seed, so every run starts from a different board.
waitkey:
        inc SEED
        bne @chk
        inc SEED+1
@chk:   lda ACIA_STAT
        and #RX_FULL
        beq waitkey
        lda ACIA_DATA
        and #$7F
        cmp #'G'                ; G: gliders instead of a random board
        beq @glide
        cmp #'g'
        beq @glide
        sec
        sbc #'1'                ; '1'..'9' -> 0..8, anything else -> 9 or more
        cmp #9
        bcs waitkey             ; ignore other keys

        tax                     ; THRESH = digit * 26  (26/256 is about 10%)
        inx
        lda #0
@mul:   clc
        adc #26
        dex
        bne @mul
        sta THRESH

        lda SEED                ; the generator sticks at 0, so avoid it
        ora SEED+1
        bne @seeded
        inc SEED
@seeded:
        jsr seedboard
        bra @go
@glide: jsr gliders
@go:    ldx #<cls
        ldy #>cls
        jsr puts

; ================================================================ main loop
main:
        jsr show
        jsr wrap
        jsr step

        lda CUR                 ; swap boards: the new one becomes current
        ldx NXT
        sta NXT
        stx CUR
        lda CUR+1
        ldx NXT+1
        sta NXT+1
        stx CUR+1

        lda ACIA_STAT           ; key pressed? then cold start
        and #RX_FULL
        beq main
        lda ACIA_DATA
        jmp ($FFFC)             ; change to  jmp LIFE  to restart Life instead

; ================================================================ seedboard
; Fill CUR's interior with random cells. The border is filled by wrap.
seedboard:
        lda CUR
        sta P
        lda CUR+1
        sta P+1
        ADDW P                  ; skip the top border row
        lda #ROWS
        sta ROW
@row:   ldy #1                  ; columns 1..COLS (0 and COLS+1 are border)
@col:   jsr rand
        cmp THRESH              ; carry clear if rand < THRESH
        lda #0
        bcs @set
        lda #1
@set:   sta (P),y
        iny
        cpy #COLS+1
        bne @col
        ADDW P
        dec ROW
        bne @row
        rts

; ================================================================ gliders
; Clear CUR, then stamp a glider at each (row, col) in gl_row/gl_col.
; They all fly down and to the left, so they never catch each other.
gliders:
        lda CUR                 ; clear the whole board, border included
        sta P
        lda CUR+1
        sta P+1
        ldx #H
@clr:   lda #0
        ldy #W-1
@clc:   sta (P),y
        dey
        bpl @clc
        ADDW P
        dex
        bne @clr

        ldx #0
@next:  lda gl_row,x
        cmp #$FF                ; end of table
        beq @done
        sta GR
        lda gl_col,x
        sta GC
        stx GX
        ldy #0                  ; the glider's 5 cells
@cell:  lda CUR                 ; P = CUR + (GR + dr) * W
        sta P
        lda CUR+1
        sta P+1
        lda GR
        clc
        adc pat_dr,y
        tax
@row:   ADDW P
        dex
        bne @row
        lda GC                  ; column = GC + dc
        clc
        adc pat_dc,y
        phy
        tay
        lda #1
        sta (P),y
        ply
        iny
        cpy #5
        bne @cell
        ldx GX
        inx
        bra @next
@done:  rts

; Glider heading down-left:   .O.
;                             O..
;                             OOO
pat_dr: .byte 0, 1, 2, 2, 2
pat_dc: .byte 1, 0, 0, 1, 2

; Top-left corner of each glider (rows 1..ROWS, columns 1..COLS)
gl_row: .byte  2,  2,  2,  2, 13, 13, 13, 13, $FF
gl_col: .byte  5, 25, 45, 65, 15, 35, 55, 75

; ================================================================ rand
; 16-bit Galois LFSR, 8 steps per call. Returns a byte in A. Uses X.
rand:
        ldx #8
        lda SEED
@lp:    asl
        rol SEED+1
        bcc @nx
        eor #$39
@nx:    dex
        bne @lp
        sta SEED
        rts

; ================================================================ wrap
; Copy each edge of CUR into the border on the opposite side.
wrap:
        lda CUR
        sta P
        lda CUR+1
        sta P+1
        ADDW P                  ; P = row 1
        ldx #ROWS
@side:  ldy #COLS               ; left border  <- rightmost column
        lda (P),y
        ldy #0
        sta (P),y
        ldy #1                  ; right border <- leftmost column
        lda (P),y
        ldy #COLS+1
        sta (P),y
        ADDW P
        dex
        bne @side
                                ; P is now the bottom border row (ROWS+1)
        lda CUR                 ; UP = row 1
        sta UP
        lda CUR+1
        sta UP+1
        ADDW UP
        ldy #0                  ; bottom border <- row 1 (corners included)
@bot:   lda (UP),y
        sta (P),y
        iny
        cpy #W
        bne @bot

        sec                     ; DN = P - W = row ROWS
        lda P
        sbc #<W
        sta DN
        lda P+1
        sbc #>W
        sta DN+1
        lda CUR                 ; MID = row 0
        sta MID
        lda CUR+1
        sta MID+1
        ldy #0                  ; top border <- row ROWS (corners included)
@top:   lda (DN),y
        sta (MID),y
        iny
        cpy #W
        bne @top
        rts

; ================================================================ step
; Work out the next generation from CUR into NXT.
; Y holds the LEFT neighbour's column; the cell itself is at Y+1.
step:
        lda CUR                 ; UP = row 0, MID = row 1, DN = row 2
        sta UP
        lda CUR+1
        sta UP+1
        lda UP
        sta MID
        lda UP+1
        sta MID+1
        ADDW MID
        lda MID
        sta DN
        lda MID+1
        sta DN+1
        ADDW DN
        lda NXT                 ; OUT = row 1 of NXT
        sta OUT
        lda NXT+1
        sta OUT+1
        ADDW OUT
        lda #ROWS
        sta ROW
@row:   ldy #0
@cell:  clc                     ; sums stay 0..8, so no carry ever builds up
        lda (UP),y              ; left column
        adc (MID),y
        adc (DN),y
        iny
        adc (UP),y              ; middle column (not the cell itself)
        adc (DN),y
        iny
        adc (UP),y              ; right column
        adc (MID),y
        adc (DN),y
        dey                     ; Y = the cell's column
        cmp #3
        beq @live               ; 3 neighbours: alive
        cmp #2
        bne @dead               ; not 2 or 3: dead
        lda (MID),y             ; exactly 2: stays as it is
        bra @store
@live:  lda #1
        bra @store
@dead:  lda #0
@store: sta (OUT),y
        cpy #COLS               ; Y (this cell) is the next cell's left neighbour
        bne @cell
        ADDW UP
        ADDW MID
        ADDW DN
        ADDW OUT
        dec ROW
        bne @row
        rts

; ================================================================ show
; Draw CUR. Each row starts with ESC[row;1H instead of CR/LF, so a
; terminal that wraps at column 80 can't double-space the display.
show:
        lda CUR
        sta P
        lda CUR+1
        sta P+1
        ADDW P
        lda #1                  ; terminal rows count from 1
        sta ROW
@row:   lda #27
        jsr putc
        lda #'['
        jsr putc
        lda ROW
        jsr putdec
        lda #';'
        jsr putc
        lda #'1'
        jsr putc
        lda #'H'
        jsr putc
        ldy #1
@col:   lda (P),y
        beq @dead
        lda #LIVE_CH
        bra @out
@dead:  lda #DEAD_CH
@out:   jsr putc
        iny
        cpy #COLS+1
        bne @col
        ADDW P
        inc ROW
        lda ROW
        cmp #ROWS+1
        bne @row
        rts

; ================================================================ putdec
; Print A (0..99) in decimal with no leading zero. Uses X.
putdec:
        ldx #0
@tens:  cmp #10
        bcc @ones
        sbc #10                 ; carry is already set by the cmp
        inx
        bra @tens
@ones:  pha
        txa
        beq @skip
        ora #'0'
        jsr putc
@skip:  pla
        ora #'0'
        jmp putc

; ================================================================ putc
; Send A to the ACIA. The W65C51N's "transmit empty" flag doesn't work,
; so wait out one character time instead: about 550 cycles per MHz,
; a little over the 520 us a character takes at 19200 baud.
; Keeps A, X and Y.
putc:
        sta ACIA_DATA
        phx
        phy
        ldy #CLOCK_MHZ
@outer: ldx #110
@inner: dex
        bne @inner
        dey
        bne @outer
        ply
        plx
        rts

; ================================================================ puts
; Print the zero-terminated string at X (low) / Y (high).
puts:
        stx STR
        sty STR+1
        ldy #0
@lp:    lda (STR),y
        beq @done
        jsr putc
        iny
        bne @lp
@done:  rts

; ================================================================ text
title:  .byte 27,"[2J",27,"[H"
        .byte "Conway's Game of Life, press 1 to 9 for density, G for gliders",0
cls:    .byte 27,"[2J",0
        .byte "Derived from EhBASIC",0
.endproc

        .popseg

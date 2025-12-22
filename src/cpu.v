module cpu (
  input clk,
  input reset,
  input wire [15:0] key_state,
  input wire vblank,
  output reg[11:0] mem_addr,
  input wire[7:0] mem_read,
  output reg mem_we,
  output reg [7:0] mem_write,
  output reg disp_clear,
  output reg disp_scroll_we,
  output reg [1:0] disp_scroll_dir,
  output reg [3:0] disp_scroll_n,
  output reg disp_draw_we,
  output reg [6:0] disp_draw_x,
  output reg [5:0] disp_draw_y,
  output reg [7:0] disp_draw_byte,
  input wire disp_draw_collision,
  input wire disp_busy,
  output reg disp_hires,
  output reg key_wait,
  output reg [3:0] key_wait_reg
);

  // ------------------------------------------------------------
  // CPU micro-architecture notes (FPGA beginner friendly)
  //
  // This project uses a *synchronous* single-port RAM (`src/memory.v`):
  //
  //   always @(posedge clk) dout <= ram[addr];
  //
  // That means:
  //   - You present an address on `mem_addr`.
  //   - On the *next* rising clock edge, the RAM updates `mem_read` to that byte.
  //
  // But there is an extra practical detail when both the CPU and RAM update on the
  // same clock edge: the CPU can't reliably "see" the new `mem_read` value until
  // the *following* clock edge (because both always blocks run at the same posedge).
  //
  // So for reads we use an explicit pattern:
  //   1) Set mem_addr (in some state)
  //   2) WAIT state (RAM captures address and updates mem_read)
  //   3) LATCH/USE state (CPU consumes mem_read)
  //
  // Writes are similar: the CPU drives (mem_addr, mem_we, mem_write), and the RAM
  // commits the write on the *next* rising edge. For multi-byte stores (Fx55/Fx33)
  // we intentionally keep mem_we asserted long enough that the final byte still
  // commits on the last cycle.
  //
  // The display module is also synchronous: `disp_clear` and `disp_draw_we` are
  // sampled on clock edges, so drawing is a small multi-cycle operation too.
  //
  // This replaces the old global `ram_wait` "CPU clock-enable" gate with explicit
  // wait states, making the control flow much easier to reason about.
  //
  // We also structure the control as a classic 2-process FSM:
  //   - always @*    : compute next-state + next-register values
  //   - always @(posedge clk): commit those values into registers
  //
  // ------------------------------------------------------------

  reg [7:0] V [15:0];
  reg [11:0] I;
  reg [11:0] PC;
  reg [7:0] DT;  // delay timer (ticks down at 60Hz when > 0)
  reg [7:0] ST;  // sound timer (ticks down at 60Hz when > 0)
  reg [7:0] rng; // deterministic pseudo-random generator state (for Cxnn)
  reg [11:0] stack [0:15] /* verilator public_flat_rw */;
  reg [3:0] SP;
  reg [7:0] flags [0:7] /* verilator public_flat_rw */;  // SCHIP RPL flags (V0..V7)

  // Draw bookkeeping
  reg [6:0] draw_x;
  reg [5:0] draw_y;
  reg [4:0] draw_n;  // number of rows to draw (1..16); Dxy0 uses 16
  reg [4:0] draw_row;
  reg draw_wide;     // 1 when drawing 16-pixel-wide sprites (hires Dxy0)
  reg draw_phase;    // 0=first byte, 1=second byte (wide sprites only)
  reg [11:0] draw_base;
  reg draw_collision;
  reg [11:0] pc_after;
  // CLS / scroll are multi-cycle in the display module; when set we pause
  // instruction fetch until `disp_busy` goes low, then continue at pc_after.
  reg disp_wait_active;
  reg disp_wait_seen_busy;
  // Each sprite-byte draw is now also a multi-cycle display operation.
  // This flag is used by the draw FSM to wait for display busy to assert/deassert.
  reg draw_wait_seen_busy;

  // Fx55 (store V0..Vx) bookkeeping.
  reg [11:0] store_base;
  reg [4:0] store_x;
  reg [4:0] store_idx;

  // Fx65 (load V0..Vx) bookkeeping.
  reg [11:0] load_base;
  reg [4:0] load_x;
  reg [4:0] load_idx;

  // Fx33 (BCD store) bookkeeping.
  reg [11:0] bcd_base;
  reg [1:0] bcd_idx;
  reg [7:0] bcd_tens;
  reg [7:0] bcd_ones;

  // Fx0A (wait for key) bookkeeping.
  reg [3:0] wait_key_x;

  // Fx75/Fx85 (Super-CHIP flags) bookkeeping.
  reg [2:0] flags_idx;
  reg [2:0] flags_limit;

  // ------------------------------------------------------------
  // State machine
  //
  // Fetch uses two bytes, and each byte needs a WAIT and a LATCH:
  //
  //   EXEC sets mem_addr = PC(next)
  //   FETCH_HI_WAIT      (RAM updates mem_read)
  //   FETCH_HI_LATCH     hi = mem_read; mem_addr = PC+1
  //   FETCH_LO_WAIT      (RAM updates mem_read)
  //   FETCH_LO_LATCH     instr = {hi, mem_read}
  //   EXEC               decode/execute
  //
  localparam [4:0] ST_FETCH_HI_WAIT  = 5'd0;
  localparam [4:0] ST_FETCH_HI_LATCH = 5'd1;
  localparam [4:0] ST_FETCH_LO_WAIT  = 5'd2;
  localparam [4:0] ST_FETCH_LO_LATCH = 5'd3;
  localparam [4:0] ST_EXEC           = 5'd4;

  // Sprite draw (DXYN) is a mini-FSM because it touches RAM and the display.
  localparam [4:0] ST_DRAW_MEM_WAIT  = 5'd5;
  localparam [4:0] ST_DRAW_ISSUE     = 5'd6;  // drive disp_* signals (display acts next cycle)
  localparam [4:0] ST_DRAW_WAIT      = 5'd7;  // display performs XOR + sets collision flag
  localparam [4:0] ST_DRAW_CAPTURE   = 5'd8;  // CPU reads collision + advances to next row
  localparam [4:0] ST_WAIT_VBLANK    = 5'd9;

  // Register load/store opcodes.
  localparam [4:0] ST_STORE_REGS     = 5'd10; // Fx55
  localparam [4:0] ST_LOAD_WAIT      = 5'd11; // Fx65: wait for mem_read
  localparam [4:0] ST_LOAD_LATCH     = 5'd12; // Fx65: latch mem_read into V[x]
  localparam [4:0] ST_STORE_BCD      = 5'd13; // Fx33

  // Key wait opcode.
  localparam [4:0] ST_WAIT_KEY       = 5'd14; // Fx0A
  localparam [4:0] ST_HALT           = 5'd15; // 00FD (SCHIP): exit interpreter
  localparam [4:0] ST_FLAGS_STORE    = 5'd16; // Fx75 (Super-CHIP): saveflags
  localparam [4:0] ST_FLAGS_LOAD     = 5'd17; // Fx85 (Super-CHIP): loadflags

  // CHIP-8 font sprites (digits 0..F) live in RAM at 0x050 (see src/memory.v).
  localparam [11:0] FONT_BASE = 12'h050;
  localparam [11:0] BIG_FONT_BASE = 12'h0A0;  // Super-CHIP big font (8x10)

  reg [4:0] state;
  reg [4:0] state_next;

  reg [15:0] instr;
  reg [15:0] instr_next;
  reg [7:0] lo;
  reg [7:0] lo_next;
  reg [7:0] hi;
  reg [7:0] hi_next;

  wire [3:0] op = instr[15:12];
  wire [3:0] x  = instr[11:8];
  wire [3:0] y  = instr[7:4];
  wire [7:0] kk = instr[7:0];
  wire [11:0] nnn = instr[11:0];
  // ------------------------------------------------------------
  // Next-state signals for the "scalar" registers.
  reg [11:0] PC_next;
  reg [11:0] I_next;
  reg [7:0]  DT_next;
  reg [7:0]  ST_next;
  reg [7:0]  rng_next;
  reg [3:0]  SP_next;

  reg [6:0]  draw_x_next;
  reg [5:0]  draw_y_next;
  reg [4:0]  draw_n_next;
  reg [4:0]  draw_row_next;
  reg         draw_wide_next;
  reg         draw_phase_next;
  reg [11:0] draw_base_next;
  reg         draw_collision_next;
  reg [11:0] pc_after_next;
  reg         disp_wait_active_next;
  reg         disp_wait_seen_busy_next;
  reg         draw_wait_seen_busy_next;

  reg [11:0] store_base_next;
  reg [4:0]  store_x_next;
  reg [4:0]  store_idx_next;

  reg [11:0] load_base_next;
  reg [4:0]  load_x_next;
  reg [4:0]  load_idx_next;

  reg [11:0] bcd_base_next;
  reg [1:0]  bcd_idx_next;
  reg [7:0]  bcd_tens_next;
  reg [7:0]  bcd_ones_next;

  reg [3:0]  wait_key_x_next;
  reg [2:0]  flags_idx_next;
  reg [2:0]  flags_limit_next;

  // Outputs are also registered; compute next values here.
  reg [11:0] mem_addr_next;
  reg        mem_we_next;
  reg [7:0]  mem_write_next;
  reg        disp_clear_next;
  reg        disp_scroll_we_next;
  reg [1:0]  disp_scroll_dir_next;
  reg [3:0]  disp_scroll_n_next;
  reg        disp_draw_we_next;
  reg [6:0]  disp_draw_x_next;
  reg [5:0]  disp_draw_y_next;
  reg [7:0]  disp_draw_byte_next;
  reg        disp_hires_next;
  reg        key_wait_next;
  reg [3:0]  key_wait_reg_next;

  // Small "write ports" for V[] and stack[] so the combinational FSM can request
  // a register write without needing to copy whole arrays.
  reg        v_we_a;
  reg [3:0]  v_waddr_a;
  reg [7:0]  v_wdata_a;
  reg        v_we_b;
  reg [3:0]  v_waddr_b;
  reg [7:0]  v_wdata_b;

  reg        stack_we;
  reg [3:0]  stack_waddr;
  reg [11:0] stack_wdata;

  // Flags write port (for Fx75 saveflags).
  reg        flags_we;
  reg [2:0]  flags_waddr;
  reg [7:0]  flags_wdata;

  // ------------------------------------------------------------
  // Combinational block ("always @*"):
  //
  // Think of this as *pure logic*, like a big function.
  // It looks at the current inputs (instr, mem_read, key_state, vblank, etc.)
  // and the current register values (PC, I, V[], state, ...) and computes what
  // we *want* everything to be on the *next* clock edge:
  //
  //   - state_next / PC_next / I_next / ...   (next register values)
  //   - mem_addr_next / disp_draw_we_next / ... (next output values)
  //
  // Important: this block does not "store" anything by itself; it just decides.
  //
  // This is the first half of the common 2-process FSM pattern:
  //   1) combinational: decide next values
  //   2) sequential:    commit next values on the clock edge
  //
  // ------------------------------------------------------------
  always @* begin : comb
    // Temporary combinational variables (declared here so they are not latched).
    //
    // "Latched" in this context means: if we *don't* assign a variable on every
    // possible path through an `always @*` block, the only way hardware can
    // match that behavior is by inserting storage so the variable can "remember"
    // its old value. That storage is a *level-sensitive latch*.
    //
    // We generally do NOT want latches in this design (they complicate timing and
    // can cause sim-vs-hardware surprises), so every temporary below gets a safe
    // default value. If a later case/if wants a different value, it overrides the
    // default. This pattern keeps the whole block purely combinational.
    reg [11:0] pc_target;
    reg        advance_pc;
    reg [8:0]  sum_tmp;
    reg        no_borrow_tmp;
    reg [7:0]  vy_tmp;
    reg [3:0]  key_tmp;
    reg [7:0]  vx_tmp;
    reg [7:0]  hundreds_tmp;
    reg [7:0]  rem_tmp;
    reg [7:0]  tens_tmp;
    reg [7:0]  ones_tmp;
    reg        collision_total;
    reg [3:0]  pressed_key;
    reg        found_key;
    integer i;

    // Defaults for temporaries (prevents latch warnings).
    pc_target = PC + 12'd2;
    advance_pc = 1'b1;
    sum_tmp = 9'd0;
    no_borrow_tmp = 1'b0;
    vy_tmp = 8'd0;
    key_tmp = 4'd0;
    vx_tmp = 8'd0;
    hundreds_tmp = 8'd0;
    rem_tmp = 8'd0;
    tens_tmp = 8'd0;
    ones_tmp = 8'd0;
    collision_total = 1'b0;
    pressed_key = 4'd0;
    found_key = 1'b0;

    // Defaults: hold registers unless explicitly changed below.
    state_next = state;
    PC_next = PC;
    I_next = I;
    DT_next = DT;
    ST_next = ST;
    rng_next = rng;
    SP_next = SP;

    // Timers tick at 60Hz. We use the external `vblank` pulse as our 60Hz timebase.
    // (In the SDL sim and on FPGA video output, vblank is asserted once per frame.)
    //
    // If the CPU is halted (00FD), freeze timers too.
    if (state != ST_HALT) begin
      if (vblank && DT_next != 8'd0) begin
        DT_next = DT_next - 8'd1;
      end
      if (vblank && ST_next != 8'd0) begin
        ST_next = ST_next - 8'd1;
      end
    end

    instr_next = instr;
    hi_next = hi;
    lo_next = lo;

    draw_x_next = draw_x;
    draw_y_next = draw_y;
    draw_n_next = draw_n;
    draw_row_next = draw_row;
    draw_wide_next = draw_wide;
    draw_phase_next = draw_phase;
    draw_base_next = draw_base;
    draw_collision_next = draw_collision;
    pc_after_next = pc_after;
    disp_wait_active_next = disp_wait_active;
    disp_wait_seen_busy_next = disp_wait_seen_busy;
    draw_wait_seen_busy_next = draw_wait_seen_busy;

    store_base_next = store_base;
    store_x_next = store_x;
    store_idx_next = store_idx;

    load_base_next = load_base;
    load_x_next = load_x;
    load_idx_next = load_idx;

    bcd_base_next = bcd_base;
    bcd_idx_next = bcd_idx;
    bcd_tens_next = bcd_tens;
    bcd_ones_next = bcd_ones;

    wait_key_x_next = wait_key_x;
    flags_idx_next = flags_idx;
    flags_limit_next = flags_limit;

    // Outputs default to "inactive pulses".
    mem_addr_next = mem_addr;
    mem_we_next = 1'b0;
    mem_write_next = mem_write;

    disp_clear_next = 1'b0;
    disp_scroll_we_next = 1'b0;
    disp_scroll_dir_next = disp_scroll_dir;
    disp_scroll_n_next = disp_scroll_n;
    disp_draw_we_next = 1'b0;
    disp_draw_x_next = disp_draw_x;
    disp_draw_y_next = disp_draw_y;
    disp_draw_byte_next = disp_draw_byte;
    disp_hires_next = disp_hires;

    key_wait_next = 1'b0;
    key_wait_reg_next = key_wait_reg;

    // No writes to V[] or stack[] unless requested.
    v_we_a = 1'b0;
    v_waddr_a = 4'd0;
    v_wdata_a = 8'd0;
    v_we_b = 1'b0;
    v_waddr_b = 4'd0;
    v_wdata_b = 8'd0;

    stack_we = 1'b0;
    stack_waddr = 4'd0;
    stack_wdata = 12'd0;

    flags_we = 1'b0;
    flags_waddr = 3'd0;
    flags_wdata = 8'd0;

    case (state)
      // ----------------------------
      // Instruction fetch (two bytes).
      ST_FETCH_HI_WAIT: begin
        state_next = ST_FETCH_HI_LATCH;
      end

      ST_FETCH_HI_LATCH: begin
        // `mem_read` now contains the byte at `mem_addr` (which was set earlier).
        hi_next = mem_read;
        mem_addr_next = mem_addr + 12'd1; // point to low byte
        state_next = ST_FETCH_LO_WAIT;
      end

      ST_FETCH_LO_WAIT: begin
        state_next = ST_FETCH_LO_LATCH;
      end

      ST_FETCH_LO_LATCH: begin
        lo_next = mem_read;
        instr_next = {hi, mem_read};
        state_next = ST_EXEC;
      end

      // ----------------------------
      // Decode/execute one opcode.
      ST_EXEC: begin
        if (disp_wait_active) begin
          // Waiting for the display to finish a multi-cycle CLS/scroll.
          advance_pc = 1'b0;
          // `disp_clear` / `disp_scroll_we` are registered outputs, so the display
          // doesn't see them until the next clock edge. That means `disp_busy`
          // will go high *after* we start waiting. To avoid "falling through"
          // immediately, require that we observe `disp_busy==1` at least once.
          if (!disp_wait_seen_busy) begin
            if (disp_busy) begin
              disp_wait_seen_busy_next = 1'b1;
            end
          end else if (!disp_busy) begin
            disp_wait_active_next = 1'b0;
            disp_wait_seen_busy_next = 1'b0;
            PC_next = pc_after;
            mem_addr_next = pc_after;
            state_next = ST_FETCH_HI_WAIT;
          end
        end else begin
          case (op)
            4'h0: begin
              if (instr == 16'h00E0) begin
                // 00E0: CLS (clear screen).
                disp_clear_next = 1'b1;
                pc_after_next = pc_target;
                disp_wait_active_next = 1'b1;
                disp_wait_seen_busy_next = 1'b0;
                advance_pc = 1'b0;
              end else if (instr[15:4] == 12'h00C) begin
                // 00Cn: SCD nibble (Super-CHIP). Scroll down by N rows.
                disp_scroll_we_next = 1'b1;
                disp_scroll_dir_next = 2'd0;  // down
                disp_scroll_n_next = instr[3:0];
                pc_after_next = pc_target;
                disp_wait_active_next = 1'b1;
                disp_wait_seen_busy_next = 1'b0;
                advance_pc = 1'b0;
              end else if (instr == 16'h00FB) begin
                // 00FB: SCR (Super-CHIP). Scroll right by 4 pixels.
                disp_scroll_we_next = 1'b1;
                disp_scroll_dir_next = 2'd2;  // right
                disp_scroll_n_next = 4'd4;
                pc_after_next = pc_target;
                disp_wait_active_next = 1'b1;
                disp_wait_seen_busy_next = 1'b0;
                advance_pc = 1'b0;
              end else if (instr == 16'h00FC) begin
                // 00FC: SCL (Super-CHIP). Scroll left by 4 pixels.
                disp_scroll_we_next = 1'b1;
                disp_scroll_dir_next = 2'd1;  // left
                disp_scroll_n_next = 4'd4;
                pc_after_next = pc_target;
                disp_wait_active_next = 1'b1;
                disp_wait_seen_busy_next = 1'b0;
                advance_pc = 1'b0;
              end else if (instr == 16'h00FE) begin
                // 00FE: LORES (Super-CHIP). Switch to 64x32 mode and clear screen.
                disp_hires_next = 1'b0;
                disp_clear_next = 1'b1;
                pc_after_next = pc_target;
                disp_wait_active_next = 1'b1;
                disp_wait_seen_busy_next = 1'b0;
                advance_pc = 1'b0;
              end else if (instr == 16'h00FF) begin
                // 00FF: HIRES (Super-CHIP). Switch to 128x64 mode and clear screen.
                disp_hires_next = 1'b1;
                disp_clear_next = 1'b1;
                pc_after_next = pc_target;
                disp_wait_active_next = 1'b1;
                disp_wait_seen_busy_next = 1'b0;
                advance_pc = 1'b0;
              end else if (instr == 16'h00EE) begin
                // 00EE: RET (return from subroutine).
                if (SP != 0) begin
                  SP_next = SP - 4'd1;
                pc_target = stack[SP - 4'd1];
              end
            end else if (instr == 16'h00FD) begin
              // 00FD: EXIT (Super-CHIP). Stop execution.
              //
              // For now we implement this as a simple CPU halt: after fetching
              // 00FD, we advance PC once (to PC+2) and then stop executing
              // further instructions.
              PC_next = pc_target;
              mem_addr_next = pc_target;
              state_next = ST_HALT;
              advance_pc = 1'b0;
            end
          end

          4'h1: begin
            // 1nnn: JP addr
            pc_target = nnn;
          end

          4'h2: begin
            // 2nnn: CALL addr
            //
            // Push return address (PC+2) to stack[SP], then SP++.
            stack_we = 1'b1;
            stack_waddr = SP;
            stack_wdata = pc_target;
            SP_next = SP + 4'd1;
            pc_target = nnn;
          end

          4'h3: begin
            // 3xnn: SE Vx, byte (skip next if equal)
            if (V[x] == kk) begin
              pc_target = PC + 12'd4;
            end
          end

          4'h4: begin
            // 4xnn: SNE Vx, byte (skip next if not equal)
            if (V[x] != kk) begin
              pc_target = PC + 12'd4;
            end
          end

          4'h5: begin
            // 5xy0: SE Vx, Vy
            if (instr[3:0] == 4'h0) begin
              if (V[x] == V[y]) begin
                pc_target = PC + 12'd4;
              end
            end
          end

          4'h6: begin
            // 6xnn: LD Vx, byte
            v_we_a = 1'b1;
            v_waddr_a = x;
            v_wdata_a = kk;
          end

          4'h7: begin
            // 7xnn: ADD Vx, byte (no carry flag)
            v_we_a = 1'b1;
            v_waddr_a = x;
            v_wdata_a = V[x] + kk;
          end

          4'h8: begin
            case (instr[3:0])
              4'h0: begin
                // 8xy0: LD Vx, Vy
                v_we_a = 1'b1;
                v_waddr_a = x;
                v_wdata_a = V[y];
              end

              4'h1: begin
                // 8xy1: OR Vx, Vy
                v_we_a = 1'b1;
                v_waddr_a = x;
                v_wdata_a = V[x] | V[y];
              end

              4'h2: begin
                // 8xy2: AND Vx, Vy
                v_we_a = 1'b1;
                v_waddr_a = x;
                v_wdata_a = V[x] & V[y];
              end

              4'h3: begin
                // 8xy3: XOR Vx, Vy
                v_we_a = 1'b1;
                v_waddr_a = x;
                v_wdata_a = V[x] ^ V[y];
              end

              4'h4: begin
                // 8xy4: ADD Vx, Vy; VF = carry
                sum_tmp = V[x] + V[y];
                v_we_a = 1'b1;
                v_waddr_a = x;
                v_wdata_a = sum_tmp[7:0];
                v_we_b = 1'b1;
                v_waddr_b = 4'hF;
                v_wdata_b = {7'd0, sum_tmp[8]};
              end

              4'h5: begin
                // 8xy5: SUB Vx, Vy; VF = !borrow
                no_borrow_tmp = (V[x] >= V[y]);
                v_we_a = 1'b1;
                v_waddr_a = x;
                v_wdata_a = V[x] - V[y];
                v_we_b = 1'b1;
                v_waddr_b = 4'hF;
                v_wdata_b = {7'd0, no_borrow_tmp};
              end

              4'h6: begin
                // 8xy6: SHR Vx, Vy; VF = LSB of Vy
                vy_tmp = V[y];
                v_we_a = 1'b1;
                v_waddr_a = x;
                v_wdata_a = vy_tmp >> 1;
                v_we_b = 1'b1;
                v_waddr_b = 4'hF;
                v_wdata_b = {7'd0, vy_tmp[0]};
              end

              4'h7: begin
                // 8xy7: SUBN Vx, Vy; VF = !borrow
                no_borrow_tmp = (V[y] >= V[x]);
                v_we_a = 1'b1;
                v_waddr_a = x;
                v_wdata_a = V[y] - V[x];
                v_we_b = 1'b1;
                v_waddr_b = 4'hF;
                v_wdata_b = {7'd0, no_borrow_tmp};
              end

              4'hE: begin
                // 8xyE: SHL Vx, Vy; VF = MSB of Vy
                vy_tmp = V[y];
                v_we_a = 1'b1;
                v_waddr_a = x;
                v_wdata_a = vy_tmp << 1;
                v_we_b = 1'b1;
                v_waddr_b = 4'hF;
                v_wdata_b = {7'd0, vy_tmp[7]};
              end

              default: begin
              end
            endcase
          end

          4'h9: begin
            // 9xy0: SNE Vx, Vy
            if (instr[3:0] == 4'h0) begin
              if (V[x] != V[y]) begin
                pc_target = PC + 12'd4;
              end
            end
          end

          4'hA: begin
            // Annn: LD I, addr
            I_next = nnn;
          end

          4'hB: begin
            // Bnnn: JP V0, addr
            pc_target = nnn + {4'd0, V[0]};
          end

          4'hC: begin
            // Cxnn: RND Vx, byte
            //
            // CHIP-8 uses a random byte ANDed with kk. Real implementations use
            // a PRNG; for simulation/tests we keep it deterministic via an LFSR.
            //
            // 8-bit Galois LFSR, polynomial x^8 + x^6 + x^5 + x^4 + 1.
            vx_tmp = {rng[6:0], rng[7] ^ rng[5] ^ rng[4] ^ rng[3]};
            rng_next = vx_tmp;

            v_we_a = 1'b1;
            v_waddr_a = x;
            v_wdata_a = vx_tmp & kk;
          end

          4'hD: begin
            // Dxyn: DRW Vx, Vy, nibble
            //
            // We wait for vblank (one pulse per frame) before drawing. This makes
            // animation rate deterministic and avoids tearing.
            draw_x_next = V[x][6:0];
            draw_y_next = V[y][5:0];
            draw_row_next = 5'd0;
            draw_phase_next = 1'b0;
            draw_base_next = I;
            draw_collision_next = 1'b0;
            pc_after_next = pc_target; // PC+2

            if (instr[3:0] == 4'd0) begin
              // Dxy0 (SCHIP): draw a 16-row sprite. In hires mode it's 16x16
              // (two bytes per row); in lores mode we draw 8x16 (one byte per row).
              draw_n_next = 5'd16;
              draw_wide_next = disp_hires;
            end else begin
              draw_n_next = {1'b0, instr[3:0]};
              draw_wide_next = 1'b0;
            end

            if (vblank) begin
              mem_addr_next = I;
              state_next = ST_DRAW_MEM_WAIT;
            end else begin
              state_next = ST_WAIT_VBLANK;
            end

            advance_pc = 1'b0;
          end

          4'hE: begin
            // Ex9E: SKP Vx (skip if key pressed)
            // ExA1: SKNP Vx (skip if key not pressed)
            key_tmp = V[x][3:0];
            if (kk == 8'h9E) begin
              if (key_state[key_tmp]) begin
                pc_target = PC + 12'd4;
              end
            end else if (kk == 8'hA1) begin
              if (!key_state[key_tmp]) begin
                pc_target = PC + 12'd4;
              end
            end
          end

          4'hF: begin
            if (kk == 8'h07) begin
              // Fx07: LD Vx, DT
              v_we_a = 1'b1;
              v_waddr_a = x;
              v_wdata_a = DT;
            end else if (kk == 8'h0A) begin
              // Fx0A: LD Vx, K (wait for key press)
              wait_key_x_next = x;
              key_wait_reg_next = x;
              pc_after_next = pc_target;
              state_next = ST_WAIT_KEY;
              advance_pc = 1'b0;
            end else if (kk == 8'h15) begin
              // Fx15: LD DT, Vx
              DT_next = V[x];
            end else if (kk == 8'h18) begin
              // Fx18: LD ST, Vx
              ST_next = V[x];
            end else if (kk == 8'h29) begin
              // Fx29: LD F, Vx
              //
              // Set I to the address of the 4x5 font sprite for the *lowest*
              // nibble of Vx.
              //
              // Each glyph is 5 bytes, so:
              //   I = FONT_BASE + 5*(Vx & 0x0F)
              I_next = FONT_BASE + {8'd0, V[x][3:0]} + ({8'd0, V[x][3:0]} << 2);
            end else if (kk == 8'h30) begin
              // Fx30: LD HF, Vx (Super-CHIP)
              //
              // Set I to the address of the 8x10 font sprite for the lowest
              // nibble of Vx. Each glyph is 10 bytes.
              I_next = BIG_FONT_BASE + ({8'd0, V[x][3:0]} << 3) + ({8'd0, V[x][3:0]} << 1);
            end else if (kk == 8'h1E) begin
              // Fx1E: ADD I, Vx
              I_next = I + {4'd0, V[x]};
            end else if (kk == 8'h33) begin
              // Fx33: Store BCD(Vx) at [I], [I+1], [I+2] (I unchanged)
              vx_tmp = V[x];
              hundreds_tmp = vx_tmp / 8'd100;
              rem_tmp = vx_tmp % 8'd100;
              tens_tmp = rem_tmp / 8'd10;
              ones_tmp = rem_tmp % 8'd10;

              bcd_base_next = I;
              bcd_idx_next = 2'd1;
              bcd_tens_next = tens_tmp;
              bcd_ones_next = ones_tmp;
              pc_after_next = pc_target;

              mem_addr_next = I;
              mem_write_next = hundreds_tmp;
              mem_we_next = 1'b1;

              state_next = ST_STORE_BCD;
              advance_pc = 1'b0;
            end else if (kk == 8'h55) begin
              // Fx55: Store V0..Vx starting at [I], then I += x+1.
              //
              // NOTE: RAM writes are synchronous; we keep mem_we asserted long
              // enough that the *last* byte still commits on the final cycle.
              store_base_next = I;
              store_x_next = {1'b0, x};
              store_idx_next = 5'd1;
              pc_after_next = pc_target;

              mem_addr_next = I;
              mem_write_next = V[0];
              mem_we_next = 1'b1;

              state_next = ST_STORE_REGS;
              advance_pc = 1'b0;
            end else if (kk == 8'h65) begin
              // Fx65: Load V0..Vx from [I], then I += x+1.
              load_base_next = I;
              load_x_next = {1'b0, x};
              load_idx_next = 5'd0;
              pc_after_next = pc_target;

              mem_addr_next = I;
              state_next = ST_LOAD_WAIT;
              advance_pc = 1'b0;
            end else if (kk == 8'h75) begin
              // Fx75: Store V0..Vx in flags (Super-CHIP).
              // Implemented as a small multi-cycle copy loop to keep timing
              // manageable on the 74.25MHz pixel clock.
              flags_limit_next = x[3] ? 3'd7 : x[2:0];
              flags_idx_next = 3'd0;
              pc_after_next = pc_target;
              state_next = ST_FLAGS_STORE;
              advance_pc = 1'b0;
            end else if (kk == 8'h85) begin
              // Fx85: Load V0..Vx from flags (Super-CHIP).
              flags_limit_next = x[3] ? 3'd7 : x[2:0];
              flags_idx_next = 3'd0;
              pc_after_next = pc_target;
              state_next = ST_FLAGS_LOAD;
              advance_pc = 1'b0;
            end
          end

          default: begin
          end
          endcase

          // Common "advance to next instruction" path.
          if (advance_pc) begin
            PC_next = pc_target;
            mem_addr_next = pc_target;
            state_next = ST_FETCH_HI_WAIT;
          end
        end
      end

      // ----------------------------
      // Fx75/Fx85 flags copy loop (Super-CHIP).
      ST_FLAGS_STORE: begin
        // Copy one register per cycle.
        flags_we = 1'b1;
        flags_waddr = flags_idx;
        flags_wdata = V[{1'b0, flags_idx}];

        if (flags_idx == flags_limit) begin
          PC_next = pc_after;
          mem_addr_next = pc_after;
          state_next = ST_FETCH_HI_WAIT;
        end else begin
          flags_idx_next = flags_idx + 3'd1;
          state_next = ST_FLAGS_STORE;
        end
      end

      ST_FLAGS_LOAD: begin
        v_we_a = 1'b1;
        v_waddr_a = {1'b0, flags_idx};
        v_wdata_a = flags[flags_idx];

        if (flags_idx == flags_limit) begin
          PC_next = pc_after;
          mem_addr_next = pc_after;
          state_next = ST_FETCH_HI_WAIT;
        end else begin
          flags_idx_next = flags_idx + 3'd1;
          state_next = ST_FLAGS_LOAD;
        end
      end

      // ----------------------------
      // DXYN draw FSM.
      ST_WAIT_VBLANK: begin
        if (vblank) begin
          mem_addr_next = draw_base;
          state_next = ST_DRAW_MEM_WAIT;
        end
      end

      ST_DRAW_MEM_WAIT: begin
        // Wait for sprite byte to appear on mem_read.
        state_next = ST_DRAW_ISSUE;
      end

      ST_DRAW_ISSUE: begin
        // Drive display write signals. The display module is synchronous too,
        // so it will *apply* this write on the next clock edge.
        disp_draw_we_next = 1'b1;
        disp_draw_x_next = draw_x + ((draw_wide && draw_phase) ? 7'd8 : 7'd0);
        // Y wrap (32 in lores, 64 in hires) happens in the display module.
        disp_draw_y_next = draw_y + {1'd0, draw_row};
        disp_draw_byte_next = mem_read;
        draw_wait_seen_busy_next = 1'b0;
        state_next = ST_DRAW_WAIT;
      end

      ST_DRAW_WAIT: begin
        // Display draw is multi-cycle; wait for busy to assert and then deassert.
        if (!draw_wait_seen_busy) begin
          if (disp_busy) begin
            draw_wait_seen_busy_next = 1'b1;
          end
        end else if (!disp_busy) begin
          state_next = ST_DRAW_CAPTURE;
        end
      end

      ST_DRAW_CAPTURE: begin
        collision_total = draw_collision | disp_draw_collision;
        draw_collision_next = collision_total;

        if (draw_wide && !draw_phase) begin
          // Wide sprite (hires Dxy0): draw the second byte of this row next.
          draw_phase_next = 1'b1;
          mem_addr_next = draw_base + ({7'd0, draw_row} << 1) + 12'd1;
          state_next = ST_DRAW_MEM_WAIT;
        end else if (draw_row + 5'd1 < draw_n) begin
          // Next row.
          draw_row_next = draw_row + 5'd1;
          draw_phase_next = 1'b0;
          if (draw_wide) begin
            mem_addr_next = draw_base + ({7'd0, draw_row + 5'd1} << 1);
          end else begin
            mem_addr_next = draw_base + {7'd0, draw_row + 5'd1};
          end
          state_next = ST_DRAW_MEM_WAIT;
        end else begin
          // Done: VF = collision flag; then advance PC.
          v_we_b = 1'b1;
          v_waddr_b = 4'hF;
          v_wdata_b = {7'd0, collision_total};

          PC_next = pc_after;
          mem_addr_next = pc_after;
          state_next = ST_FETCH_HI_WAIT;
        end
      end

      // ----------------------------
      // Fx55: store V0..Vx. Writes are pipelined: the RAM commits the write
      // from the *previous* cycle's mem_addr/mem_write/mem_we.
      ST_STORE_REGS: begin
        if (store_idx <= store_x) begin
          mem_addr_next = store_base + {7'd0, store_idx};
          mem_write_next = V[store_idx[3:0]];
          mem_we_next = 1'b1;
          store_idx_next = store_idx + 5'd1;
        end else begin
          // Last write commits on this cycle (because mem_we was high last cycle).
          I_next = store_base + {7'd0, store_x} + 12'd1;
          PC_next = pc_after;
          mem_addr_next = pc_after;
          state_next = ST_FETCH_HI_WAIT;
        end
      end

      // ----------------------------
      // Fx65: load V0..Vx from RAM.
      ST_LOAD_WAIT: begin
        state_next = ST_LOAD_LATCH;
      end

      ST_LOAD_LATCH: begin
        v_we_a = 1'b1;
        v_waddr_a = load_idx[3:0];
        v_wdata_a = mem_read;

        if (load_idx < load_x) begin
          load_idx_next = load_idx + 5'd1;
          mem_addr_next = load_base + {7'd0, load_idx} + 12'd1;
          state_next = ST_LOAD_WAIT;
        end else begin
          I_next = load_base + {7'd0, load_x} + 12'd1;
          PC_next = pc_after;
          mem_addr_next = pc_after;
          state_next = ST_FETCH_HI_WAIT;
        end
      end

      // ----------------------------
      // Fx33: store BCD digits. Like Fx55, writes are pipelined.
      ST_STORE_BCD: begin
        if (bcd_idx == 2'd1) begin
          mem_addr_next = bcd_base + 12'd1;
          mem_write_next = bcd_tens;
          mem_we_next = 1'b1;
          bcd_idx_next = 2'd2;
        end else if (bcd_idx == 2'd2) begin
          mem_addr_next = bcd_base + 12'd2;
          mem_write_next = bcd_ones;
          mem_we_next = 1'b1;
          bcd_idx_next = 2'd3;
        end else begin
          PC_next = pc_after;
          mem_addr_next = pc_after;
          state_next = ST_FETCH_HI_WAIT;
        end
      end

      // ----------------------------
      // Fx0A: wait for key.
      ST_WAIT_KEY: begin
        key_wait_next = 1'b1;
        if (key_state != 0) begin
          for (i = 0; i < 16; i = i + 1) begin
            if (!found_key && key_state[i]) begin
              pressed_key = i[3:0];
              found_key = 1'b1;
            end
          end

          v_we_a = 1'b1;
          v_waddr_a = wait_key_x;
          v_wdata_a = {4'd0, pressed_key};

          PC_next = pc_after;
          mem_addr_next = pc_after;
          state_next = ST_FETCH_HI_WAIT;
        end
      end

      ST_HALT: begin
        // Do nothing. Hold state and PC.
        state_next = ST_HALT;
      end

      default: begin
        state_next = ST_FETCH_HI_WAIT;
      end
    endcase
  end

  // ------------------------------------------------------------
  // Sequential block ("always @(posedge clk)"):
  //
  // This is the *state storage* part. On each rising clock edge it copies the
  // `_next` signals computed above into the actual registers and output regs.
  //
  // If reset is asserted, we load a known initial state instead.
  //
  // In software terms, the combinational block "computes a new struct", and this
  // sequential block "assigns it" once per clock tick.
  //
  // ------------------------------------------------------------
  integer ri;
  always @(posedge clk) begin
    if (reset) begin
      PC <= 12'h200;
      I <= 12'd0;
      DT <= 8'd0;
      ST <= 8'd0;
      rng <= 8'hA5;
      SP <= 4'd0;
      mem_addr <= 12'h200;
      mem_we <= 1'b0;
      mem_write <= 8'd0;
      disp_clear <= 1'b1;
      disp_scroll_we <= 1'b0;
      disp_scroll_dir <= 2'd0;
      disp_scroll_n <= 4'd0;
      disp_draw_we <= 1'b0;
      disp_draw_x <= 7'd0;
      disp_draw_y <= 6'd0;
      disp_draw_byte <= 8'd0;
      disp_hires <= 1'b0;
      key_wait <= 1'b0;
      key_wait_reg <= 4'd0;

      // Wait for the reset-time display clear to finish before fetching.
      state <= ST_EXEC;
      instr <= 16'd0;
      hi <= 8'd0;
      lo <= 8'd0;

      draw_x <= 7'd0;
      draw_y <= 6'd0;
      draw_n <= 5'd0;
      draw_row <= 5'd0;
      draw_wide <= 1'b0;
      draw_phase <= 1'b0;
      draw_base <= 12'd0;
      draw_collision <= 1'b0;
      pc_after <= 12'h200;
      disp_wait_active <= 1'b1;
      disp_wait_seen_busy <= 1'b0;
      draw_wait_seen_busy <= 1'b0;

      store_base <= 12'd0;
      store_x <= 5'd0;
      store_idx <= 5'd0;

      load_base <= 12'd0;
      load_x <= 5'd0;
      load_idx <= 5'd0;

      bcd_base <= 12'd0;
      bcd_idx <= 2'd0;
      bcd_tens <= 8'd0;
      bcd_ones <= 8'd0;

      wait_key_x <= 4'd0;
      flags_idx <= 3'd0;
      flags_limit <= 3'd0;

      for (ri = 0; ri < 16; ri = ri + 1) begin
        V[ri] <= 8'd0;
        stack[ri] <= 12'd0;
      end
      for (ri = 0; ri < 8; ri = ri + 1) begin
        flags[ri] <= 8'd0;
      end
    end else begin
      // Commit scalar registers.
      state <= state_next;
      PC <= PC_next;
      I <= I_next;
      DT <= DT_next;
      ST <= ST_next;
      rng <= rng_next;
      SP <= SP_next;

      instr <= instr_next;
      hi <= hi_next;
      lo <= lo_next;

      draw_x <= draw_x_next;
      draw_y <= draw_y_next;
      draw_n <= draw_n_next;
      draw_row <= draw_row_next;
      draw_wide <= draw_wide_next;
      draw_phase <= draw_phase_next;
      draw_base <= draw_base_next;
      draw_collision <= draw_collision_next;
      pc_after <= pc_after_next;
      disp_wait_active <= disp_wait_active_next;
      disp_wait_seen_busy <= disp_wait_seen_busy_next;
      draw_wait_seen_busy <= draw_wait_seen_busy_next;

      store_base <= store_base_next;
      store_x <= store_x_next;
      store_idx <= store_idx_next;

      load_base <= load_base_next;
      load_x <= load_x_next;
      load_idx <= load_idx_next;

      bcd_base <= bcd_base_next;
      bcd_idx <= bcd_idx_next;
      bcd_tens <= bcd_tens_next;
      bcd_ones <= bcd_ones_next;

      wait_key_x <= wait_key_x_next;
      flags_idx <= flags_idx_next;
      flags_limit <= flags_limit_next;

      // Commit outputs.
      mem_addr <= mem_addr_next;
      mem_we <= mem_we_next;
      mem_write <= mem_write_next;
      disp_clear <= disp_clear_next;
      disp_scroll_we <= disp_scroll_we_next;
      disp_scroll_dir <= disp_scroll_dir_next;
      disp_scroll_n <= disp_scroll_n_next;
      disp_draw_we <= disp_draw_we_next;
      disp_draw_x <= disp_draw_x_next;
      disp_draw_y <= disp_draw_y_next;
      disp_draw_byte <= disp_draw_byte_next;
      disp_hires <= disp_hires_next;
      key_wait <= key_wait_next;
      key_wait_reg <= key_wait_reg_next;

      // Write V[] and stack[] via the small "ports".
      if (stack_we) begin
        stack[stack_waddr] <= stack_wdata;
      end

      if (v_we_a) begin
        V[v_waddr_a] <= v_wdata_a;
      end
      if (v_we_b) begin
        V[v_waddr_b] <= v_wdata_b;
      end

      if (flags_we) begin
        flags[flags_waddr] <= flags_wdata;
      end
    end
  end

endmodule

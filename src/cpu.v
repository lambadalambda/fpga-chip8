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
  output reg disp_draw_we,
  output reg [5:0] disp_draw_x,
  output reg [4:0] disp_draw_y,
  output reg [7:0] disp_draw_byte,
  input wire disp_draw_collision,
  input wire [63:0] disp_row_read,
  output reg key_wait,
  output reg [3:0] key_wait_reg
);

  reg [7:0] V [15:0];
  reg [11:0] I = 0;
  reg [11:0] PC = 12'h200;
  reg [11:0] stack [0:15] /* verilator public_flat_rw */;
  reg [3:0] SP = 0;

  // Draw bookkeeping
  reg [5:0] draw_x;
  reg [4:0] draw_y;
  reg [3:0] draw_n;
  reg [3:0] draw_row;
  reg draw_collision;
  reg [11:0] pc_after;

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

  localparam S_FETCH_HI = 4'd0;
  localparam S_FETCH_LO = 4'd1;
  localparam S_EXEC     = 4'd2;
  localparam S_DRAW_FETCH    = 4'd3;
  localparam S_DRAW_APPLY    = 4'd4;
  localparam S_DRAW_WAIT     = 4'd5;
  localparam S_DRAW_CAPTURE  = 4'd6;
  localparam S_STORE_REGS    = 4'd7;
  localparam S_LOAD_REGS     = 4'd8;
  localparam S_STORE_BCD     = 4'd9;
  localparam S_WAIT_KEY      = 4'd10;
  localparam S_WAIT_VBLANK   = 4'd11;

  reg [3:0] state;

  reg [15:0] instr;
  reg [7:0] lo, hi;

  wire [3:0] op = instr[15:12];
  wire [3:0] x  = instr[11:8];
  wire [3:0] y  = instr[7:4];
  wire [7:0] kk = instr[7:0];
  wire [11:0] nnn = instr[11:0];

  reg ram_wait = 0;


  always @(posedge clk) begin
    if(ram_wait) begin
      ram_wait <= 0;
    end else begin
      if (reset) begin
        PC <= 12'h200;
        SP <= 0;
        mem_addr <= 12'h200;
        mem_we <= 0;
        mem_write <= 8'd0;
        disp_clear <= 1;
        disp_draw_we <= 0;
        disp_draw_x <= 0;
        disp_draw_y <= 0;
        disp_draw_byte <= 0;
        key_wait <= 0;
        key_wait_reg <= 0;
        state <= S_FETCH_HI;
        ram_wait <= 1;
        I <= 0;
        lo <= 0;
        hi <= 0;
        instr <= 0;
        wait_key_x <= 0;

      end else begin
        mem_we <= 0;
        disp_draw_we <= 0;
        disp_clear <= 0;
        key_wait <= 0;

        case(state)
          S_FETCH_HI: begin
            hi <= mem_read;
            mem_addr <= mem_addr + 1;
            state <= S_FETCH_LO;
            ram_wait <= 1;
          end

          S_FETCH_LO: begin
            lo <= mem_read;
            instr <= {hi, mem_read};
            state <= S_EXEC;
          end

          S_EXEC: begin
            reg [11:0] pc_next;
            reg advance_pc;
            pc_next = PC + 2;
            advance_pc = 1'b1;

            case(op)
              4'h1: begin
                // 1nnn: Jump to address nnn.
                pc_next = nnn;
              end
              
              4'h2: begin
                // 2nnn: Call subroutine at nnn (push return address onto stack).
                stack[SP] <= pc_next;
                SP <= SP + 1;
                pc_next = nnn;
              end

              4'h3: begin
                // 3xnn: Skip next instruction if Vx == kk.
                if(V[x] == kk) begin
                  pc_next = PC + 4;
                end
              end

              4'h4: begin
                // 4xnn: Skip next instruction if Vx != kk.
                if(V[x] != kk) begin
                  pc_next = PC + 4;
                end
              end

              4'h5: begin
                // 5xy0: Skip next instruction if Vx == Vy.
                if(instr[3:0] == 4'h0) begin
                  if(V[x] == V[y]) begin
                    pc_next = PC + 4;
                  end
                end
              end

              4'h6: begin
                V[x] <= kk;
              end

              4'h7: begin
                // 7xnn: Add kk to Vx (no carry flag).
                V[x] <= V[x] + kk;
              end

              4'h8: begin
                case(instr[3:0])
                  4'h0: begin
                    // 8xy0: Set Vx = Vy.
                    V[x] <= V[y];
                  end

                  4'h1: begin
                    // 8xy1: Set Vx = Vx OR Vy.
                    V[x] <= V[x] | V[y];
                  end

                  4'h2: begin
                    // 8xy2: Set Vx = Vx AND Vy.
                    V[x] <= V[x] & V[y];
                  end

                  4'h3: begin
                    // 8xy3: Set Vx = Vx XOR Vy.
                    V[x] <= V[x] ^ V[y];
                  end

                  4'h4: begin
                    // 8xy4: Set Vx = Vx + Vy, set VF = carry.
                    reg [8:0] sum;
                    sum = V[x] + V[y];
                    V[x] <= sum[7:0];
                    V[15] <= {7'd0, sum[8]};
                  end

                  4'h5: begin
                    // 8xy5: Set Vx = Vx - Vy, set VF = !borrow.
                    reg no_borrow;
                    no_borrow = (V[x] >= V[y]);
                    V[x] <= V[x] - V[y];
                    V[15] <= {7'd0, no_borrow};
                  end

                  4'h6: begin
                    // 8xy6: Set Vx = Vy >> 1, set VF = LSB of Vy.
                    reg [7:0] vy;
                    vy = V[y];
                    V[x] <= vy >> 1;
                    V[15] <= {7'd0, vy[0]};
                  end

                  4'h7: begin
                    // 8xy7: Set Vx = Vy - Vx, set VF = !borrow.
                    reg no_borrow;
                    no_borrow = (V[y] >= V[x]);
                    V[x] <= V[y] - V[x];
                    V[15] <= {7'd0, no_borrow};
                  end

                  4'hE: begin
                    // 8xyE: Set Vx = Vy << 1, set VF = MSB of Vy.
                    reg [7:0] vy;
                    vy = V[y];
                    V[x] <= vy << 1;
                    V[15] <= {7'd0, vy[7]};
                  end

                  default: begin
                  end
                endcase
              end

              4'h9: begin
                // 9xy0: Skip next instruction if Vx != Vy.
                if(instr[3:0] == 4'h0) begin
                  if(V[x] != V[y]) begin
                    pc_next = PC + 4;
                  end
                end
              end

              4'h0: begin
                if(instr == 16'h00e0) begin
                  disp_clear <= 1;
                end else if(instr == 16'h00ee) begin
                  // 00EE: Return from subroutine.
                  if(SP != 0) begin
                    SP <= SP - 1;
                    pc_next = stack[SP - 1];
                  end
                end
              end

              4'hA: begin
                I <= nnn;
              end

              4'hD: begin
                draw_x <= V[x][5:0];
                draw_y <= V[y][4:0];
                draw_n <= instr[3:0];
                draw_row <= 0;
                draw_collision <= 0;
                pc_after <= pc_next;
                if(vblank) begin
                  mem_addr <= I;
                  state <= S_DRAW_FETCH;
                  ram_wait <= 1;
                end else begin
                  state <= S_WAIT_VBLANK;
                end
                advance_pc = 1'b0;
              end

              4'hE: begin
                // Ex9E: Skip next instruction if key with the value of Vx is pressed.
                // ExA1: Skip next instruction if key with the value of Vx is NOT pressed.
                reg [3:0] key;
                key = V[x][3:0];
                if(kk == 8'h9E) begin
                  if(key_state[key]) begin
                    pc_next = PC + 4;
                  end
                end else if(kk == 8'hA1) begin
                  if(!key_state[key]) begin
                    pc_next = PC + 4;
                  end
                end
              end
              
              4'hF: begin
                if(kk == 8'h0A) begin
                  // Fx0A: Wait for a key press, store the key index in Vx.
                  wait_key_x <= x;
                  key_wait_reg <= x;
                  pc_after <= pc_next;
                  state <= S_WAIT_KEY;
                  advance_pc = 1'b0;
                end else if(kk == 8'h1E) begin
                  // Fx1E: Add Vx to I.
                  I <= I + {4'd0, V[x]};
                end else if(kk == 8'h33) begin
                  // Fx33: Store BCD of Vx at memory[I], [I+1], [I+2] (I unchanged).
                  reg [7:0] vx;
                  reg [7:0] hundreds;
                  reg [7:0] rem;
                  reg [7:0] tens;
                  reg [7:0] ones;

                  vx = V[x];
                  hundreds = vx / 8'd100;
                  rem = vx % 8'd100;
                  tens = rem / 8'd10;
                  ones = rem % 8'd10;

                  bcd_base <= I;
                  bcd_idx <= 2'd1;
                  bcd_tens <= tens;
                  bcd_ones <= ones;
                  pc_after <= pc_next;

                  mem_addr <= I;
                  mem_write <= hundreds;
                  mem_we <= 1;

                  state <= S_STORE_BCD;
                  advance_pc = 1'b0;
                end else if(kk == 8'h55) begin
                  // Fx55: Store V0..Vx to memory starting at I (I increments by x+1).
                  store_base <= I;
                  store_x <= {1'b0, x};
                  store_idx <= 5'd1;
                  pc_after <= pc_next;

                  mem_addr <= I;
                  mem_write <= V[0];
                  mem_we <= 1;

                  state <= S_STORE_REGS;
                  advance_pc = 1'b0;
                end else if(kk == 8'h65) begin
                  // Fx65: Load V0..Vx from memory starting at I (I increments by x+1).
                  load_base <= I;
                  load_x <= {1'b0, x};
                  load_idx <= 5'd0;
                  pc_after <= pc_next;

                  mem_addr <= I;
                  state <= S_LOAD_REGS;
                  ram_wait <= 1;
                  advance_pc = 1'b0;
                end
              end

              default: begin
              end
            endcase

            if(advance_pc) begin
              PC <= pc_next;
              mem_addr <= pc_next;
              state <= S_FETCH_HI;
              ram_wait <= 1;
            end
          end

          S_DRAW_APPLY: begin
            reg [5:0] row_sum;
            row_sum = {1'b0, draw_y} + {2'b00, draw_row};
            disp_draw_we <= 1;
            disp_draw_x <= draw_x;
            disp_draw_y <= row_sum[4:0];
            disp_draw_byte <= mem_read;
            state <= S_DRAW_WAIT;
          end

          S_DRAW_WAIT: begin
            // allow display to perform write/collision this cycle
            state <= S_DRAW_CAPTURE;
          end

          S_DRAW_CAPTURE: begin
            draw_collision <= draw_collision | disp_draw_collision;
            if(draw_row + 1 < draw_n) begin
              draw_row <= draw_row + 1;
              mem_addr <= I + {8'd0, draw_row} + 12'd1;
              state <= S_DRAW_FETCH;
              ram_wait <= 1;
            end else begin
              V[15] <= {7'd0, (draw_collision | disp_draw_collision)};
              PC <= pc_after;
              mem_addr <= pc_after;
              state <= S_FETCH_HI;
              ram_wait <= 1;
            end
          end

          S_DRAW_FETCH: begin
            state <= S_DRAW_APPLY;
          end

          S_WAIT_VBLANK: begin
            if(vblank) begin
              mem_addr <= I;
              state <= S_DRAW_FETCH;
              ram_wait <= 1;
            end
          end
          
          S_STORE_REGS: begin
            if(store_idx <= store_x) begin
              mem_addr <= store_base + {7'd0, store_idx};
              mem_write <= V[store_idx[3:0]];
              mem_we <= 1;
              store_idx <= store_idx + 1;
            end else begin
              mem_we <= 0;
              I <= store_base + {7'd0, store_x} + 12'd1;
              PC <= pc_after;
              mem_addr <= pc_after;
              state <= S_FETCH_HI;
              ram_wait <= 1;
            end
          end
          
          S_LOAD_REGS: begin
            V[load_idx[3:0]] <= mem_read;
            if(load_idx < load_x) begin
              load_idx <= load_idx + 1;
              mem_addr <= load_base + {7'd0, load_idx} + 12'd1;
              ram_wait <= 1;
            end else begin
              I <= load_base + {7'd0, load_x} + 12'd1;
              PC <= pc_after;
              mem_addr <= pc_after;
              state <= S_FETCH_HI;
              ram_wait <= 1;
            end
          end

          S_STORE_BCD: begin
            if(bcd_idx == 2'd1) begin
              mem_addr <= bcd_base + 12'd1;
              mem_write <= bcd_tens;
              mem_we <= 1;
              bcd_idx <= 2'd2;
            end else if(bcd_idx == 2'd2) begin
              mem_addr <= bcd_base + 12'd2;
              mem_write <= bcd_ones;
              mem_we <= 1;
              bcd_idx <= 2'd3;
            end else begin
              PC <= pc_after;
              mem_addr <= pc_after;
              state <= S_FETCH_HI;
              ram_wait <= 1;
            end
          end

          S_WAIT_KEY: begin
            key_wait <= 1;
            if(key_state != 0) begin
              reg [3:0] key;
              reg found;
              integer i;
              key = 0;
              found = 0;
              for(i = 0; i < 16; i = i + 1) begin
                if(!found && key_state[i]) begin
                  key = i[3:0];
                  found = 1;
                end
              end

              V[wait_key_x] <= {4'd0, key};
              PC <= pc_after;
              mem_addr <= pc_after;
              state <= S_FETCH_HI;
              ram_wait <= 1;
            end
          end

          default: begin
            state <= S_FETCH_HI;
          end
        endcase
      end
    end
  end

endmodule

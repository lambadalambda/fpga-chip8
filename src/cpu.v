module cpu (
  input clk,
  input reset,
  output reg[11:0] mem_addr,
  input wire[7:0] mem_read,
  output reg mem_we,
  output reg [7:0] mem_write
);

  reg [7:0] V [15:0];
  reg [11:0] I = 0;
  reg [11:0] PC = 12'h200;
  reg [63:0] display [0:31];

  // Draw bookkeeping
  reg [5:0] draw_x;
  reg [4:0] draw_y;
  reg [3:0] draw_n;
  reg [3:0] draw_row;
  reg draw_collision;
  reg [11:0] pc_after;

  localparam S_FETCH_HI = 2'd0;
  localparam S_FETCH_LO = 2'd1;
  localparam S_EXEC     = 2'd2;
  localparam S_DRAW     = 2'd3;

  reg [1:0] state;

  reg [15:0] instr;
  reg [7:0] lo, hi;

  wire [3:0] op = instr[15:12];
  wire [3:0] x  = instr[11:8];
  wire [7:0] kk = instr[7:0];
  wire [11:0] nnn = instr[11:0];

  reg ram_wait = 0;


  always @(posedge clk) begin
    if(ram_wait) begin
      ram_wait <= 0;
    end else begin
      if (reset) begin
        PC <= 12'h200;
        mem_addr <= 12'h200;
        mem_we <= 0;
        mem_write <= 8'd0;
        state <= S_FETCH_HI;
        ram_wait <= 1;
        I <= 0;
        lo <= 0;
        hi <= 0;
        instr <= 0;

      end else begin
        mem_we <= 0;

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
              4'h6: begin
                V[x] <= kk;
              end

              4'h0: begin
                if(instr == 16'h00e0) begin
                  for(integer i = 0; i < 64; i = i + 1) begin
                    display[i] <= 0;  
                  end 
                end
              end

              4'hA: begin
                I <= nnn;
              end

              4'hD: begin
                draw_x <= V[x][5:0];
                draw_y <= V[instr[7:4]][4:0];
                draw_n <= instr[3:0];
                draw_row <= 0;
                draw_collision <= 0;
                pc_after <= pc_next;

                mem_addr <= I;
                state <= S_DRAW;
                ram_wait <= 1;
                advance_pc = 1'b0;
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

          S_DRAW: begin
            reg [63:0] row_val;
            reg [63:0] mask;
            reg [5:0] x_eff;
            reg [5:0] bit_pos;
            reg [6:0] x_sum;
            reg [6:0] b_bits;
            integer b;

            row_val = display[(draw_y + draw_row) & 5'h1f];

            for(b = 0; b < 8; b = b + 1) begin
              if(mem_read[7 - b]) begin
                b_bits = b[6:0];
                x_sum = {1'b0, draw_x} + b_bits;
                x_eff = x_sum[5:0];
                bit_pos = 6'd63 - x_eff;
                mask = 64'h1 << bit_pos;

                if(row_val[bit_pos]) begin
                  draw_collision <= 1;
                end

                row_val = row_val ^ mask;
              end
            end

            display[(draw_y + draw_row) & 5'h1f] <= row_val;

            if(draw_row + 1 < draw_n) begin
              draw_row <= draw_row + 1;
              mem_addr <= I + {8'd0, draw_row} + 12'd1;
              state <= S_DRAW;
              ram_wait <= 1;
            end else begin
              V[15] <= {7'd0, draw_collision};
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

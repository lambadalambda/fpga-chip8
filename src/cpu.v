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
  reg [31:0] display [0:63];

  localparam S_FETCH_HI = 2'd0;
  localparam S_FETCH_LO = 2'd1;
  localparam S_EXEC     = 2'd2;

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
            pc_next = PC + 2;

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

              default: begin
              end
            endcase

            PC <= pc_next;
            mem_addr <= pc_next;
            state <= S_FETCH_HI;
            ram_wait <= 1;
          end

          default: begin
            state <= S_FETCH_HI;
          end
        endcase
      end
    end
  end

endmodule
